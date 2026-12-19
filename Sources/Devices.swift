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

// MARK: - Battery (IOKit power sources)

func readBattery() -> BatteryInfo? {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
    for ps in list {
        guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
              (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
              let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0
        else { continue }
        let full = d[kIOPSTimeToFullChargeKey] as? Int ?? -1
        return BatteryInfo(percent: Int((Double(cur) / Double(max) * 100).rounded()),
                           charging: d[kIOPSIsChargingKey] as? Bool ?? false,
                           onAC: (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue,
                           minutesToFull: full > 0 ? full : nil)
    }
    return nil
}

// MARK: - Headphones (CoreAudio default output + Bluetooth battery from system_profiler)

func defaultOutputDevice() -> (name: String, bluetooth: Bool)? {
    var id = AudioObjectID(0)
    var size = UInt32(MemoryLayout<AudioObjectID>.size)
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                          mScope: kAudioObjectPropertyScopeGlobal,
                                          mElement: kAudioObjectPropertyElementMain)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr
    else { return nil }

    var name: Unmanaged<CFString>?
    size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    addr.mSelector = kAudioObjectPropertyName
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &name) == noErr, let n = name else { return nil }

    var transport: UInt32 = 0
    size = UInt32(MemoryLayout<UInt32>.size)
    addr.mSelector = kAudioDevicePropertyTransportType
    AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &transport)
    let bt = transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    return (n.takeRetainedValue() as String, bt)
}

/// Is this Bluetooth device made by Apple (AirPods, Beats)? macOS shows its own popup for those.
func isAppleBluetooth(named name: String) -> Bool {
    let n = name.lowercased()
    if n.contains("airpods") || n.contains("beats") { return true }
    return bluetoothProps(named: name)?["device_vendorID"] as? String == "0x004C"
}

/// Runs a helper program (tmutil, lsof, system_profiler) and returns what it printed, or nil if it
/// didn't finish within `limit` seconds. The deadline holds even when the helper can't be stopped
/// (stuck on a network drive that went away) or a process it started keeps its output open: Island
/// stops waiting, force-stops it and moves on, so its feature just tries again next time.
/// Always called off the main thread.
func runTool(_ path: String, _ args: [String], limit: Double, usage: String? = nil) -> Data? {
    // Its CPU, for Settings: macOS adds a finished child's time to RUSAGE_CHILDREN (two helpers that
    // finish at the same moment can be counted to either feature).
    let counting = usage != nil && Usage.on
    let before = counting ? Usage.childrenNS() : 0
    defer { if counting, let usage, Usage.on { let after = Usage.childrenNS(); if after > before { Usage.add(usage, after - before) } } }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let finished = DispatchSemaphore(value: 0)
    let box = ToolOutput()
    DispatchQueue.global(qos: .utility).async {
        box.data = pipe.fileHandleForReading.readDataToEndOfFile()   // until it closes its output
        finished.signal()
    }
    guard finished.wait(timeout: .now() + limit) == .success else {
        kill(p.processIdentifier, SIGKILL)       // the reader above ends whenever the output closes
        return nil
    }
    let exited = DispatchSemaphore(value: 0)
    DispatchQueue.global(qos: .utility).async { p.waitUntilExit(); exited.signal() }
    guard exited.wait(timeout: .now() + 2) == .success else { kill(p.processIdentifier, SIGKILL); return nil }
    return p.terminationReason == .uncaughtSignal ? nil : box.data
}

/// What a helper printed, handed from the thread that reads it.
private final class ToolOutput: @unchecked Sendable { var data = Data() }

/// system_profiler's details for a connected Bluetooth device.
func bluetoothProps(named name: String) -> [String: Any]? {
    guard let data = runTool("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"], limit: 15, usage: "alertsAll") else { return nil }
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let sections = json["SPBluetoothDataType"] as? [[String: Any]] else { return nil }
    for section in sections {
        for entry in section["device_connected"] as? [[String: Any]] ?? [] {
            if let props = entry[name] as? [String: Any] { return props }
        }
    }
    return nil
}

/// A connected Bluetooth device's battery for the open island's ring.
struct DeviceBattery: Equatable {
    let name: String
    let symbol: String
    let percent: Int        // the lowest part (an AirPod, not the case)
    let detail: String      // "L 40% · R 41% · case 26%" or "62%"
    var isAudio = false     // headphones or a speaker: shown only while the Mac can play through it
    var charging = false    // the part shown is charging (AirPods both in their case)
    var caseLevel: Int? = nil       // AirPods' case: shown in the ring for 3 s (after opening, or put on its charger)
    var caseSymbol: String? = nil
    var caseCharging = false
}

