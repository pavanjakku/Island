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

// MARK: - Finder copies (the progress Finder publishes on the files it's copying; no permission)

final class FileCopyWatcher: @unchecked Sendable {   // used on the main queue only
    var onChange: ((SystemTask?) -> Void)?
    var onFinished: ((String) -> Void)?        // where it went: the destination folder or drive
    private var copies: [ObjectIdentifier: (p: Progress, since: Date)] = [:]
    private var tokens: [String: Any] = [:]       // one subscription per place a copy can land
    private var poll: Timer?

    private var observers: [NSObjectProtocol] = []
    private(set) var isRunning = false

    func start() {
        guard !isRunning else { return }
        isRunning = true
        // Finder publishes a progress on each copy's destination, but a subscription only hears its own
        // volume ("/" hears nothing), so: the home folder and every mounted volume, as they come and go.
        watch(FileManager.default.homeDirectoryForCurrentUser)
        for v in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        where v.path != "/" { watch(v) }
        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] n in
            if let v = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL { self?.watch(v) }
        })
        observers.append(nc.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] n in
            if let v = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL, let t = self?.tokens.removeValue(forKey: v.path) {
                Progress.removeSubscriber(t)
            }
        })
    }

    /// Settings: Copies and backups off: nothing is listened to.
    func stop() {
        guard isRunning else { return }
        isRunning = false
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }; observers = []
        tokens.values.forEach { Progress.removeSubscriber($0) }; tokens = [:]
        poll?.invalidate(); poll = nil
        copies = [:]
        onChange?(nil)
    }

    private func watch(_ url: URL) {
        guard tokens[url.path] == nil else { return }
        // The kind and file arrive with the first update, not here, so every file progress is taken
        // and update() leaves out the ones that turn out not to be copies.
        tokens[url.path] = Progress.addSubscriber(forFileURL: url) { [weak self] p in
            guard p.kind == .file else { return nil }
            DispatchQueue.main.async { self?.added(p) }
            return { DispatchQueue.main.async { self?.removed(p) } }
        }
    }

    private static func isCopy(_ p: Progress) -> Bool {
        let op = p.userInfo[.fileOperationKindKey] as? String ?? p.fileOperationKind?.rawValue
        return op == nil || op == Progress.FileOperationKind.copying.rawValue || op == Progress.FileOperationKind.duplicating.rawValue
    }

    private func added(_ p: Progress) {
        copies[ObjectIdentifier(p)] = (p, Date())
        if poll == nil {
            let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.update() }
            RunLoop.main.add(t, forMode: .common)
            poll = t
        }
    }

    private func removed(_ p: Progress) {
        guard let c = copies.removeValue(forKey: ObjectIdentifier(p)) else { return }
        // A real copy that finished (not cancelled), and long enough that you'd want to know.
        if Self.isCopy(p), !p.isCancelled, p.fractionCompleted >= 0.99 || p.isFinished, Date().timeIntervalSince(c.since) > 2,
           !copies.values.contains(where: { Self.isCopy($0.p) }) {
            onFinished?(Self.destination(p.fileURL))
        }
        update()
    }

    private func update() {
        let _u = Usage.begin("showCopies"); defer { Usage.end(_u) }
        let shown = copies.values.filter { Date().timeIntervalSince($0.since) > 1 && Self.isCopy($0.p) }   // quick copies: nothing
        guard !copies.isEmpty else { poll?.invalidate(); poll = nil; onChange?(nil); return }
        guard !shown.isEmpty else { onChange?(nil); return }      // downloads and the like are not shown here
        let total = shown.reduce(Int64(0)) { $0 + max($1.p.totalUnitCount, 0) }
        let done = shown.reduce(Int64(0)) { $0 + max($1.p.completedUnitCount, 0) }
        let files = shown.reduce(0) { $0 + ($1.p.fileTotalCount ?? 1) }
        let name = shown.count == 1 && files <= 1 ? shown[0].p.fileURL?.lastPathComponent : nil
        onChange?(SystemTask(title: name.map { "Copying \($0)" } ?? "Copying \(files) items",
                             symbol: "doc.on.doc.fill", fraction: total > 0 ? Double(done) / Double(total) : nil,
                             tint: .systemBlue))
    }

    /// "T7" for a copy onto a drive, else the folder's name ("Documents").
    static func destination(_ url: URL?) -> String {
        guard let url else { return "" }
        let folder = url.deletingLastPathComponent()
        if let v = try? folder.resourceValues(forKeys: [.volumeURLKey, .volumeLocalizedNameKey]),
           let vol = v.volume, DriveWatcher.isDrive(vol), let name = v.volumeLocalizedName { return name }   // SD cards too
        return folder.lastPathComponent
    }
}

