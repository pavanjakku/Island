// Island — an iPhone-style Dynamic Island for the MacBook notch, built only with Apple frameworks.
//
// Idle: invisible (just the black notch).
// Compact (wings either side of the notch): timer countdown, music playing, or a meeting about to start.
// Notices (drop down for a few seconds): charger plugged/unplugged, low battery, headphones connected, timer done.
// Expanded (hover the notch): music with controls, battery, next event, timer buttons.
// Right-click the island for its settings.

import Cocoa
import SwiftUI
import IOKit.ps
import CoreAudio
import EventKit

// MARK: - Model

struct NowPlaying: Equatable {
    var app: String            // "Spotify" or "Music"
    var title: String
    var artist: String
    var isPlaying: Bool
    var position: Double
    var duration: Double
    var fetchedAt: Date
    var artworkURL: String     // Spotify only

    /// Position right now, moving smoothly between the 1-second polls.
    func livePosition(at now: Date) -> Double {
        guard isPlaying else { return position }
        return min(duration, position + now.timeIntervalSince(fetchedAt))
    }
}

struct Notice: Equatable {
    var id = UUID()
    var symbol: String
    var tint: Color
    var title: String
    var subtitle: String
    var trailing: String = ""
    var trailingTint: Color = .white
}

struct BatteryInfo: Equatable { var percent: Int; var charging: Bool; var onAC: Bool }
struct EventInfo: Equatable { var title: String; var start: Date; var end: Date }

enum IslandState: Equatable { case idle, compact, notice, expanded }
enum CompactKind: Equatable { case timer, music, event }

final class IslandModel: ObservableObject {
    // Notch geometry (points), set from the screen.
    @Published var notchWidth: CGFloat = 185
    @Published var notchHeight: CGFloat = 32

    @Published var nowPlaying: NowPlaying?
    @Published var artwork: NSImage?
    @Published var notice: Notice?
    @Published var timerEnd: Date?
    @Published var timerTotal: Double = 0
    @Published var nextEvent: EventInfo?
    @Published var battery: BatteryInfo?
    @Published var hovering = false
    @Published var now = Date()

    // Settings (right-click menu), remembered between launches.
    @Published var showMusic = UserDefaults.standard.object(forKey: "showMusic") as? Bool ?? true
    @Published var showCalendar = UserDefaults.standard.object(forKey: "showCalendar") as? Bool ?? true

    let wing: CGFloat = 54     // narrow enough to clear the menu bar items beside the notch

    var compactKind: CompactKind? {
        if let end = timerEnd, end > now { return .timer }
        if showMusic, nowPlaying?.isPlaying == true { return .music }
        if showCalendar, let e = nextEvent {
            let untilStart = e.start.timeIntervalSince(now)
            if untilStart <= 10 * 60 && untilStart > -5 * 60 { return .event }   // 10 min before to 5 min after
        }
        return nil
    }

    var state: IslandState {
        if hovering { return .expanded }
        if notice != nil { return .notice }
        if compactKind != nil { return .compact }
        return .idle
    }

    func size(for state: IslandState) -> CGSize {
        switch state {
        case .idle: return CGSize(width: notchWidth, height: notchHeight)
        case .compact: return CGSize(width: notchWidth + wing * 2, height: notchHeight)
        case .notice: return CGSize(width: max(notchWidth + 190, 380), height: notchHeight + 58)
        case .expanded: return CGSize(width: 480, height: notchHeight + 124)
        }
    }
}

// MARK: - Views

private let springy = Animation.spring(response: 0.42, dampingFraction: 0.78)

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

struct IslandView: View {
    @ObservedObject var m: IslandModel
    let actions: IslandActions

