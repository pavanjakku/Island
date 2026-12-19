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

// MARK: - Helpers

/// Event log for testing hover timing; only when
/// `defaults write local.island.notch debugHover -bool true` (writes Island.noindex/hover.log).
func debugHoverLog(_ event: String) {
    guard UserDefaults.standard.bool(forKey: "debugHover") else { return }
    let url = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Island.noindex/hover.log")
    let line = String(format: "%.2f %@\n", Date().timeIntervalSince1970, event)
    if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile() }
    else { try? line.write(to: url, atomically: true, encoding: .utf8) }
}

let springy = Animation(TrimmedSpring(response: 0.42, damping: 0.78))

/// SwiftUI's spring, ended once less than 0.2% of the move is left. SwiftUI runs it until it has fully
/// settled (0.81 s for the island's spring, ~97 frames at 120 Hz), redrawing the whole island every
/// frame (~2 ms each), though the last third moves it less than half a pixel. Ended here it's the same
/// motion in ~67 frames (0.56 s); the last step is under 0.5 pt even when the island grows 210 pt.
struct TrimmedSpring: CustomAnimation {
    let spring: Spring
    let end: TimeInterval
    init(response: Double, damping: Double) {
        spring = Spring(response: response, dampingRatio: damping)
        // An underdamped spring's swing shrinks by e^(-damping·ω·t) (ω = 2π / response); 1.3 covers the
        // overshoot. Stop when that's under 0.2% of the move.
        end = log(1.3 / 0.002) / (damping * 2 * .pi / response)
    }
    func animate<V: VectorArithmetic>(value: V, time: TimeInterval, context: inout AnimationContext<V>) -> V? {
        time >= end ? nil : spring.value(target: value, time: time)
    }
    func velocity<V: VectorArithmetic>(value: V, time: TimeInterval, context: AnimationContext<V>) -> V? {
        spring.velocity(target: value, time: time)
    }
}

func timeText(_ seconds: Double) -> String {
    let s = max(0, Int(seconds.rounded()))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
                     : String(format: "%d:%02d", s / 60, s % 60)
}

func batterySymbol(_ b: BatteryInfo) -> String {
    if b.charging || b.onAC { return "battery.100percent.bolt" }
    switch b.percent {
    case 88...: return "battery.100percent"
    case 63...: return "battery.75percent"
    case 38...: return "battery.50percent"
    case 13...: return "battery.25percent"
    default: return "battery.0percent"
    }
}

// MARK: - Actions the views can trigger

struct IslandActions {
    var playPause: () -> Void
    var chooseOutput: () -> Void
    var next: () -> Void
    var previous: () -> Void
    var expand: () -> Void
    var toggleClipboard: () -> Void
    var clearClips: () -> Void = {}
    var openSiri: () -> Void
    var openSettings: () -> Void = {}
    var copyClip: (ClipItem) -> Void
    var deleteClip: (ClipItem) -> Void
    var openClipboard: () -> Void
    var pinClip: (ClipItem) -> Void
    var openClip: (ClipItem) -> Void
    var copyText: (ClipItem) -> Void = { _ in }
    var dragClip: (ClipItem) -> Void = { _ in }
    var undoPause: () -> Void
    var openPlayer: () -> Void
    var seek: (Double) -> Void
    var openApp: (String) -> Void = { _ in }
}