/// Headphones and speakers stay "connected" over Bluetooth for a while after AirPods go back in
/// their case, though the Mac already stopped using them for sound. Keep only those it can still play
/// through (a sound output with the same name); a mouse or keyboard isn't affected.
func playable(_ devices: [DeviceBattery]) -> [DeviceBattery] {
    guard devices.contains(where: { $0.isAudio }) else { return devices }
    let outputs = Set(outputDevices().map(\.name))
    return devices.filter { !$0.isAudio || outputs.contains($0.name) }
}

func isAudioKind(_ kind: String) -> Bool {
    ["headphone", "headset", "speaker"].contains { kind.contains($0) }
}

/// Each AirPod's level and whether it sits in its case (charging there), and the case's level and
/// whether it's charging ("Case"), by AirPods name, from macOS's
/// accessory power sources (what the battery widget uses): ["Pavan's AirPods Pro": ["Left": (99, false), "Right": (100, true)]].
/// system_profiler gives both levels but not which one is in the case.
private typealias PowerSourcesByType = @convention(c) (Int32) -> Unmanaged<CFTypeRef>?
/// Looked up once: macOS's own call for every power source, AirPods parts included (not in the public list).
private let powerSourcesByType: PowerSourcesByType? = dlsym(UnsafeMutableRawPointer(bitPattern: -2),   // RTLD_DEFAULT
                                                            "IOPSCopyPowerSourcesByType").map { unsafeBitCast($0, to: PowerSourcesByType.self) }

func airPodParts() -> [String: [String: (percent: Int, inCase: Bool)]] {
    guard let info = powerSourcesByType?(0)?.takeRetainedValue(),               // 0 = every source (AirPods parts included)
          let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return [:] }
    var out: [String: [String: (percent: Int, inCase: Bool)]] = [:]
    for ps in list {
        guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
              let name = d["Name"] as? String, let part = d["Part Identifier"] as? String,
              ["Left", "Right", "Case"].contains(part), let pct = d["Current Capacity"] as? Int else { continue }
        let inCase = (d["Power Source State"] as? String) == "AC Power" || (d["Is Charging"] as? Bool ?? false)
        // The case is listed under its own name ("Pavan's AirPods Pro Case"): file it under the AirPods'.
        let owner = part == "Case" && name.hasSuffix(" Case") ? String(name.dropLast(5)) : name
        out[owner, default: [:]][part] = (pct, inCase)
    }
    return out
}