    var body: some View {
        let state = m.state
        let size = m.size(for: state)
        let radius: CGFloat = state == .idle ? 10 : (state == .compact ? 14 : 30)

        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius,
                                       style: .continuous)
                    .fill(Color.black)
                content(state)
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
                    .id(state)
            }
            .frame(width: size.width, height: size.height)
            .clipped()
            .animation(springy, value: state)
            .animation(springy, value: m.notice)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundColor(.white)
        .preferredColorScheme(.dark)
    }

    @ViewBuilder func content(_ state: IslandState) -> some View {
        switch state {
        case .idle: Color.clear
        case .compact: compact
        case .notice: if let n = m.notice { noticeView(n) }
        case .expanded: expanded
        }
    }

    // MARK: Compact: left wing + notch gap + right wing

    var compact: some View {
        HStack(spacing: 0) {
            compactLeft.frame(width: m.wing - 10, alignment: .leading).padding(.leading, 10)
            Spacer(minLength: m.notchWidth)
            compactRight.frame(width: m.wing - 10, alignment: .trailing).padding(.trailing, 10)
        }
        .frame(height: m.notchHeight)
    }

    @ViewBuilder var compactLeft: some View {
        switch m.compactKind {
        case .timer: Image(systemName: "timer").foregroundColor(.orange)
        case .music: artworkView(size: 20, corner: 5)
        case .event: Image(systemName: "calendar").foregroundColor(.red)
        case nil: EmptyView()
        }
    }

    @ViewBuilder var compactRight: some View {
        switch m.compactKind {
        case .timer:
            Text(timeText(m.timerEnd?.timeIntervalSince(m.now) ?? 0))
                .font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundColor(.orange)
        case .music: MusicBars()
        case .event:
            if let e = m.nextEvent {
                let mins = Int(ceil(e.start.timeIntervalSince(m.now) / 60))
                Text(mins > 0 ? "in \(mins)m" : "now")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundColor(.red)
            }
        case nil: EmptyView()
        }
    }

    // MARK: Notice

    func noticeView(_ n: Notice) -> some View {
        VStack(spacing: 0) {
            Spacer().frame(height: m.notchHeight)
            HStack(spacing: 12) {
                Image(systemName: n.symbol).font(.system(size: 26)).foregroundColor(n.tint).frame(width: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(n.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    if !n.subtitle.isEmpty {
                        Text(n.subtitle).font(.system(size: 12)).foregroundColor(.gray).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Text(n.trailing).font(.system(size: 17, weight: .semibold).monospacedDigit())
                    .foregroundColor(n.trailingTint)
            }
            .padding(.horizontal, 22)
            .frame(maxHeight: .infinity)
        }
    }

    // MARK: Expanded

    var expanded: some View {
        VStack(spacing: 12) {
            Spacer().frame(height: m.notchHeight - 6)
            if m.showMusic { music } else { Spacer().frame(height: 4) }
            HStack(spacing: 10) {
                batteryTile
                if m.showCalendar { eventTile }
                Spacer(minLength: 0)
                timerTile.fixedSize().layoutPriority(1)
            }
            .font(.system(size: 12))
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 14)
    }

    @ViewBuilder func artworkView(size: CGFloat, corner: CGFloat) -> some View {
        if let img = m.artwork {
            Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                .frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: corner))
        } else {
            RoundedRectangle(cornerRadius: corner).fill(Color.white.opacity(0.12))
                .frame(width: size, height: size)
                .overlay(Image(systemName: "music.note").font(.system(size: size * 0.45)).foregroundColor(.gray))
        }
    }

    @ViewBuilder var music: some View {
        if let p = m.nowPlaying {
            let pos = p.livePosition(at: m.now)
            HStack(spacing: 14) {
                artworkView(size: 58, corner: 12)
                VStack(alignment: .leading, spacing: 4) {
                    Text(p.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(p.artist).font(.system(size: 12)).foregroundColor(.gray).lineLimit(1)
                    ProgressBar(fraction: p.duration > 0 ? pos / p.duration : 0)
                    HStack {
                        Text(timeText(pos))
                        Spacer()
                        Text("-" + timeText(p.duration - pos))
                    }
                    .font(.system(size: 10).monospacedDigit()).foregroundColor(.gray)
                }
                HStack(spacing: 16) {
                    IconButton(symbol: "backward.fill", size: 16) { actions.previous() }
                    IconButton(symbol: p.isPlaying ? "pause.fill" : "play.fill", size: 22) { actions.playPause() }
                    IconButton(symbol: "forward.fill", size: 16) { actions.next() }
                }
            }
        } else {
            HStack(spacing: 14) {
                artworkView(size: 58, corner: 12)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Not Playing").font(.system(size: 14, weight: .semibold))
                    Text("Spotify or Apple Music").font(.system(size: 12)).foregroundColor(.gray)
                }
                Spacer()
            }
        }
    }

    @ViewBuilder var batteryTile: some View {
        if let b = m.battery {
            Tile {
                Image(systemName: batterySymbol(b))
                    .foregroundColor(b.charging || b.onAC ? .green : (b.percent <= 20 ? .red : .white))
                Text("\(b.percent)%").monospacedDigit()
            }
        }
    }

    var eventTile: some View {
        Tile {
            Image(systemName: "calendar").foregroundColor(.red)
            if let e = m.nextEvent {
                Text(e.title).lineLimit(1)
                Text(e.start, style: .time).foregroundColor(.gray)
            } else {
                Text("No more events today").foregroundColor(.gray).lineLimit(1)
            }
        }
        .frame(maxWidth: 200, alignment: .leading)
    }

    @ViewBuilder var timerTile: some View {
        if let end = m.timerEnd, end > m.now {
            Tile {
                Image(systemName: "timer").foregroundColor(.orange)
                Text(timeText(end.timeIntervalSince(m.now))).monospacedDigit().foregroundColor(.orange)
                IconButton(symbol: "xmark.circle.fill", size: 13) { actions.cancelTimer() }
            }
        } else {
            HStack(spacing: 4) {
                Image(systemName: "timer").foregroundColor(.orange)
                ForEach([1, 5, 15, 25], id: \.self) { mins in
                    Button { actions.startTimer(minutes: mins) } label: {
                        Text("\(mins)m").font(.system(size: 11, weight: .semibold))
                            .lineLimit(1).fixedSize()
                            .padding(.horizontal, 7).padding(.vertical, 4)
                            .background(Capsule().fill(Color.white.opacity(0.14)))
                    }
                    .buttonStyle(PressFade())
                }
            }
        }
    }
}

