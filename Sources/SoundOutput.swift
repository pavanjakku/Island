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

// MARK: - Sound output devices (CoreAudio)

struct OutputDevice { let id: AudioObjectID; let name: String; let kind: UInt32 }

func outputSymbol(name: String, kind: UInt32) -> String {
    switch kind {
    case kAudioDeviceTransportTypeBuiltIn: return "laptopcomputer"
    case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return headphoneSymbol(name)
    case kAudioDeviceTransportTypeAirPlay: return "airplay.audio"
    case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "tv"
    default: return "hifispeaker"
    }
}

/// Reads a 32-bit Core Audio property (device IDs, flags, transport types).
private func audioProperty(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                           scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, _ value: inout UInt32) -> Bool {
    var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var size = UInt32(MemoryLayout<UInt32>.size)
    return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value) == noErr
}

/// Visible devices that can play sound (skips hidden ones and Island's own level meter).
func outputDevices() -> [OutputDevice] {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                          mScope: kAudioObjectPropertyScopeGlobal,
                                          mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr
    else { return [] }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr
    else { return [] }
    return ids.compactMap { id in
        var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                 mScope: kAudioObjectPropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var ssize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &ssize) == noErr, ssize > 0 else { return nil }
        var hidden: UInt32 = 0
        if audioProperty(id, kAudioDevicePropertyIsHidden, &hidden), hidden != 0 { return nil }
        var naddr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                               mScope: kAudioObjectPropertyScopeGlobal,
                                               mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        var nsize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &naddr, 0, nil, &nsize, &name) == noErr,
              let n = name?.takeRetainedValue() as String?, n != "Island Level Meter" else { return nil }
        var kind: UInt32 = 0
        _ = audioProperty(id, kAudioDevicePropertyTransportType, &kind)
        if kind == kAudioDeviceTransportTypeAggregate || kind == kAudioDeviceTransportTypeVirtual { return nil }
        return OutputDevice(id: id, name: n, kind: kind)
    }
}

/// Is the current output muted or at volume 0? (Reads the device's settings; listens to nothing.)
func outputIsSilent() -> Bool {
    let dev = defaultOutputID()
    guard dev != 0 else { return false }
    var muted: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput,
                                       mElement: kAudioObjectPropertyElementMain)
    if AudioObjectHasProperty(dev, &a), AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &muted) == noErr, muted != 0 { return true }
    var vol: Float32 = 1
    size = UInt32(MemoryLayout<Float32>.size)
    a.mSelector = kAudioHardwareServiceDeviceProperty_VirtualMainVolume
    if AudioObjectHasProperty(dev, &a), AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &vol) == noErr { return vol < 0.005 }
    a.mSelector = kAudioDevicePropertyVolumeScalar; a.mElement = 1                   // fallback: left channel
    if AudioObjectHasProperty(dev, &a), AudioObjectGetPropertyData(dev, &a, 0, nil, &size, &vol) == noErr { return vol < 0.005 }
    return false
}

/// Whether the current output is muted or at volume 0 (and when its delay or format changes), kept up to date by macOS's own change signals
/// (mute, volume, another output chosen) instead of asking the device a few times a second: on AirPods
/// each ask took ~1.7 ms, a sixth of Island's work while music played. Read `isSilent` freely.
final class OutputSilence {
    static let shared = OutputSilence()
    private(set) var isSilent = false
    var onChange: ((Bool) -> Void)?
    /// The output's delay or format changed (AirPods switching to call mode and back).
    var onFormat: (() -> Void)?
    private var device = AudioObjectID(0)
    private var listened: [AudioObjectPropertyAddress] = []
    private var formatListened: [AudioObjectPropertyAddress] = []
    private let listener: AudioObjectPropertyListenerBlock
    private let formatListener: AudioObjectPropertyListenerBlock

