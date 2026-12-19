import Cocoa
import SwiftUI
import Combine
import IOKit
import IOKit.ps
import CoreAudio
import AudioToolbox
import Accelerate
import Carbon
import UniformTypeIdentifiers
import Network
import CoreLocation
import CoreWLAN
import DiskArbitration
import SystemConfiguration
import Vision

// MARK: - Downloads (watches ~/Downloads; macOS asks once for access to the folder)

final class DownloadWatcher: @unchecked Sendable {   // used on the main queue only
    var onChange: ((DownloadInfo?) -> Void)?
    var onFinished: ((String) -> Void)?

    private let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    private var source: DispatchSourceFileSystemObject?
    private var poll: Timer?
    private var inProgress: [String: URL] = [:]      // in-progress file name → URL
    private static let suffixes = [".crdownload", ".download", ".part"]
    /// Finished files in the folder (to notice one that arrives already finished).
    private var known: Set<String> = []

    /// Download progress other apps publish for Finder's progress bar on a downloading file.
    /// Chrome/Brave/Edge report their % this way only (not on the file itself).
    private var published: [Progress] = []
    private var progressToken: Any?

    /// Settings: Downloads off: the folder isn't watched.
    func stop() {
        guard source != nil || progressToken != nil else { return }
        source?.cancel(); source = nil
        if let t = progressToken { Progress.removeSubscriber(t); progressToken = nil }
        poll?.invalidate(); poll = nil
        published = []; inProgress = [:]
        onChange?(nil)
    }

