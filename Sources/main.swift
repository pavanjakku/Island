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

// ── App start. tests/rules.sh builds every other file in Sources with its own tests in place of this one.
// Who asked Island to quit: the signal's sender is noted by a tiny handler (it may only store a
// number), then written to quit.log by the normal quit below. A rebuild or ./disable.sh shows as launchd.
var termSender: pid_t = 0
var termAction = sigaction()
termAction.__sigaction_u.__sa_sigaction = { _, info, _ in termSender = info?.pointee.si_pid ?? 0 }
termAction.sa_flags = SA_SIGINFO
sigaction(SIGTERM, &termAction, nil)

/// "name (pid), started by parent (pid)" for the process that sent the quit.
func describeProcess(_ pid: pid_t) -> String {
    func name(_ pid: pid_t) -> String {
        var buf = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 ? String(cString: buf) : "gone"
    }
    guard pid > 0 else { return "unknown" }
    var info = proc_bsdinfo()
    let parent = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 ? pid_t(info.pbi_ppid) : 0
    return "\(name(pid)) (\(pid))" + (parent > 0 ? ", started by \(name(parent)) (\(parent))" : "")
}

let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
termSource.setEventHandler {
    let url = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Island.noindex/quit.log")
    let old = (try? String(contentsOf: url, encoding: .utf8))?.split(separator: "\n").suffix(19).map(String.init) ?? []
    let line = "\(Date().formatted(date: .numeric, time: .standard)) quit asked by \(describeProcess(termSender))"
    try? (old + [line]).joined(separator: "\n").appending("\n").write(to: url, atomically: true, encoding: .utf8)
    exit(0)
}
termSource.resume()

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