    private init() {
        var me: OutputSilence?
        listener = { _, _ in DispatchQueue.main.async { me?.recheck() } }
        formatListener = { _, _ in DispatchQueue.main.async { me?.onFormat?() } }
        me = self
        var def = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                             mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &def, .main) { [weak self] _, _ in
            self?.follow()
        }
        follow()
    }

    /// Listens to the current output's mute and volume (again after another output is chosen).
    private func follow() {
        for var a in listened { AudioObjectRemovePropertyListenerBlock(device, &a, nil, listener) }
        for var a in formatListened { AudioObjectRemovePropertyListenerBlock(device, &a, nil, formatListener) }
        listened = []; formatListened = []
        device = defaultOutputID()
        if device != 0 {
            let out = kAudioDevicePropertyScopeOutput
            for (sel, el) in [(kAudioDevicePropertyMute, kAudioObjectPropertyElementMain),
                              (kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyElementMain),
                              (kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyElementMain),
                              (kAudioDevicePropertyVolumeScalar, AudioObjectPropertyElement(1))] {
                var a = AudioObjectPropertyAddress(mSelector: sel, mScope: out, mElement: el)
                if AudioObjectHasProperty(device, &a), AudioObjectAddPropertyListenerBlock(device, &a, nil, listener) == noErr {
                    listened.append(a)
                }
            }
            for (sel, scope) in [(kAudioDevicePropertyLatency, out), (kAudioDevicePropertySafetyOffset, out),
                                 (kAudioDevicePropertyStreams, out), (kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal),
                                 (kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal)] {
                var a = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
                if AudioObjectHasProperty(device, &a), AudioObjectAddPropertyListenerBlock(device, &a, nil, formatListener) == noErr {
                    formatListened.append(a)
                }
            }
        }
        recheck()
    }

    /// Reads it again (a change signal, another output, or the slow safety check every few seconds).
    func recheck() {
        let now = outputIsSilent()
        guard now != isSilent else { return }
        isSilent = now
        onChange?(now)
    }
}

func defaultOutputID() -> AudioObjectID {
    var id = AudioObjectID(0)
    _ = audioProperty(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, &id)
    return id
}

/// How long sound takes from the Mac to your ears on this output, as the device reports it (what video
/// players use to keep lips in sync): ~170 ms for AirPods, a few ms for the built-in speakers.
func outputLatency(_ id: AudioObjectID) -> TimeInterval {
    let out = kAudioObjectPropertyScopeOutput
    var rate = Float64(0), size = UInt32(MemoryLayout<Float64>.size)
    var ra = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                        mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    guard AudioObjectGetPropertyData(id, &ra, 0, nil, &size, &rate) == noErr, rate > 0 else { return 0 }
    var latency: UInt32 = 0, safety: UInt32 = 0, buffer: UInt32 = 0, stream: UInt32 = 0
    _ = audioProperty(id, kAudioDevicePropertyLatency, scope: out, &latency)
    _ = audioProperty(id, kAudioDevicePropertySafetyOffset, scope: out, &safety)
    _ = audioProperty(id, kAudioDevicePropertyBufferFrameSize, &buffer)
    var sa = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: out, mElement: kAudioObjectPropertyElementMain)
    var ss: UInt32 = 0
    if AudioObjectGetPropertyDataSize(id, &sa, 0, nil, &ss) == noErr, ss >= UInt32(MemoryLayout<AudioStreamID>.size) {
        var streams = [AudioStreamID](repeating: 0, count: Int(ss) / MemoryLayout<AudioStreamID>.size)
        if AudioObjectGetPropertyData(id, &sa, 0, nil, &ss, &streams) == noErr, let first = streams.first {
            _ = audioProperty(first, kAudioStreamPropertyLatency, &stream)
        }
    }
    let frames = Double(latency) + Double(safety) + Double(buffer) + Double(stream)
    return min(max(frames / rate, 0), 0.5)        // never hold the bars back more than half a second
}

func setDefaultOutput(_ id: AudioObjectID) {
    var dev = id
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                          mScope: kAudioObjectPropertyScopeGlobal,
                                          mElement: kAudioObjectPropertyElementMain)
    AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil,
                               UInt32(MemoryLayout<AudioObjectID>.size), &dev)
}

