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

// MARK: - App

// MARK: - Other apps' sound

/// Which apps are sending sound out right now, read from Core Audio's process list.
/// Only a yes/no per app: nothing is listened to or recorded, and no permission is needed.
enum OtherAudio {
    struct Source { let id: AudioObjectID; let bundle: String; let pid: pid_t }

    /// Apple apps whose sound counts as "watching or listening to something else".
    private static let appleApps = ["com.apple.Safari", "com.apple.WebKit", "com.apple.QuickTimePlayerX",
                                    "com.apple.TV", "com.apple.podcasts", "com.apple.FaceTime",
                                    "com.apple.Photos", "com.apple.iBooksX", "com.apple.mobilephone",
                                    "com.apple.avconferenced"]
    /// The music players themselves, and Island.
    private static let ownMusic = MusicPlayers.bundles + ["local.island"]

    // Who each audio process is never changes, so it's looked up once and remembered; and only
    // processes that could count (videos, browsers, calls — not the ~50 macOS services) are asked
    // whether they're making sound. (Asking everything twice a second was the island's biggest
    // CPU cost. macOS doesn't announce when a process starts or stops sound, so it's still a check.)
    private static var identity: [AudioObjectID: (bundle: String, pid: pid_t)] = [:]

    static func playing() -> [Source] {
        var addr = prop(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        let present = Set(ids)
        identity = identity.filter { present.contains($0.key) }            // forget apps that quit
        let autoMusic = AutoPlayer.shared.musicBundle
        return ids.compactMap { id in
            guard let who = identityOf(id), counts(who.bundle) else { return nil }
            // The music app Now Playing found (and a web page playing for it) is the music, not other sound.
            if let autoMusic, who.bundle.hasPrefix(autoMusic)
                || (who.bundle.hasPrefix("com.apple.WebKit") && ResponsibleApp.bundle(of: who.pid) == autoMusic) { return nil }
            var on: UInt32 = 0
            var sz = UInt32(MemoryLayout<UInt32>.size)
            var a = prop(kAudioProcessPropertyIsRunningOutput)
            guard AudioObjectGetPropertyData(id, &a, 0, nil, &sz, &on) == noErr, on != 0 else { return nil }
            return Source(id: id, bundle: who.bundle, pid: who.pid)
        }
    }

    private static func counts(_ bundle: String) -> Bool {
        if bundle.isEmpty || ownMusic.contains(where: { bundle.hasPrefix($0) }) { return false }
        if !bundle.contains(".") { return false }              // macOS sound daemons (systemsoundserverd)
        if bundle.hasPrefix("com.apple."), !appleApps.contains(where: { bundle.hasPrefix($0) }) { return false }
        return true
    }

    private static func identityOf(_ id: AudioObjectID) -> (bundle: String, pid: pid_t)? {
        if let i = identity[id] { return i }
        var name: Unmanaged<CFString>?
        var sz = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var a = prop(kAudioProcessPropertyBundleID)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &sz, &name) == noErr, let n = name else { return nil }
        var pid: pid_t = 0
        sz = UInt32(MemoryLayout<pid_t>.size)
        a = prop(kAudioProcessPropertyPID)
        AudioObjectGetPropertyData(id, &a, 0, nil, &sz, &pid)
        var bundle = n.takeRetainedValue() as String
        // A WebKit helper playing for a music player (Tunes) is that player's own music, not "other sound".
        if bundle.hasPrefix("com.apple.WebKit"), let owner = ResponsibleApp.bundle(of: pid),
           MusicPlayers.bundles.contains(owner) { bundle = owner }
        let i = (bundle, pid)
        identity[id] = i
        return i
    }

    /// The app's icon (for a helper process, the main app that contains it); nil for calls.
    static func icon(of s: Source) -> NSImage? {
        if s.bundle == "com.apple.avconferenced" { return nil }
        if s.bundle.hasPrefix("com.apple.WebKit") { return appIcon(atPath: "/Applications/Safari.app") }
        guard let path = NSRunningApplication(processIdentifier: s.pid)?.bundleURL?.path else { return nil }
        // ".../Google Chrome.app/Contents/Frameworks/.../Google Chrome Helper.app" → the outer app
        let outer = path.range(of: ".app/").map { String(path[..<$0.lowerBound]) + ".app" } ?? path
        return appIcon(atPath: outer)
    }

    /// The app's colour, from its icon (green for calls).
    static func color(of s: Source) -> NSColor {
        if s.bundle == "com.apple.avconferenced" { return .systemGreen }
        return appColor(for: icon(of: s))
    }

    /// A readable app name ("Stremio", "Google Chrome"), not the helper process's.
    static func name(of s: Source) -> String {
        var n = NSRunningApplication(processIdentifier: s.pid)?.localizedName ?? s.bundle
        if let r = n.range(of: " Helper") { n = String(n[..<r.lowerBound]) }
        if s.bundle.hasPrefix("com.apple.WebKit") { n = "Safari" }
        if s.bundle == "com.apple.avconferenced" { n = "Call" }
        return shortAppName(n)
    }