    func start() {
        guard source == nil, progressToken == nil else { return }
        progressToken = Progress.addSubscriber(forFileURL: folder) { [weak self] p in
            DispatchQueue.main.async { self?.published.append(p) }
            return { [weak self] in DispatchQueue.main.async { self?.published.removeAll { $0 === p } } }
        }
        known = Set(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !Self.isPartial($0) })
        let fd = open(folder.path, O_EVTONLY)
        if fd >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename],
                                                                queue: .main)
            src.setEventHandler { [weak self] in self?.scan() }
            src.setCancelHandler { close(fd) }
            src.resume()
            source = src
        }
        scan()
    }

    /// Final file name for an in-progress one ("Movie.mp4.crdownload" → "Movie.mp4").
    private func finalName(_ name: String) -> String {
        for s in Self.suffixes where name.hasSuffix(s) { return String(name.dropLast(s.count)) }
        return name
    }

    private static func isPartial(_ name: String) -> Bool { suffixes.contains { name.hasSuffix($0) } }

    /// Downloaded from the internet within the last 2 minutes: macOS's quarantine mark (which every
    /// browser and download app sets) carries when. A file you copy or move into Downloads keeps its
    /// old mark or has none, so it isn't taken for a download.
    static func justDownloaded(_ url: URL) -> Bool {
        var buf = [CChar](repeating: 0, count: 512)
        let n = getxattr(url.path, "com.apple.quarantine", &buf, buf.count - 1, 0, 0)
        guard n > 0 else { return false }
        let fields = String(cString: buf).split(separator: ";", omittingEmptySubsequences: false)
        guard fields.count > 1, let t = UInt64(fields[1], radix: 16) else { return false }
        let age = Date().timeIntervalSince1970 - Double(t)
        return age >= -5 && age < 120
    }

    /// Some apps (the Claude app's browser, download managers) download somewhere else and move the
    /// file into Downloads only when it's done: no in-progress file, so no ring, but still "Saved".
    private func arrivedFinished(_ names: [String], finishedNow: Set<String>, inProgressNow: [String: URL]) {
        let fresh = names.filter { !Self.isPartial($0) && !$0.hasPrefix(".") && !known.contains($0) }
        known = Set(names.filter { !Self.isPartial($0) })
        // Still being downloaded under its in-progress name (Safari can put the file in place a moment
        // before removing its .download): the ring's own finish says "Saved", not this.
        let underway = Set(inProgressNow.keys.map { realNames[$0] ?? finalName($0) })
        for name in fresh where !finishedNow.contains(name) && !underway.contains(name) {
            if Self.justDownloaded(folder.appendingPathComponent(name)) { onFinished?(name) }
            else {
                // The mark can land a moment after the file: look once more.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    guard let self, let url = Optional(self.folder.appendingPathComponent(name)),
                          FileManager.default.fileExists(atPath: url.path), Self.justDownloaded(url) else { return }
                    self.onFinished?(name)
                }
            }
        }
    }

    private func scan() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var finishedNow = Set<String>()                  // told by the in-progress path below
        var now: [String: URL] = [:]
        for n in names where Self.suffixes.contains(where: { n.hasSuffix($0) }) {
            now[n] = folder.appendingPathComponent(n)
        }
        // Finished = an in-progress file vanished and its final file is there. Chromium browsers
        // download to "Unconfirmed 12345.crdownload" and rename to the real name only at the end,
        // so for those use the name the file says it came from.
        for (old, url) in inProgress where now[old] == nil {
            var done = finalName(old)
            if old.hasPrefix("Unconfirmed "), let real = realNames[old] { done = real }
            if names.contains(done) { onFinished?(done); finishedNow.insert(done) }
            else if old.hasPrefix("Unconfirmed "), let newest = Self.newestFile(in: folder, names: names) {
                onFinished?(newest); finishedNow.insert(newest)        // renamed to something else (e.g. "x (1).dat")
            }
            _ = url
        }
        // A finished file that an in-progress one becomes later (Chrome renames at the very end) is in
        // `known` by then only if it arrived on its own: those that came from a ring were told above.
        arrivedFinished(names, finishedNow: finishedNow, inProgressNow: now)
        realNames = realNames.filter { now[$0.key] != nil }
        inProgress = now
        appCache = appCache.filter { now[$0.key] != nil }
        if now.isEmpty {
            poll?.invalidate(); poll = nil
            onChange?(nil)
        } else {
            if poll == nil {
                let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.update() }
                RunLoop.main.add(t, forMode: .common)
                poll = t
            }
            update()
        }
    }

    /// When a download last changed (Safari updates the Info.plist inside its bundle).
    private func lastChange(_ url: URL) -> Date {
        func modified(_ u: URL) -> Date {
            (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        }
        guard url.pathExtension == "download" else { return modified(url) }
        // Safari: newest change of the bundle or anything inside it (newer Safari versions don't
        // always keep an Info.plist there).
        let inside = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        return ([url] + inside).map(modified).max() ?? .distantPast
    }

    /// Which app is downloading a file: Safari and Firefox use their own file types; Chromium
    /// browsers tag the file with their name (quarantine) — else the one Chromium browser running,
    /// else the app holding the file open. Worked out once per file.
    private var appCache: [String: (NSImage, NSColor)] = [:]
    /// "Unconfirmed 12345.crdownload" → "100Mb.dat" (from where the file was downloaded).
    private var realNames: [String: String] = [:]

    /// The real name of a Chromium download still called "Unconfirmed …", from the file's
    /// "where from" record (the address it was downloaded from).
    private func realName(_ url: URL) -> String? {
        if let n = realNames[url.lastPathComponent] { return n }
        let attr = "com.apple.metadata:kMDItemWhereFroms"
        let size = getxattr(url.path, attr, nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var data = Data(count: size)
        let got = data.withUnsafeMutableBytes { getxattr(url.path, attr, $0.baseAddress, size, 0, 0) }
        guard got > 0, let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String],
              let first = list.first, let u = URL(string: first) else { return nil }
        let name = u.lastPathComponent
        guard !name.isEmpty, name != "/" else { return nil }
        realNames[url.lastPathComponent] = name
        return name
    }

    /// The most recently changed finished file (changed in the last 10 s), if any.
    private static func newestFile(in folder: URL, names: [String]) -> String? {
        let finished = names.filter { n in !suffixes.contains(where: { n.hasSuffix($0) }) && !n.hasPrefix(".") }
        let dated = finished.compactMap { n -> (String, Date)? in
            let d = (try? folder.appendingPathComponent(n).resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
            return d.map { (n, $0) }
        }
        guard let best = dated.max(by: { $0.1 < $1.1 }), Date().timeIntervalSince(best.1) < 10 else { return nil }
        return best.0
    }
    private var lookingUp: Set<String> = []
    private func downloadingApp(_ url: URL) -> (NSImage, NSColor)? {
        if let c = appCache[url.lastPathComponent] { return c }
        var path: String?
        let ws = NSWorkspace.shared
        switch url.pathExtension {
        case "download": path = ws.urlForApplication(withBundleIdentifier: "com.apple.Safari")?.path
        case "part":     path = ws.urlForApplication(withBundleIdentifier: "org.mozilla.firefox")?.path
        default:
            var buf = [CChar](repeating: 0, count: 256)
            let n = getxattr(url.path, "com.apple.quarantine", &buf, buf.count - 1, 0, 0)
            if n > 0 {
                let agent = String(cString: buf).split(separator: ";", omittingEmptySubsequences: false)
                let tag = agent.count > 2 ? String(agent[2]) : ""
                if !tag.isEmpty, let app = NSWorkspace.shared.runningApplications.first(where: {
                    let n = $0.localizedName ?? ""
                    return n == tag || n.hasSuffix(" " + tag) || n.hasPrefix(tag + " ")   // "Chrome" → Google Chrome, "Brave" → Brave Browser
                }) { path = app.bundleURL?.path }
            }
            if path == nil {
                let chromium = ["com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac",
                                "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera"]
                let running = NSWorkspace.shared.runningApplications.filter { chromium.contains($0.bundleIdentifier ?? "") }
                if running.count == 1 { path = running[0].bundleURL?.path }
                else if !running.isEmpty, !lookingUp.contains(url.lastPathComponent) {
                    // Several Chromium browsers open: ask which one holds the file, off the main
                    // thread (lsof takes a moment); the ring is plain blue until the answer comes.
                    let key = url.lastPathComponent
                    lookingUp.insert(key)
                    DispatchQueue.global(qos: .utility).async {
                        let pid = Self.pidHolding(url)
                        DispatchQueue.main.async {
                            self.lookingUp.remove(key)
                            guard let pid, self.inProgress[key] != nil else { return }
                            let p = NSRunningApplication(processIdentifier: pid)?.bundleURL?.path ?? ""
                            let app = p.range(of: ".app/").map { String(p[..<$0.lowerBound]) + ".app" } ?? p
                            guard !app.isEmpty else { return }
                            let icon = appIcon(atPath: app)
                            self.appCache[key] = (icon, appColor(for: icon))
                            self.update()
                        }
                    }
                }
            }
        }
        guard let path, !path.isEmpty else { return nil }
        let icon = appIcon(atPath: path)
        let result = (icon, appColor(for: icon))
        appCache[url.lastPathComponent] = result
        return result
    }

    /// The process that has a file open (asks lsof once per download).
    private static func pidHolding(_ url: URL) -> pid_t? {
        guard let data = runTool("/usr/sbin/lsof", ["-t", url.path], limit: 5, usage: "showDownloads") else { return nil }
        let out = String(data: data, encoding: .utf8) ?? ""
        return out.split(separator: "\n").first.flatMap { pid_t($0) }
    }

    private func update() {
        let _u = Usage.begin("showDownloads"); defer { Usage.end(_u) }
        // Paused or abandoned downloads (Safari keeps .download files to resume later; a crashed
        // browser can leave a .crdownload) stop changing — hide anything idle for 30 s.
        let active = inProgress.values.map { ($0, lastChange($0)) }
            .filter { Date().timeIntervalSince($0.1) < 30 }
        // Show the download that most recently changed.
        guard let (url, _) = active.max(by: { $0.1 < $1.1 }) else { onChange?(nil); return }
        var name = finalName(url.lastPathComponent)
        if name.hasPrefix("Unconfirmed ") { name = realName(url) ?? "Downloading…" }
        var (fraction, bytes, total) = progress(of: url)
        // Round to what's visible (0.1 MB, 1%), so the island only redraws when the text or ring changes.
        bytes = bytes / 100_000 * 100_000
        fraction = fraction.map { ($0 * 100).rounded(.down) / 100 }
        let app = downloadingApp(url)
        onChange?(DownloadInfo(name: name, fraction: fraction, bytes: bytes, count: active.count,
                               appIcon: app?.0, appTint: app?.1, total: total))
    }

    /// Browsers publish progress on the file for Finder's progress bar; read the same value.
    private func progress(of url: URL) -> (Double?, Int64, Int64?) {
        if url.pathExtension == "download" {                     // Safari: a bundle
            let inner = ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey])) ?? [])
                .compactMap { (try? $0.resourceValues(forKeys: [.fileSizeKey]))?.fileSize }.map(Int64.init).max() ?? 0
            if let (f, total) = publishedProgress(near: inner) { return (f, inner, total) }
            let info = NSDictionary(contentsOf: url.appendingPathComponent("Info.plist"))
            var so = (info?["DownloadEntryProgressBytesSoFar"] as? NSNumber)?.int64Value ?? 0
            let total = (info?["DownloadEntryProgressTotalToLoad"] as? NSNumber)?.int64Value ?? 0
            if total > 0 { return (Double(so) / Double(total), so, total) }
            // No Info.plist: the data file inside shows the size; Finder's progress tag the fraction.
            let inside = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            so = inside.compactMap { (try? $0.resourceValues(forKeys: [.fileSizeKey]))?.fileSize }.map(Int64.init).max() ?? 0
            var buf = [CChar](repeating: 0, count: 64)
            let n = getxattr(url.path, "com.apple.progress.fractionCompleted", &buf, buf.count - 1, 0, 0)
            if n > 0, let f = Double(String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)), f > 0 {   // 0 = not reported yet
                return (min(f, 1), so, nil)          // % only; a total estimated from it can be far off
            }
            return (nil, so, nil)
        }
        let bytes = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
        var buf = [CChar](repeating: 0, count: 64)
        let n = getxattr(url.path, "com.apple.progress.fractionCompleted", &buf, buf.count - 1, 0, 0)
        if n > 0, let f = Double(String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)), f > 0 {   // 0 = not reported yet
            return (min(f, 1), bytes, publishedProgress(near: bytes)?.1)
        }
        if let (f, total) = publishedProgress(near: bytes) { return (f, bytes, total) }
        return (nil, bytes, nil)
    }

    /// The progress a browser publishes for Finder (Chromium always, Safari too). It doesn't say
    /// which file it's for, so take the one whose byte count is closest to this file's size.
    private func publishedProgress(near bytes: Int64) -> (Double, Int64)? {
        let candidates = published.filter { !$0.isFinished && $0.totalUnitCount > 0 }
        guard let best = candidates.min(by: { abs($0.completedUnitCount - bytes) < abs($1.completedUnitCount - bytes) }),
              candidates.count == 1 || abs(best.completedUnitCount - bytes) < 8_000_000 else { return nil }
        let f = Double(best.completedUnitCount) / Double(best.totalUnitCount)
        return f > 0 ? (min(f, 1), best.totalUnitCount) : nil
    }
}