struct Tile<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 6) { content }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Capsule().fill(Color.white.opacity(0.10)))
    }
}

struct IconButton: View {
    let symbol: String
    let size: CGFloat
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size))
                .frame(width: size + 10, height: size + 10)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressFade())
    }
}

/// Dims while pressed (no @State needed).
struct PressFade: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.5 : 1)
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
    }
}

struct ProgressBar: View {
    let fraction: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.2))
                Capsule().fill(Color.white).frame(width: g.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: 4)
    }
}

/// Little equalizer bars while music plays.
struct MusicBars: View {
    var body: some View {
        TimelineView(.animation) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2) {
                ForEach(0..<4, id: \.self) { i in
                    Capsule().fill(Color.green)
                        .frame(width: 3, height: 5 + 9 * abs(sin(t * (3.1 + Double(i) * 0.9) + Double(i))))
                }
            }
            .frame(height: 16)
        }
    }
}

// MARK: - Actions the view can trigger

struct IslandActions {
    var playPause: () -> Void
    var next: () -> Void
    var previous: () -> Void
    var startTimer: (Int) -> Void
    var cancelTimer: () -> Void
    func startTimer(minutes: Int) { startTimer(minutes) }
}

// MARK: - Now playing (Spotify / Apple Music via AppleScript)

final class MediaWatcher {
    private let queue = DispatchQueue(label: "island.media")
    private var scripts: [String: NSAppleScript] = [:]
    private var lastArtKey = ""

    private func run(_ source: String) -> NSAppleEventDescriptor? {
        let script = scripts[source] ?? NSAppleScript(source: source)
        scripts[source] = script
        var error: NSDictionary?
        let result = script?.executeAndReturnError(&error)
        return error == nil ? result : nil
    }

