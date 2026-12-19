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

// MARK: - Watchdog

/// If anything ever holds up Island's main thread for 20 s (a hung app, service or disk it asked
/// something), Island quits and launchd starts it again at once (KeepAlive), instead of every
/// feature staying frozen. Counts awake time only, so the Mac sleeping never trips it. Writes one
/// line to Island.noindex/watchdog.log when it does.
/// Report a problem: a GitHub issue on Island's page, filled in with what went wrong and this Mac's
/// setup, which you read and send yourself (nothing is sent without you). After a crash or a freeze
/// Island says so once, on the next launch; clicking that opens the report.
enum ProblemReport {
    static let repo = "pavanjakku/Island"
    static let frozeFile = NSHomeDirectory() + "/Library/Application Support/Island.noindex/froze.txt"
    private static let seenKey = "problemsSeenUntil"      // crash reports older than this were already offered
    /// What went wrong last time, if anything: read once at launch.
    static var lastProblem: String?

    /// At launch and again 15 s in (macOS can still be writing a crash report when launchd has already
    /// restarted Island): the watchdog's note, or a crash report macOS wrote since the last look.
    /// Looking at once too means a crash that comes back within seconds is still noticed on a later start.
    /// The first launch ever only marks where to start, so crashes from before reporting existed aren't offered.
    static func checkLastRun(_ found: @escaping () -> Void) {
        func look() -> Bool {
            let d = UserDefaults.standard
            let since = d.object(forKey: seenKey) as? Double
            d.set(Date().timeIntervalSince1970, forKey: seenKey)
            var problems: [String] = []
            if let froze = try? String(contentsOfFile: frozeFile, encoding: .utf8) {
                problems.append(froze)
                try? FileManager.default.removeItem(atPath: frozeFile)
            }
            if let since, let crash = newestCrash(after: Date(timeIntervalSince1970: since)) { problems.append(crash) }
            guard !problems.isEmpty else { return false }
            lastProblem = problems.joined(separator: "\n\n")
            return true
        }
        if look() { DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: found); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { if look() { found() } }
    }

    /// The newest Island crash report after a time, cut down to what explains it: the kind of crash,
    /// Swift's own message, and the crashed thread's calls.
    static func newestCrash(after: Date) -> String? {
        let dir = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/DiagnosticReports")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let newest = files
            .filter { $0.lastPathComponent.hasPrefix("Island-") && $0.pathExtension == "ips" }
            .compactMap { u -> (URL, Date)? in
                guard let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, m > after else { return nil }
                return (u, m)
            }
            .max { $0.1 < $1.1 }
        guard let (url, date) = newest, let text = try? String(contentsOf: url, encoding: .utf8),
              let split = text.firstIndex(of: "\n"),
              let body = try? JSONSerialization.jsonObject(with: Data(text[split...].utf8)) as? [String: Any] else { return nil }
        var out = ["Crashed at \(date.formatted(date: .numeric, time: .standard))"]
        if let e = body["exception"] as? [String: Any] {
            out.append("Exception: \(e["type"] as? String ?? "?") \(e["signal"] as? String ?? "") \(e["subtype"] as? String ?? "")")
        }
        if let t = body["termination"] as? [String: Any], let i = t["indicator"] as? String { out.append("Termination: \(i)") }
        if let asi = body["asi"] as? [String: Any] {
            for case let lines as [String] in asi.values { out.append(contentsOf: lines.prefix(3)) }
        }
        let images = (body["usedImages"] as? [[String: Any]] ?? []).map { $0["name"] as? String ?? "?" }
        if let n = body["faultingThread"] as? Int, let threads = body["threads"] as? [[String: Any]], n < threads.count,
           let frames = threads[n]["frames"] as? [[String: Any]] {
            out.append("Crashed thread:")
            for f in frames.prefix(15) {
                let i = f["imageIndex"] as? Int ?? -1
                let image = i >= 0 && i < images.count ? images[i] : "?"
                let symbol = f["symbol"] as? String ?? "0x" + String(f["imageOffset"] as? Int ?? 0, radix: 16)
                out.append("  \(image)  \(symbol)")
            }
        }
        return out.joined(separator: "\n")
    }