/// Battery levels IOKit has for Bluetooth input devices (Magic Mouse, Keyboard, Trackpad),
/// keyed by address in IOKit's form ("bc-89-a7-e6-66-d2").
func hidBatteryLevels() -> [String: Int] {
    var out: [String: Int] = [:]
    var iter: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleDeviceManagementHIDEventService"), &iter) == KERN_SUCCESS else { return out }
    defer { IOObjectRelease(iter) }
    while true {
        let s = IOIteratorNext(iter)
        if s == 0 { break }
        defer { IOObjectRelease(s) }
        guard let p = IORegistryEntryCreateCFProperty(s, "BatteryPercent" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? Int,
              let a = IORegistryEntryCreateCFProperty(s, "DeviceAddress" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
        else { continue }
        out[a.lowercased().replacingOccurrences(of: ":", with: "-")] = p
    }
    return out
}

/// Every connected Bluetooth device that reports a battery, lowest first. Runs system_profiler
/// (~0.2 s): call it off the main thread.
func connectedDeviceBatteries() -> [DeviceBattery] {
    guard let data = runTool("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"], limit: 15, usage: "showDevices"),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let sections = json["SPBluetoothDataType"] as? [[String: Any]] else { return [] }
    var out: [DeviceBattery] = []
    let buds = airPodParts()
    let hid = hidBatteryLevels()
    for section in sections {
        for entry in section["device_connected"] as? [[String: Any]] ?? [] {
            for (name, value) in entry {
                guard let props = value as? [String: Any] else { continue }
                func pct(_ k: String) -> Int? { (props[k] as? String).flatMap { Int($0.replacingOccurrences(of: "%", with: "")) } }
                let l = pct("device_batteryLevelLeft"), r = pct("device_batteryLevelRight")
                // A Magic Mouse/Keyboard/Trackpad: newer macOS leaves its level out of system_profiler,
                // so take IOKit's for the same Bluetooth address.
                let address = (props["device_address"] as? String)?.lowercased().replacingOccurrences(of: ":", with: "-")
                let main = pct("device_batteryLevelMain") ?? address.flatMap { hid[$0] }
                let caseLevel = pct("device_batteryLevelCase")
                guard var lowest = [l, r].compactMap({ $0 }).min() ?? main else { continue }
                var parts: [String] = []
                if let l, let r { parts = l == r ? ["\(l)%"] : ["L \(l)%", "R \(r)%"] }
                else { parts = ["\(lowest)%"] }
                let kind = (props["device_minorType"] as? String ?? "").lowercased()
                var symbol = deviceSymbol(kind: kind, name: name)
                // One AirPod in your ear, the other in the case: show that one, with its own level.
                if let b = buds[name], let lb = b["Left"], let rb = b["Right"], lb.inCase != rb.inCase {
                    let left = !lb.inCase
                    let worn = left ? lb : rb, docked = left ? rb : lb
                    lowest = worn.percent
                    parts = ["\(left ? "L" : "R") \(worn.percent)%", "\(left ? "R" : "L") \(docked.percent)% in case"]
                    symbol = singleAirPodSymbol(symbol, left: left)
                }
                var charging = false
                if let b = buds[name], let lb = b["Left"], let rb = b["Right"], lb.inCase, rb.inCase { charging = true }
                let caseCharging = buds[name]?["Case"]?.inCase ?? false
                if let caseLevel { parts.append("case \(caseLevel)%" + (caseCharging ? " charging" : "")) }
                out.append(DeviceBattery(name: name, symbol: symbol, percent: lowest, detail: parts.joined(separator: " · "),
                                         isAudio: isAudioKind(kind), charging: charging, caseLevel: caseLevel,
                                         caseSymbol: caseLevel == nil ? nil : caseSymbol(deviceSymbol(kind: kind, name: name)),
                                         caseCharging: caseCharging))
            }
        }
    }
    return ringOrder(playable(out))
}

/// The ring's order: a mouse, keyboard or trackpad at 20% or under first (lowest first), then
/// headphones (AirPods), then the rest, each lowest first. The ring rests on the first.
func ringOrder(_ devices: [DeviceBattery]) -> [DeviceBattery] {
    func rank(_ d: DeviceBattery) -> Int { !d.isAudio && d.percent <= 20 ? 0 : d.isAudio ? 1 : 2 }
    return devices.sorted { (rank($0), $0.percent) < (rank($1), $1.percent) }
}

/// "L 84%  R 80%" style battery text for a connected Bluetooth device, or nil.
func bluetoothBattery(named name: String) -> (text: String, lowest: Int)? {
    guard let data = runTool("/usr/sbin/system_profiler", ["SPBluetoothDataType", "-json"], limit: 15, usage: "alertsAll") else { return nil }
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let sections = json["SPBluetoothDataType"] as? [[String: Any]] else { return nil }
    for section in sections {
        for entry in section["device_connected"] as? [[String: Any]] ?? [] {
            guard let props = entry[name] as? [String: Any] else { continue }
            func pct(_ k: String) -> Int? { (props[k] as? String).flatMap { Int($0.replacingOccurrences(of: "%", with: "")) } }
            let l = pct("device_batteryLevelLeft"), r = pct("device_batteryLevelRight")
            let single = pct("device_batteryLevelMain")
            if let l, let r { return (l == r ? "\(l)%" : "L \(l)%  R \(r)%", min(l, r)) }
            if let v = single ?? l ?? r { return ("\(v)%", v) }
        }
    }
    return nil
}

/// A Bluetooth device's icon from its kind (system_profiler's minor type, lowercased) and name.
func deviceSymbol(kind: String, name: String) -> String {
    switch true {
    case kind.contains("headphone") || kind.contains("headset"): return headphoneSymbol(name)
    case kind.contains("mouse"): return "magicmouse.fill"
    case kind.contains("keyboard"): return "keyboard.fill"
    case kind.contains("trackpad"): return "rectangle.and.hand.point.up.left.fill"
    case kind.contains("game"): return "gamecontroller.fill"
    case kind.contains("speaker"): return "hifispeaker.fill"
    default: return headphoneSymbol(name) == "headphones" ? "dot.radiowaves.left.and.right" : headphoneSymbol(name)
    }
}

/// The charging case's icon for a pair of AirPods ("airpodspro" → its MagSafe case).
func caseSymbol(_ pair: String) -> String {
    switch pair {
    case "airpodspro": return "airpodspro.chargingcase.wireless.fill"
    case "beats.headphones", "airpodsmax": return "battery.100percent"   // no case of their own
    default: return "airpods.chargingcase.fill"
    }
}

/// One AirPod's icon for a pair's ("airpodspro" → "airpodpro.left"); other headphones keep theirs.
func singleAirPodSymbol(_ pair: String, left: Bool) -> String {
    let side = left ? "left" : "right"
    switch pair {
    case "airpodspro": return "airpodpro.\(side)"
    case "airpods": return "airpod.\(side)"
    default: return pair
    }
}

func headphoneSymbol(_ name: String) -> String {
    let n = name.lowercased()
    if n.contains("airpods max") { return "airpodsmax" }
    if n.contains("airpods pro") { return "airpodspro" }
    if n.contains("airpods") { return "airpods" }
    if n.contains("beats") { return "beats.headphones" }
    return "headphones"
}