    private func isRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    private func query(app: String) -> NowPlaying? {
        let src = """
        tell application "\(app)"
            set s to player state as string
            if s is "stopped" then return "stopped"
            set t to current track
            set art to ""
            \(app == "Spotify" ? "set art to artwork url of t" : "")
            set d to duration of t
            \(app == "Spotify" ? "set d to d / 1000" : "")
            return s & "\\n" & (name of t) & "\\n" & (artist of t) & "\\n" & (player position as string) & "\\n" & (d as string) & "\\n" & art
        end tell
        """
        guard let out = run(src)?.stringValue, out != "stopped" else { return nil }
        let f = out.components(separatedBy: "\n")
        guard f.count >= 6 else { return nil }
        func num(_ s: String) -> Double { Double(s.replacingOccurrences(of: ",", with: ".")) ?? 0 }
        return NowPlaying(app: app, title: f[1], artist: f[2], isPlaying: f[0] == "playing",
                          position: num(f[3]), duration: num(f[4]), fetchedAt: Date(), artworkURL: f[5])
    }

    /// Polls once; calls back on the main queue.
    func poll(_ done: @escaping (NowPlaying?, NSImage??) -> Void) {
        queue.async {
            var found: [NowPlaying] = []
            if self.isRunning("com.spotify.client"), let p = self.query(app: "Spotify") { found.append(p) }
            if self.isRunning("com.apple.Music"), let p = self.query(app: "Music") { found.append(p) }
            let current = found.first(where: { $0.isPlaying }) ?? found.first

            // Artwork only when the track changes. nil = unchanged, .some(nil) = clear.
            var art: NSImage?? = nil
            let key = current.map { "\($0.app)|\($0.title)|\($0.artist)" } ?? ""
            if key != self.lastArtKey {
                self.lastArtKey = key
                if let c = current {
                    if c.app == "Music",
                       let data = self.run("tell application \"Music\" to get raw data of artwork 1 of current track")?.data {
                        art = .some(NSImage(data: data))
                    } else if c.app == "Spotify", let url = URL(string: c.artworkURL),
                              let data = try? Data(contentsOf: url) {
                        art = .some(NSImage(data: data))
                    } else { art = .some(nil) }
                } else { art = .some(nil) }
            }
            DispatchQueue.main.async { done(current, art) }
        }
    }

    func command(_ verb: String, app: String) {
        queue.async { _ = self.run("tell application \"\(app)\" to \(verb)") }
    }
}

// MARK: - Battery (IOKit power sources)

