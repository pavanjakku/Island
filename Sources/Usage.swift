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

// MARK: - Usage (what each feature costs, measured on this Mac)

/// Processor time each feature spends, counted where its work runs: the thread's own CPU time around
/// that work (cheap: no sampling), plus the helper programs it starts (system_profiler, tmutil, lsof)
/// and, for Other music apps, the perl helper's own CPU and memory. Settings shows it per switch.
/// Only Island's side is counted: macOS's sound service and screen drawing do some work too.
enum Usage {
    private static let lock = NSLock()
    private static var ns: [String: UInt64] = [:]
    /// Counting at all: only while the Settings window is open and Measure costs is on. Otherwise each
    /// feature's begin/end is one check of this flag and nothing more.
    nonisolated(unsafe) static var on = false
    struct Token { let key: String; let t0: UInt64 }
    @inline(__always) static func begin(_ key: String) -> Token { Token(key: key, t0: on ? clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) : 0) }
    @inline(__always) static func end(_ t: Token) {
        guard t.t0 != 0, on else { return }
        let d = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) &- t.t0
        lock.lock(); ns[t.key, default: 0] &+= d; timings &+= 1; lock.unlock()
    }
    /// How many features' begin/end pairs were counted: Measure costs' own cost includes theirs.
    private static var timings: UInt64 = 0
    static func timingCount() -> UInt64 { lock.lock(); defer { lock.unlock() }; return timings }
    /// What one begin/end pair costs on this Mac (two clock reads and the lock), timed once.
    static let pairNS: Double = {
        let n = 2000, t0 = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        var sink: UInt64 = 0
        for _ in 0..<n {
            let a = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            let b = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            lock.lock(); sink &+= b &- a; lock.unlock()
        }
        _ = sink
        return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) &- t0) / Double(n)
    }()
    static func add(_ key: String, _ d: UInt64) { lock.lock(); ns[key, default: 0] &+= d; lock.unlock() }
    static func snapshot() -> [String: UInt64] { lock.lock(); defer { lock.unlock() }; return ns }

    private static func nanos(_ t: timeval) -> UInt64 { UInt64(t.tv_sec) * 1_000_000_000 + UInt64(t.tv_usec) * 1000 }
    /// CPU time of helper programs that have finished, all together (they're counted per feature in runTool).
    static func childrenNS() -> UInt64 { var r = rusage(); getrusage(RUSAGE_CHILDREN, &r); return nanos(r.ru_utime) + nanos(r.ru_stime) }
    /// Island's own CPU time, all of it.
    static func selfNS() -> UInt64 { var r = rusage(); getrusage(RUSAGE_SELF, &r); return nanos(r.ru_utime) + nanos(r.ru_stime) }
    /// Island's memory as Activity Monitor shows it (physical footprint), in bytes.
    static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        return r == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }
    /// Another process's CPU time (ns) and memory footprint (bytes), e.g. the perl helper.
    static func process(_ pid: pid_t) -> (cpu: UInt64, mem: Int)? {
        var info = rusage_info_v2()
        let r = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) } }
        guard r == 0 else { return nil }
        var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)      // CPU times come in machine ticks
        let ticks = info.ri_user_time + info.ri_system_time
        return (ticks * UInt64(tb.numer) / UInt64(max(tb.denom, 1)), Int(info.ri_phys_footprint))
    }
}