    /// UID of the Mac's built-in speakers (only used as a silent clock), else the current output.
    static func builtInSpeakersUID() -> String? {
        var addr = prop(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &ids) == noErr else { return nil }
        func uid(_ id: AudioObjectID) -> String? {
            var a = prop(kAudioDevicePropertyDeviceUID)
            var u: Unmanaged<CFString>?
            var sz = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(id, &a, 0, nil, &sz, &u) == noErr, let u else { return nil }
            return u.takeRetainedValue() as String
        }
        for id in ids {
            var a = prop(kAudioDevicePropertyTransportType)
            var t: UInt32 = 0
            var sz = UInt32(MemoryLayout<UInt32>.size)
            AudioObjectGetPropertyData(id, &a, 0, nil, &sz, &t)
            var out = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                 mScope: kAudioObjectPropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
            var outSize: UInt32 = 0
            AudioObjectGetPropertyDataSize(id, &out, 0, nil, &outSize)
            if t == kAudioDeviceTransportTypeBuiltIn, outSize > 0, let u = uid(id) { return u }
        }
        var d = AudioObjectID(0)
        var dsz = UInt32(MemoryLayout<AudioObjectID>.size)
        var da = prop(kAudioHardwarePropertyDefaultOutputDevice)
        guard AudioObjectGetPropertyData(sys, &da, 0, nil, &dsz, &d) == noErr else { return nil }
        return uid(d)
    }

    private static func prop(_ sel: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }
}

/// Measures how loud one other app really is, for a short while, so a notification beep
/// (which can leave an app's sound channel open for seconds) isn't mistaken for a video.
/// Only a loudness number is kept; the sound itself is thrown away.
final class LoudnessProbe {
    let process: AudioObjectID
    let started = Date()
    /// Start of the current check window (reset each time the music starts again).
    var windowStart = Date()
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "island.loudness", qos: .utility)
    private let lock = NSLock()
    private var loudFrames = 0, allFrames = 0
    /// Half-second checks in a row with no sound.
    var quietTicks = 0
    /// Share of sound in each of the last 5 half-second checks (2.5 s).
    var recent: [Double] = []
    /// The app is playing for real right now (after ~2 s of sound).
    var sounding = false
    /// We've seen this app silent (or watched it start), so its next sound is a fresh start:
    /// a resumed video, not one that was already playing when you pressed play on the music.
    var armed = false
    /// You brought the music back over this app (clicked the Paused notice): leave it alone until
    /// it goes silent for 3 s (a real pause), then normal rules again.
    var keepMusic = false
    /// Last time this app was silent (checked even while the music is paused, for the app that paused it).
    var lastSilentAt = Date.distantPast

    init?(process: AudioObjectID) {
        self.process = process
        let desc = CATapDescription(stereoMixdownOfProcesses: [process])
        desc.uuid = UUID()
        desc.muteBehavior = .unmuted
        desc.isPrivate = true
        var tap = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateProcessTap(desc, &tap) == noErr else { return nil }
        tapID = tap
        guard let clock = OtherAudio.builtInSpeakersUID() else { stop(); return nil }
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Island Loudness Check",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: clock,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: clock]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: false,
                                               kAudioSubTapUIDKey: desc.uuid.uuidString]],
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &agg) == noErr else { stop(); return nil }
        aggregateID = agg
        var proc: AudioDeviceIOProcID?
        let st = AudioDeviceCreateIOProcIDWithBlock(&proc, agg, queue) { [weak self] _, input, _, _, _ in
            self?.measure(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)))
        }
        guard st == noErr, let proc else { stop(); return nil }
        procID = proc
        guard AudioDeviceStart(agg, proc) == noErr else { stop(); return nil }
    }

    private func measure(_ list: UnsafeMutableAudioBufferListPointer) {
        let _u = Usage.begin("pauseForOtherAudio"); defer { Usage.end(_u) }
        var loudest: Float = 0
        var frames = 0
        for buf in list {
            guard let data = buf.mData else { continue }
            let count = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            var rms: Float = 0
            vDSP_rmsqv(data.assumingMemoryBound(to: Float.self), 1, &rms, vDSP_Length(count))
            loudest = max(loudest, rms)
            frames = max(frames, count / max(Int(buf.mNumberChannels), 1))
        }
        lock.lock()
        allFrames += frames
        if loudest > 0.002 { loudFrames += frames }   // quiet dialogue counts too
        lock.unlock()
    }

    /// Share of the time since the last call that had real sound (0…1), or nil if no audio arrived.
    func takeLoudShare() -> Double? {
        lock.lock(); defer { lock.unlock() }
        defer { loudFrames = 0; allFrames = 0 }
        return allFrames > 0 ? Double(loudFrames) / Double(allFrames) : nil
    }

    func stop() {
        if let procID, aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil
        if aggregateID != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregateID) }
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        tapID = AudioObjectID(kAudioObjectUnknown)
    }
    deinit { stop() }
}