func readBattery() -> BatteryInfo? {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
    for ps in list {
        guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
              (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
              let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0
        else { continue }
        return BatteryInfo(percent: Int((Double(cur) / Double(max) * 100).rounded()),
                           charging: d[kIOPSIsChargingKey] as? Bool ?? false,
                           onAC: (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue)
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

/// "L 84% · R 80%" style battery text for a connected Bluetooth device, or nil.
func bluetoothBattery(named name: String) -> (text: String, lowest: Int)? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
    p.arguments = ["SPBluetoothDataType", "-json"]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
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

func headphoneSymbol(_ name: String) -> String {
    let n = name.lowercased()
    if n.contains("airpods max") { return "airpodsmax" }
    if n.contains("airpods pro") { return "airpodspro" }
    if n.contains("airpods") { return "airpods" }
    if n.contains("beats") { return "beats.headphones" }
    return "headphones"
}

// MARK: - Window that accepts clicks without stealing focus

final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class IslandHostingView<V: View>: NSHostingView<V> {
    var onRightClick: ((NSEvent) -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func rightMouseDown(with event: NSEvent) { onRightClick?(event) }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = IslandModel()
    private var panel: IslandPanel!
    private var host: IslandHostingView<IslandView>!
    private let media = MediaWatcher()
    private let events = EKEventStore()
    private var calendarAllowed = false

    private var screen: NSScreen?
    private var notchCenterX: CGFloat = 0
    private let canvas = CGSize(width: 560, height: 260)   // transparent window the island draws in

    private var lastBattery: BatteryInfo?
    private var lastOutput: String?
    private var leftSince: Date?
    private var powerSource: CFRunLoopSource?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let actions = IslandActions(
            playPause: { [weak self] in self?.mediaCommand("playpause") },
            next: { [weak self] in self?.mediaCommand("next track") },
            previous: { [weak self] in self?.mediaCommand("previous track") },
            startTimer: { [weak self] mins in self?.startTimer(minutes: mins) },
            cancelTimer: { [weak self] in self?.model.timerEnd = nil })

        panel = IslandPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Above the menu bar (which otherwise tints the island) but below pop-up menus.
        // Above the menu bar: macOS draws its menu-bar tint at a high level, so lower levels look brown.
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.isMovable = false

        host = IslandHostingView(rootView: IslandView(m: model, actions: actions))
        host.onRightClick = { [weak self] e in self?.showSettings(e) }
        panel.contentView = host

        placeOnNotchScreen()
        NotificationCenter.default.addObserver(self, selector: #selector(placeOnNotchScreen),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)

        // Hover tracking (cheap polling of the pointer position; needs no permissions).
        let hover = Timer(timeInterval: 0.08, target: self, selector: #selector(trackPointer), userInfo: nil, repeats: true)
        RunLoop.main.add(hover, forMode: .common)

        // Clock + timer + music, once a second.
        let tick = Timer(timeInterval: 1, target: self, selector: #selector(everySecond), userInfo: nil, repeats: true)
        RunLoop.main.add(tick, forMode: .common)

        startBatteryWatch()
        startHeadphoneWatch()
        startCalendar()

        // Hide while the screen saver runs or the Mac is locked (the island sits above those layers).
        let dnc = DistributedNotificationCenter.default()
        for (name, visible) in [("com.apple.screensaver.didstart", false), ("com.apple.screensaver.didstop", true),
                                ("com.apple.screenIsLocked", false), ("com.apple.screenIsUnlocked", true)] {
            dnc.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                self?.panel.animator().alphaValue = visible ? 1 : 0
            }
        }

        // Test hook: `./test.sh timer|charging|unplug|low|full|headphones|done` shows that state.
        dnc.addObserver(forName: Notification.Name("local.island.test"), object: nil, queue: .main) { [weak self] n in
            self?.runTest(n.object as? String ?? "")
        }
    }

    private func runTest(_ what: String) {
        let b = model.battery ?? BatteryInfo(percent: 80, charging: true, onAC: true)
        switch what {
        case "timer": startTimer(minutes: 1)
        case "charging": show(Notice(symbol: "bolt.fill", tint: .green, title: "Charging", subtitle: "",
                                     trailing: "\(b.percent)%", trailingTint: .green), for: 3)
        case "unplug": show(Notice(symbol: "battery.75percent", tint: .white, title: "On Battery", subtitle: "",
                                   trailing: "\(b.percent)%"), for: 3)
        case "low": show(Notice(symbol: "battery.25percent", tint: .red, title: "Low Battery",
                                subtitle: "20% remaining", trailing: "20%", trailingTint: .red), for: 6)
        case "full": show(Notice(symbol: "battery.100percent.bolt", tint: .green, title: "Fully Charged",
                                 subtitle: "", trailing: "100%", trailingTint: .green), for: 3)
        case "headphones": show(Notice(symbol: "airpodspro", tint: .white, title: "Pavan's AirPods Pro",
                                       subtitle: "Connected", trailing: "L 84%  R 80%", trailingTint: .green), for: 4)
        case "done": model.timerTotal = 60; model.timerEnd = Date().addingTimeInterval(-1); everySecond()
        default: break
        }
    }

    // MARK: Placement

    @objc private func placeOnNotchScreen() {
        guard let s = NSScreen.screens.first(where: { $0.auxiliaryTopLeftArea != nil }),
              let left = s.auxiliaryTopLeftArea, let right = s.auxiliaryTopRightArea else {
            screen = nil
            panel.orderOut(nil)          // no notch on any connected screen
            return
        }
        screen = s
        model.notchWidth = right.minX - left.maxX
        model.notchHeight = s.safeAreaInsets.top
        notchCenterX = s.frame.minX + (left.maxX + right.minX) / 2
        panel.setFrame(NSRect(x: notchCenterX - canvas.width / 2, y: s.frame.maxY - canvas.height,
                              width: canvas.width, height: canvas.height), display: true)
        panel.orderFrontRegardless()
    }

    /// Screen rectangle the island occupies in a given state.
    private func islandRect(_ state: IslandState) -> NSRect {
        guard let s = screen else { return .zero }
        let size = model.size(for: state)
        return NSRect(x: notchCenterX - size.width / 2, y: s.frame.maxY - size.height,
                      width: size.width, height: size.height)
    }

    // MARK: Hover

    @objc private func trackPointer() {
        guard screen != nil else { return }
        let p = NSEvent.mouseLocation
        if model.hovering {
            let inside = islandRect(.expanded).insetBy(dx: -10, dy: -10).contains(p)
            panel.ignoresMouseEvents = !inside
            if inside { leftSince = nil }
            else if leftSince == nil { leftSince = Date() }
            else if Date().timeIntervalSince(leftSince!) > 0.3 {
                model.hovering = false
                leftSince = nil
            }
        } else {
            let state = model.state
            let hot = islandRect(state == .idle ? .idle : state).insetBy(dx: -4, dy: 0)
            let inside = hot.contains(p) && p.y >= hot.minY
            panel.ignoresMouseEvents = !inside
            if inside { model.hovering = true; refreshMusic() }
        }
    }

    // MARK: Every second

    @objc private func everySecond() {
        model.now = Date()
        if let end = model.timerEnd, end <= model.now {
            model.timerEnd = nil
            NSSound(named: "Glass")?.play()
            show(Notice(symbol: "timer", tint: .orange, title: "Timer Done",
                        subtitle: "\(Int(model.timerTotal / 60)) min", trailing: "0:00", trailingTint: .orange),
                 for: 8)
        }
        refreshMusic()
    }

    private func refreshMusic() {
        guard model.showMusic else { model.nowPlaying = nil; return }
        media.poll { [weak self] np, art in
            guard let self else { return }
            if self.model.nowPlaying != np { self.model.nowPlaying = np }
            if let art { self.model.artwork = art }
        }
    }

    private func mediaCommand(_ verb: String) {
        guard let app = model.nowPlaying?.app else { return }
        media.command(verb, app: app)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.refreshMusic() }
    }

    private func startTimer(minutes: Int) {
        model.timerTotal = Double(minutes * 60)
        model.timerEnd = Date().addingTimeInterval(model.timerTotal)
        model.now = Date()
    }

    // MARK: Notices

    private func show(_ n: Notice, for seconds: Double) {
        model.notice = n
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            if self?.model.notice?.id == n.id { self?.model.notice = nil }
        }
    }

    // MARK: Battery

    private func startBatteryWatch() {
        lastBattery = readBattery()
        model.battery = lastBattery
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        powerSource = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            Unmanaged<AppDelegate>.fromOpaque(ctx).takeUnretainedValue().batteryChanged()
        }, ctx)?.takeRetainedValue()
        if let powerSource { CFRunLoopAddSource(CFRunLoopGetMain(), powerSource, .defaultMode) }
    }

    private func batteryChanged() {
        guard let b = readBattery() else { return }
        model.battery = b
        defer { lastBattery = b }
        guard let old = lastBattery else { return }
        if b.onAC && !old.onAC {
            show(Notice(symbol: "bolt.fill", tint: .green, title: "Charging",
                        subtitle: b.charging ? "" : "Not charging (optimised)",
                        trailing: "\(b.percent)%", trailingTint: .green), for: 3)
        } else if !b.onAC && old.onAC {
            show(Notice(symbol: batterySymbol(b), tint: .white, title: "On Battery", subtitle: "",
                        trailing: "\(b.percent)%"), for: 3)
        } else if !b.onAC, [20, 10, 5].contains(b.percent), old.percent > b.percent {
            show(Notice(symbol: "battery.25percent", tint: .red, title: "Low Battery",
                        subtitle: "\(b.percent)% remaining", trailing: "\(b.percent)%", trailingTint: .red), for: 6)
        } else if b.onAC, b.percent == 100, old.percent < 100 {
            show(Notice(symbol: "battery.100percent.bolt", tint: .green, title: "Fully Charged", subtitle: "",
                        trailing: "100%", trailingTint: .green), for: 3)
        }
    }

    // MARK: Headphones

    private func startHeadphoneWatch() {
        lastOutput = defaultOutputDevice()?.name      // no notice for whatever is already connected
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { [weak self] _, _ in
            self?.outputChanged()
        }
    }

    private func outputChanged() {
        guard let dev = defaultOutputDevice(), dev.name != lastOutput else { return }
        lastOutput = dev.name
        guard dev.bluetooth else { return }
        var n = Notice(symbol: headphoneSymbol(dev.name), tint: .white, title: dev.name, subtitle: "Connected")
        show(n, for: 4)
        DispatchQueue.global(qos: .userInitiated).async {
            guard let battery = bluetoothBattery(named: dev.name) else { return }
            DispatchQueue.main.async {
                guard self.model.notice?.id == n.id else { return }
                n.trailing = battery.text
                n.trailingTint = battery.lowest <= 20 ? .red : .green
                self.model.notice = n
            }
        }
    }

    // MARK: Calendar

    private func startCalendar() {
        guard model.showCalendar else { return }
        events.requestFullAccessToEvents { [weak self] granted, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.calendarAllowed = granted
                self.refreshEvents()
                NotificationCenter.default.addObserver(self, selector: #selector(self.refreshEvents),
                                                       name: .EKEventStoreChanged, object: self.events)
                let t = Timer(timeInterval: 60, target: self, selector: #selector(self.refreshEvents),
                              userInfo: nil, repeats: true)
                RunLoop.main.add(t, forMode: .common)
            }
        }
    }

    @objc private func refreshEvents() {
        guard calendarAllowed, model.showCalendar else { model.nextEvent = nil; return }
        let now = Date()
        let endOfDay = Calendar.current.startOfDay(for: now).addingTimeInterval(86_400)
        let pred = events.predicateForEvents(withStart: now.addingTimeInterval(-5 * 60), end: endOfDay, calendars: nil)
        let next = events.events(matching: pred)
            .filter { !$0.isAllDay && $0.start.map { $0 > now.addingTimeInterval(-5 * 60) } == true }
            .sorted { $0.startDate < $1.startDate }
            .first
        model.nextEvent = next.map { EventInfo(title: $0.title ?? "Event", start: $0.startDate, end: $0.endDate) }
    }

    // MARK: Settings (right-click)

    private func showSettings(_ event: NSEvent) {
        let menu = NSMenu()
        let music = NSMenuItem(title: "Show Music", action: #selector(toggleMusic), keyEquivalent: "")
        music.state = model.showMusic ? .on : .off
        let cal = NSMenuItem(title: "Show Calendar", action: #selector(toggleCalendar), keyEquivalent: "")
        cal.state = model.showCalendar ? .on : .off
        let off = NSMenuItem(title: "Turn Off Island", action: #selector(turnOff), keyEquivalent: "")
        for item in [music, cal, off] { item.target = self }
        menu.addItem(music)
        menu.addItem(cal)
        menu.addItem(.separator())
        menu.addItem(off)
        NSMenu.popUpContextMenu(menu, with: event, for: host)
    }

    @objc private func toggleMusic() {
        model.showMusic.toggle()
        UserDefaults.standard.set(model.showMusic, forKey: "showMusic")
        refreshMusic()
    }

    @objc private func toggleCalendar() {
        model.showCalendar.toggle()
        UserDefaults.standard.set(model.showCalendar, forKey: "showCalendar")
        if model.showCalendar && !calendarAllowed { startCalendar() } else { refreshEvents() }
    }

    /// Off now and at future logins; ./enable.sh turns it back on.
    @objc private func turnOff() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = ["disable", "gui/\(getuid())/local.island.notch"]
        try? p.run()
        p.waitUntilExit()
        exit(0)
    }
}

private extension EKEvent {
    var start: Date? { startDate }
}

signal(SIGTERM, SIG_IGN)
let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
termSource.setEventHandler { exit(0) }
termSource.resume()

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