/// Turns Usage's running totals into "% of one CPU core" per feature: recent (for the open Settings
/// window) and an average while each feature was on (kept across restarts, so a switch that's off can
/// say what it saves). Runs only while Settings is open, sampling every 2 s: a dictionary copy.
final class UsageMeter {
    private var last: [String: UInt64] = [:]
    private var lastSelf: UInt64 = 0
    private var lastAt = Date()
    private(set) var recent: [String: Double] = [:]          // % CPU, smoothed over ~15 s
    private(set) var island: Double = 0                       // Island's whole CPU %, over the last 10 s
    private var selfHistory: [(at: Date, ns: UInt64)] = []
    var islandReady: Bool { (selfHistory.last?.at.timeIntervalSince(selfHistory.first?.at ?? .distantFuture) ?? 0) >= 1.4 }
    private(set) var averages: [String: Double] = UserDefaults.standard.dictionary(forKey: "usageAverages") as? [String: Double] ?? [:]
    private var helperLast: (pid: pid_t, cpu: UInt64)?
    var isOn: (String) -> Bool = { _ in true }
    var helperPID: () -> pid_t? = { nil }
    private(set) var helperMem = 0
    private var timer: Timer?
    private var samples = 0
    /// At least one sample taken: a feature with nothing counted yet has simply done no work.
    var sampled: Bool { samples > 0 }

    /// Settings opened (with Measure costs on): counting starts now, fresh.
    func start() {
        guard timer == nil else { return }
        Usage.on = true
        recent = [:]; island = 0; samples = 0; helperLast = nil; helperMem = 0
        last = Usage.snapshot(); lastSelf = Usage.selfNS(); lastAt = Date(); lastTimings = Usage.timingCount()
        _ = Usage.pairNS
        // Island's own figure starts half a second in: the click that opened the window (or turned
        // Measure costs on) isn't counted as Island's steady cost, and the first figure shows at 2 s.
        selfHistory = []
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.running, self.selfHistory.isEmpty else { return }
            self.selfHistory = [(Date(), Usage.selfNS())]
        }
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.sample() }
        t.tolerance = 0.3
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    /// Settings closed, or Measure costs off: nothing is counted or read any more.
    func stop() {
        guard timer != nil || Usage.on else { return }
        Usage.on = false
        timer?.invalidate(); timer = nil
        recent = [:]; island = 0; helperLast = nil; helperMem = 0
        UserDefaults.standard.set(averages, forKey: "usageAverages")
    }
    var running: Bool { timer != nil }

    private var lastTimings: UInt64 = 0
    func sample() {
        // Measuring's own work is counted too: this sampling, the cost lines it feeds (counted in
        // refreshUsage), and every feature's begin/end pair while it's on.
        let own = Usage.begin("measureCosts"); defer { Usage.end(own) }
        let timings = Usage.timingCount()
        if timings >= lastTimings { Usage.add("measureCosts", UInt64(Double(timings - lastTimings) * Usage.pairNS)) }
        lastTimings = timings
        // The perl helper runs as its own process: its CPU is added to Other music apps here.
        if let pid = helperPID(), let p = Usage.process(pid) {
            if let h = helperLast, h.pid == pid, p.cpu >= h.cpu { Usage.add("findMusicApps", p.cpu - h.cpu) }
            helperLast = (pid, p.cpu); helperMem = p.mem
        } else { helperLast = nil; helperMem = 0 }
        let now = Date(), secs = max(now.timeIntervalSince(lastAt), 0.5)
        let snap = Usage.snapshot(), me = Usage.selfNS()
        for (k, v) in snap {
            let pct = Double(v &- (last[k] ?? 0)) / 1e9 / secs * 100
            recent[k] = recent[k].map { $0 * 0.6 + pct * 0.4 } ?? pct
            // Long average while on: only windows where the feature was on count.
            if isOn(k) { averages[k] = averages[k].map { $0 * 0.9 + pct * 0.1 } ?? pct }
        }
        if !selfHistory.isEmpty {
            selfHistory = (selfHistory + [(now, me)]).filter { now.timeIntervalSince($0.at) <= 10.5 }
            if let first = selfHistory.first, now.timeIntervalSince(first.at) >= 1.4 {
                island = Double(me &- first.ns) / 1e9 / now.timeIntervalSince(first.at) * 100
            }
        }
        last = snap; lastSelf = me; lastAt = now
        samples += 1
        if samples % 30 == 0 { UserDefaults.standard.set(averages, forKey: "usageAverages") }   // once a minute
    }
}