    /// This Mac's setup: what a fix needs to know, nothing personal (your home folder shows as ~).
    static func details() -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        func sysctl(_ name: String) -> String {
            var size = 0
            sysctlbyname(name, nil, &size, nil, 0)
            var buf = [CChar](repeating: 0, count: max(size, 1))
            sysctlbyname(name, &buf, &size, nil, 0)
            return String(cString: buf)
        }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let notch = NSScreen.screens.contains { $0.safeAreaInsets.top > 0 }
        var lines = [
            "Island: \(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))",
            "macOS: \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            "Mac: \(sysctl("hw.model")), \(sysctl("machdep.cpu.brand_string"))",
            "Screens: \(NSScreen.screens.count), \(notch ? "with a notch" : "no notch (drawn)")",
        ]
        let quitLog = NSHomeDirectory() + "/Library/Application Support/Island.noindex/quit.log"
        if let q = try? String(contentsOfFile: quitLog, encoding: .utf8) {
            lines.append("Last quits:\n" + q.split(separator: "\n").suffix(5).joined(separator: "\n"))
        }
        return lines.joined(separator: "\n").replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    /// The new-issue page, filled in. Kept under GitHub's address length limit (about 8,000
    /// characters once encoded): the crash part is cut shorter until it fits.
    static func url() -> URL {
        let full = (lastProblem ?? "").replacingOccurrences(of: NSHomeDirectory(), with: "~")
        var keep = full.count
        while true {
            let u = url(problem: keep < full.count ? String(full.prefix(keep)) + "\n…" : full)
            if u.absoluteString.count <= 7500 || keep == 0 { return u }
            keep = keep * 3 / 4
        }
    }

    private static func url(problem: String) -> URL {
        let body = """
        **What happened?**
        (What you were doing, what you saw, and what you expected.)

        **Details** (filled in by Island)
        ```
        \(details())\(problem.isEmpty ? "" : "\n\n" + problem)
        ```
        """
        var parts = URLComponents(string: "https://github.com/\(repo)/issues/new")!
        parts.queryItems = [URLQueryItem(name: "title", value: problem.isEmpty ? "Problem: " : "Island crashed or froze"),
                            URLQueryItem(name: "body", value: body)]
        // A "+" left as it is reads as a space on GitHub ("operator+", a build's "-changes" stays as is).
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url!
    }
}

enum Watchdog {
    private static let queue = DispatchQueue(label: "island.watchdog", qos: .utility)
    private static var timer: DispatchSourceTimer?
    private static var pingSent: UInt64?             // awake-time ns when the unanswered ping went out
    static let limit: UInt64 = 20_000_000_000

    static func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 2, repeating: 2, leeway: .seconds(1))
        t.setEventHandler(handler: tick)
        t.resume()
        timer = t
    }

    private static func tick() {
        let now = DispatchTime.now().uptimeNanoseconds   // stops while the Mac sleeps
        if let sent = pingSent {
            guard now - sent > limit else { return }
            let line = "\(Date()) main thread held up for \((now - sent) / 1_000_000_000) s: restarting\n"
            // For the next launch: "Island froze" and Report a problem (see ProblemReport). One line, replaced each time.
            try? "Froze: the main thread was held up for \((now - sent) / 1_000_000_000) s, so Island restarted itself."
                .write(toFile: ProblemReport.frozeFile, atomically: false, encoding: .utf8)
            // Only for testing: Island leaves no records behind otherwise (launchd restarts it either way).
            if UserDefaults.standard.bool(forKey: "debugLogs") {
            let url = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Island.noindex/watchdog.log")
            if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); h.closeFile() }
            else { try? line.write(to: url, atomically: true, encoding: .utf8) }
            }
            _exit(3)        // at once: a normal exit runs clean-up that could wait on the frozen thread
        }
        pingSent = now
        DispatchQueue.main.async { queue.async { pingSent = nil } }
    }
}

