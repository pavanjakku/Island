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

// MARK: - Time Machine (reads `tmutil status`; only while a backup disk is set up)

final class BackupWatcher {
    var onChange: ((SystemTask?) -> Void)?
    var onFinished: (() -> Void)?
    private var configured = false
    private var running = false
    private var runningIsFake = false      // ./test.sh backup:… started it, not Time Machine
    private var timer: Timer?
    private var lastSetupCheck = Date.distantPast
    private let queue = DispatchQueue(label: "island.backup")
    var fakeUntil = Date.distantPast       // ./test.sh backup:… holds off the real tmutil for 30 s
    private(set) var backupMounts: Set<String> = []   // where Time Machine's backup disks are mounted

    private var stopped = true
    var isRunning: Bool { !stopped }
    func start() { guard stopped else { return }; stopped = false; tick() }
    /// Settings: Copies and backups off: Time Machine isn't asked any more (a plugged-in drive still
    /// asks once whether it's the backup disk, for Storage alerts).
    func stop() {
        guard !stopped else { return }
        stopped = true
        timer?.invalidate(); timer = nil
        if running { running = false; onChange?(nil) }        // gone, without a "Backup · Done"
    }

    /// Time Machine fills its disk on purpose (it clears old backups itself): no almost-full alert there.
    /// Its disk's mount point, from `tmutil destinationinfo` (listed only while it's plugged in).
    private static func mountPoints(_ info: String) -> Set<String> {
        Set(info.split(separator: "\n").compactMap { line -> String? in
            let f = line.split(separator: ":", maxSplits: 1)
            guard f.count == 2, f[0].trimmingCharacters(in: .whitespaces) == "Mount Point" else { return nil }
            return f[1].trimmingCharacters(in: .whitespaces)
        })
    }

    /// Asks Time Machine again now (a drive was just plugged in: is it the backup disk?), then `done` on main.
    func refreshBackupMounts(_ done: @escaping () -> Void) {
        queue.async { [weak self] in
            let mounts = Self.mountPoints(Self.run(["destinationinfo"]) ?? "")
            DispatchQueue.main.async { self?.backupMounts = mounts; done() }
        }
    }

    /// Look at Time Machine now instead of at the next scheduled check (after a test's fake backup).
    func checkNow() { guard !stopped else { return }; timer?.invalidate(); timer = nil; tick() }

    private func tick() {
        let _u = Usage.begin("showCopies"); defer { Usage.end(_u) }
        queue.async { [weak self] in
            guard let self else { return }
            // Is a backup disk set up? Asked every 10 minutes (nothing else runs while there's none).
            if Date().timeIntervalSince(self.lastSetupCheck) > 600 {
                self.lastSetupCheck = Date()
                let info = Self.run(["destinationinfo"]) ?? ""
                self.configured = !info.isEmpty && !info.contains("No destinations")
                let mounts = Self.mountPoints(info)
                DispatchQueue.main.async { self.backupMounts = mounts }
            }
            let configured = self.configured
            let status = configured ? Self.run(["status", "-X"]).flatMap(Self.parse) : nil
            // Couldn't read it (tmutil timed out or failed): keep what's showing. Treating that as
            // "not running" said "Backup · Done" mid-backup, then brought the ring back.
            let unread = configured && status == nil
            DispatchQueue.main.async {
                guard !self.stopped else { return }            // switched off while asking
                if Date() > self.fakeUntil, !unread { self.apply(status) }
                self.schedule(configured: configured)
            }
        }
    }

    private func schedule(configured: Bool) {
        guard !stopped else { return }
        let wait: TimeInterval = running ? 5 : (configured ? 30 : 600)
        timer?.invalidate()      // checkNow() during a check would otherwise leave two loops running
        timer = Timer.scheduledTimer(withTimeInterval: wait, repeats: false) { [weak self] _ in self?.tick() }
    }

    /// running, fraction (nil while it's still preparing)
    func apply(_ status: (running: Bool, fraction: Double?)?, fake: Bool = false) {
        let now = status?.running ?? false
        if now {
            onChange?(SystemTask(title: "Backing Up", symbol: "clock.arrow.circlepath", fraction: status?.fraction,
                                 tint: .systemGreen))
        } else if running {
            onChange?(nil)
            if fake || !runningIsFake { onFinished?() }   // a test's backup just goes when the real state returns
        }
        running = now
        runningIsFake = fake && now
    }

    static func parse(_ xml: String) -> (running: Bool, fraction: Double?)? {
        guard let data = xml.data(using: .utf8),
              let d = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        let running = (d["Running"] as? NSNumber)?.boolValue ?? (d["Running"] as? String == "1")
        let progress = d["Progress"] as? [String: Any]
        let pct = (progress?["Percent"] as? NSNumber)?.doubleValue ?? (progress?["Percent"] as? String).flatMap(Double.init)
            ?? (d["Percent"] as? NSNumber)?.doubleValue
        return (running, pct.flatMap { $0 >= 0 && $0 <= 1 ? $0 : nil })
    }

    private static func run(_ args: [String]) -> String? {
        runTool("/usr/bin/tmutil", args, limit: 20, usage: "showCopies").flatMap { String(data: $0, encoding: .utf8) }
    }
}

