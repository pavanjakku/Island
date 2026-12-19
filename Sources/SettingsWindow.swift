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

// MARK: - Settings window

/// Island's own settings window (the ⚙︎ button beside Siri in the open island) — the one
/// place these options are changed. Every change is used at once. Its close button closes it;
/// Island keeps running. (No Esc/⌘W: Island never becomes the front app, so keys go to the app
/// you're in.)
/// The on/off switch in Settings, drawn by Island with two layers. macOS 26's own switch has SwiftUI
/// inside (Liquid Glass): each one ran its effects every frame when its page first showed and as the
/// pointer passed, about 0.3–0.6 s of CPU per page. This one's slide is a Core Animation move, done by
/// the window server; Island draws nothing per frame. Looks like the system switch: accent when on.
final class LightSwitch: NSControl {
    private static let size: NSSize = {
        let s = NSSwitch().intrinsicContentSize              // the system switch's size, measured once, never shown
        return NSSize(width: max(s.width, 40), height: max(s.height, 22))
    }()
    private let track = CALayer(), knob = CALayer()
    var state: NSControl.StateValue = .off { didSet { if state != oldValue { update(animated: window != nil) } } }

    override init(frame: NSRect) {
        super.init(frame: NSRect(origin: frame.origin, size: Self.size))
        wantsLayer = true
        layer?.addSublayer(track); layer?.addSublayer(knob)
        knob.backgroundColor = NSColor.white.cgColor
        knob.shadowColor = NSColor.black.cgColor
        knob.shadowOpacity = 0.25; knob.shadowRadius = 1.5; knob.shadowOffset = CGSize(width: 0, height: -0.5)
        setAccessibilityElement(true)
        setAccessibilityRole(.checkBox)
        setAccessibilitySubrole(.switch)
        // The accent colour changed in System Settings: the "on" colour follows.
        NotificationCenter.default.addObserver(self, selector: #selector(colorsChanged),
                                               name: NSColor.systemColorsDidChangeNotification, object: nil)
    }
    convenience init() { self.init(frame: .zero) }
    @objc private func colorsChanged() { update(animated: false) }
    /// Works on the first click, also while the window isn't the active one (as macOS's switch did).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// Full Keyboard Access: Tab reaches it, Space flips it, with the focus ring round it.
    override var acceptsFirstResponder: Bool { isEnabled && NSApp.isFullKeyboardAccessEnabled }
    override var canBecomeKeyView: Bool { acceptsFirstResponder && !isHiddenOrHasHiddenAncestor }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill() }
    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " { _ = accessibilityPerformPress() } else { super.keyDown(with: event) }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { Self.size }
    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override var isEnabled: Bool { didSet { alphaValue = isEnabled ? 1 : 0.5 } }
    override func updateLayer() { update(animated: false) }
    override func layout() { super.layout(); update(animated: false) }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }

    private func update(animated: Bool) {
        let b = bounds, h = b.height, inset: CGFloat = 2
        let on = state == .on
        var tint = NSColor.controlAccentColor.cgColor, offTint = NSColor.quaternaryLabelColor.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            tint = NSColor.controlAccentColor.cgColor
            offTint = NSColor.tertiaryLabelColor.withAlphaComponent(0.35).cgColor
        }
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.18)
        track.frame = b
        track.cornerRadius = h / 2
        track.backgroundColor = on ? tint : offTint
        let k = h - inset * 2
        let kw = k * 1.55                                   // the system's knob is a short capsule
        knob.frame = CGRect(x: on ? b.width - inset - kw : inset, y: inset, width: kw, height: k)
        knob.cornerRadius = k / 2
        CATransaction.commit()
        setAccessibilityValue(on ? 1 : 0)
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        state = state == .on ? .off : .on
        sendAction(action, to: target)
    }
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        state = state == .on ? .off : .on
        sendAction(action, to: target)
        return true
    }
}

/// Settings' page buttons, drawn by Island with layers (icon, name, a rounded highlight on the page
/// showing). macOS's toolbar laid out and redrew all its buttons on every click; here a click only
/// recolours a few layers, which the window server draws.
final class PageBar: NSView {
    static let height: CGFloat = 60
    var onPick: ((Int) -> Void)?
    var selected = 0 { didSet { if selected != oldValue { recolor() } } }
    private final class Item: NSView {
        let highlight = CALayer(), icon = CALayer(), mask = CALayer(), label = CATextLayer()
        let index: Int; weak var bar: PageBar?
        init(index: Int, title: String, symbol: String, bar: PageBar) {
            self.index = index; self.bar = bar
            super.init(frame: .zero)
            wantsLayer = true
            layer?.addSublayer(highlight); layer?.addSublayer(icon); layer?.addSublayer(label)
            highlight.cornerRadius = 9
            let cfg = NSImage.SymbolConfiguration(pointSize: 19, weight: .regular)
            if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?.withSymbolConfiguration(cfg) {
                var r = NSRect(origin: .zero, size: img.size)
                mask.contents = img.cgImage(forProposedRect: &r, context: nil, hints: nil)
                mask.contentsGravity = .resizeAspect
                icon.frame = CGRect(origin: .zero, size: img.size)
            }
            icon.mask = mask
            label.string = title
            label.font = NSFont.systemFont(ofSize: 11) as CTFont
            label.fontSize = 11
            label.alignmentMode = .center
            setAccessibilityElement(true)
            setAccessibilityRole(.radioButton)
            setAccessibilityLabel(title)
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        var labelWidth: CGFloat { ceil((label.string as? String ?? "").size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width) }
        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            let b = bounds
            highlight.frame = b.insetBy(dx: 0, dy: 4)
            let iw = icon.bounds.width, ih = icon.bounds.height
            icon.frame = CGRect(x: (b.width - iw) / 2, y: 10 + (22 - ih) / 2, width: iw, height: ih)
            mask.frame = icon.bounds
            label.frame = CGRect(x: 0, y: 36, width: b.width, height: 15)
            let scale = window?.backingScaleFactor ?? 2
            label.contentsScale = scale; mask.contentsScale = scale
            CATransaction.commit()
        }
        override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); needsLayout = true }
        /// Full Keyboard Access: Tab reaches it, Space picks it, with a focus ring.
        override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }
        override var canBecomeKeyView: Bool { acceptsFirstResponder && !isHiddenOrHasHiddenAncestor }
        override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 2, dy: 2) }
        override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 9, yRadius: 9).fill() }
        override func keyDown(with event: NSEvent) {
            if event.charactersIgnoringModifiers == " " { bar?.pick(index) } else { super.keyDown(with: event) }
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { bar?.pick(index) }
        override func accessibilityPerformPress() -> Bool { bar?.pick(index); return true }
    }
    private var items: [Item] = []

    init(pages: [(title: String, symbol: String)]) {
        super.init(frame: NSRect(x: 0, y: 0, width: 100, height: Self.height))
        wantsLayer = true
        for (i, p) in pages.enumerated() {
            let it = Item(index: i, title: p.title, symbol: p.symbol, bar: self)
            items.append(it); addSubview(it)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        recolor()
        NotificationCenter.default.addObserver(self, selector: #selector(colorsChanged),
                                               name: NSColor.systemColorsDidChangeNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        let widths = items.map { max(54, $0.labelWidth + 18) }
        let gap: CGFloat = 4
        var x = (bounds.width - widths.reduce(0, +) - gap * CGFloat(items.count - 1)) / 2
        for (it, w) in zip(items, widths) {
            it.frame = NSRect(x: x.rounded(), y: 0, width: w, height: Self.height)
            x += w + gap
        }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); recolor() }
    @objc private func colorsChanged() { recolor() }
    fileprivate func pick(_ i: Int) {
        guard i != selected else { return }
        selected = i
        onPick?(i)
    }
    private func recolor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let accent = NSColor.controlAccentColor.cgColor, plain = NSColor.secondaryLabelColor.cgColor
            let fill = NSColor.labelColor.withAlphaComponent(0.08).cgColor
            CATransaction.begin(); CATransaction.setDisableActions(true)
            for it in items {
                let on = it.index == selected
                it.highlight.backgroundColor = on ? fill : NSColor.clear.cgColor
                it.icon.backgroundColor = on ? accent : plain
                it.label.foregroundColor = on ? accent : plain
                it.setAccessibilityValue(on ? 1 : 0)
            }
            CATransaction.commit()
        }
    }
}

/// The category tabs inside the Alerts page (Power, Connections, System, Apps), drawn with layers like
/// the page bar: a click only moves the highlight and recolours two names.
final class SegmentBar: NSView {
    static let height: CGFloat = 28
    var onPick: ((Int) -> Void)?
    var selected = 0 { didSet { if selected != oldValue { recolor() } } }
    private let track = CALayer()
    private final class Item: NSView {
        let highlight = CALayer(), label = CATextLayer()
        let index: Int; weak var bar: SegmentBar?
        init(index: Int, title: String, bar: SegmentBar) {
            self.index = index; self.bar = bar
            super.init(frame: .zero)
            wantsLayer = true
            layer?.addSublayer(highlight); layer?.addSublayer(label)
            highlight.cornerRadius = 6
            label.string = title
            label.font = NSFont.systemFont(ofSize: 12, weight: .medium) as CTFont
            label.fontSize = 12
            label.alignmentMode = .center
            setAccessibilityElement(true)
            setAccessibilityRole(.radioButton)
            setAccessibilityLabel(title)
        }
        required init?(coder: NSCoder) { fatalError() }
        override var isFlipped: Bool { true }
        var labelWidth: CGFloat { ceil((label.string as? String ?? "").size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium)]).width) }
        override func layout() {
            super.layout()
            CATransaction.begin(); CATransaction.setDisableActions(true)
            highlight.frame = bounds.insetBy(dx: 2, dy: 2)
            label.frame = CGRect(x: 0, y: (bounds.height - 15) / 2, width: bounds.width, height: 15)
            label.contentsScale = window?.backingScaleFactor ?? 2
            CATransaction.commit()
        }
        override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); needsLayout = true }
        /// Full Keyboard Access: Tab reaches it, Space picks it, with a focus ring.
        override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }
        override var canBecomeKeyView: Bool { acceptsFirstResponder && !isHiddenOrHasHiddenAncestor }
        override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 2, dy: 2) }
        override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 6, yRadius: 6).fill() }
        override func keyDown(with event: NSEvent) {
            if event.charactersIgnoringModifiers == " " { bar?.pick(index) } else { super.keyDown(with: event) }
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { bar?.pick(index) }
        override func accessibilityPerformPress() -> Bool { bar?.pick(index); return true }
    }
    private var items: [Item] = []
    init(titles: [String]) {
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: Self.height))
        wantsLayer = true
        layer?.addSublayer(track)
        track.cornerRadius = 8
        for (i, t) in titles.enumerated() { let it = Item(index: i, title: t, bar: self); items.append(it); addSubview(it) }
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        recolor()
        NotificationCenter.default.addObserver(self, selector: #selector(colorsChanged),
                                               name: NSColor.systemColorsDidChangeNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        let widths = items.map { $0.labelWidth + 28 }
        let total = widths.reduce(0, +)
        var x = ((bounds.width - total) / 2).rounded()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        track.frame = CGRect(x: x, y: 0, width: total, height: bounds.height)
        CATransaction.commit()
        for (it, w) in zip(items, widths) { it.frame = NSRect(x: x, y: 0, width: w, height: bounds.height); x += w }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); recolor() }
    @objc private func colorsChanged() { recolor() }
    fileprivate func pick(_ i: Int) {
        guard i != selected else { return }
        selected = i
        onPick?(i)
    }
    private func recolor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let on = NSColor.labelColor.cgColor, off = NSColor.secondaryLabelColor.cgColor
            let fill = NSColor.labelColor.withAlphaComponent(0.14).cgColor
            CATransaction.begin(); CATransaction.setDisableActions(true)
            track.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05).cgColor
            for it in items {
                let sel = it.index == selected
                it.highlight.backgroundColor = sel ? fill : NSColor.clear.cgColor
                it.label.foregroundColor = sel ? on : off
                it.setAccessibilityValue(sel ? 1 : 0)
            }
            CATransaction.commit()
        }
    }
}

final class SettingsWindow: NSObject, NSWindowDelegate {
    private let apply: (String) -> Void          // "key=value", see AppDelegate.applySetting
    private let turnOff: () -> Void
    private let clipCount: () -> Int
    private let homeScreen: () -> NSScreen?
    private let usage: (String) -> String?
    private let measuring: (Bool) -> Void
    /// Each cost line's "no height" constraint, on while nothing is measured (the row closes up).
    private var usageCollapse: [String: NSLayoutConstraint] = [:]
    var isOpen: Bool { window?.isVisible == true }
    /// The cost line under each measured switch (key → label), refreshed every 2 s while the window shows.
    private var usageLabels: [String: NSTextField] = [:]
    private var usageTimer: Timer?
    /// Rows that only do something while Show music is on: they fade when it's off.
    private var musicRows: [(view: NSView, control: NSControl)] = []
    private var window: NSWindow?
    /// All five pages stay in the window; a page button only shows one and hides the others. macOS's tab
    /// view took the old page out and put the new one in on every click (every view detached and attached,
    /// its layout rebuilt, the Tab-key order worked out again): 100–150 ms of CPU a click.
    private var pages: [Page] = []
    private var current = 0
    private var pageBar: PageBar?
    /// The Alerts page's kinds: a tab each, one group of switches showing at a time.
    static let alertCategories: [(title: String, keys: [String])] = [
        ("Power", ["alertPower", "chargerWatts", "alertLowBattery"]),
        ("Connections", ["alertHeadphones", "alertScreens", "alertDrives", "alertNetwork"]),
        ("System", ["alertStorage", "alertHot", "alertAccessibility"]),
        ("Apps", ["alertApps", "alertClaude", "alertUpdate"]),
    ]
    private var alertGroups: [NSView] = []
    private var alertTabs: SegmentBar?
    private var generalGroups: [NSView] = []
    private var generalTabs: SegmentBar?
    func showGeneral(_ i: Int) {
        guard i >= 0, i < generalGroups.count else { return }
        generalTabs?.selected = i
        for (j, g) in generalGroups.enumerated() where (j == i) == g.isHidden { g.isHidden = j != i }
        refreshUsage()
    }
    /// Shows the Alerts page's tab i (test hook "settings:alerts:<0-3>").
    func showAlerts(_ i: Int) {
        guard i >= 0, i < alertGroups.count else { return }
        alertTabs?.selected = i
        for (j, g) in alertGroups.enumerated() where (j == i) == g.isHidden { g.isHidden = j != i }
        refreshUsage()
    }

    private let showMusic = LightSwitch()
    private let liveBars = LightSwitch()
    private let songRing = LightSwitch()
    private let clear = NSButton(title: "Clear History", target: nil, action: nil)
    private let keyboardKeys = LightSwitch()
    private let hideSharing = LightSwitch()
    private let hideMirrored = LightSwitch()
    private let lockAlerts = LightSwitch()
    private let reset = NSButton(title: "Reset…", target: nil, action: nil)
    private let report = NSButton(title: "Report…", target: nil, action: nil)
    private let runTests = NSButton(title: "Run…", target: nil, action: nil)
    private let checkUpdate = NSButton(title: "Check Now", target: nil, action: nil)
    private let quickTests = LightSwitch()      // Run tests: the quick run (no screen recording check)
    private let off = NSButton(title: "Turn Off…", target: nil, action: nil)

    /// On/off switches that are simply saved under their key (on unless turned off), read where each
    /// feature runs. AppDelegate.applySetting takes exactly these keys.
    static let flagRows: [(key: String, title: String, detail: String)] = [
        ("findMusicApps", "Other music apps", "Finds any app playing music (never video) through Now Playing, with Apple's perl. Off: Spotify, Music, Tunes and YouTube Music only."),
        ("pauseOnDisconnect", "Pause when headphones go", "When Bluetooth headphones disconnect, e.g. AirPods moving to your iPhone."),
        ("pauseForOtherAudio", "Pause for other sound", "When a video or call starts playing sound; Resume is offered after."),
        ("showDevices", "Device batteries", "The battery ring beside Siri: AirPods, their case, mouse, keyboard."),
        ("showDownloads", "Downloads", "Browser downloads as a ring beside the notch, then Saved."),
        ("showCopies", "Copies and backups", "Finder copies and Time Machine backups as a ring, then Done."),
        ("alertsAll", "All alerts", "Off: no alert shows, in any of the tabs below. Each keeps its own switch."),
        ("lighterBars", "Lighter bars on battery", "In Low Power Mode or under 20% on battery, the bars use half the readings. They still follow the music."),
        ("chargerWatts", "Charger power", "Charging also says how strong the charger is: 62% · 96 W."),
        ("alertAccessibility", "Accessibility off", "When Island loses its Accessibility permission (⌥V typing, paste, keyboard light stop). Click to fix it."),
        ("alertUpdate", "Island updates", "Once a day, asks GitHub whether a newer Island is out. Click to open its page."),
        ("autoUpdate", "Auto update", "When a newer Island is out, gets it from GitHub (git or ZIP) and builds it in the background, then restarts. Only if the Island folder has no changes of your own."),
        ("clipCopyText", "Copy text from pictures", "Pictures in the list get a Copy Text button. macOS reads the text on your Mac."),
        ("selfCheck", "Self-check", "Every 6 hours and after waking, Island restarts its shortcut, key watchers and background work if any stopped."),
        ("alertPower", "Charging", "Charger in or out, Charged, Full In, Paused, Low Power Mode."),
        ("alertLowBattery", "Low battery", "A red warning at these levels."),
        ("alertHeadphones", "Headphones", "Other headphones connecting (AirPods use macOS's own popup)."),
        ("alertScreens", "Screens", "Another screen or iPad connected, switched or gone."),
        ("alertDrives", "Drives", "Plugged in with its free space, Ejected, Not Ejected."),
        ("alertStorage", "Storage", "Your Mac or a drive filling up."),
        ("alertNetwork", "Network", "Offline, Online, a different Wi-Fi, your iPhone's hotspot (Wi-Fi or cable)."),
        ("alertHot", "Mac running hot", "Throttling or Hot, with the app working it hardest."),
        ("alertApps", "New apps", "Installed, when an app arrives in Applications."),
        ("alertClaude", "Claude Code", "Done or Waiting, and alerts from the island command."),
        ("clipTypeToFilter", "Type to filter", "In the list the shortcut opens, typing finds copies; Return pastes."),
        ("clipScreenshots", "Screenshots", "Saved screenshots join the list and go on the clipboard."),
        ("clipCleanLinks", "Clean links", "Trackers (utm_…, fbclid, si…) come off links as you copy them."),
        ("clipPastedAlert", "Pasted alert", "⌘V in any app shows Pasted and where it went."),
        ("measureCosts", "Measure costs", "While this window is open: Island's CPU and memory in its title, and what each feature costs on this Mac. Off: nothing is measured.\nCPU is a share of one core, as in Activity Monitor (this Mac has \(ProcessInfo.processInfo.activeProcessorCount) cores)."),
    ]
    static var flagKeys: Set<String> { Set(flagRows.map(\.key)) }
    /// Switches whose cost is measured (see Usage): each gets a line with what it uses on this Mac.
    static let measured: Set<String> = ["showMusic", "findMusicApps", "liveBars", "songRing", "pauseOnDisconnect",
                                        "pauseForOtherAudio", "showDevices", "showDownloads", "showCopies", "alertsAll",
                                        "clipboard", "clipTypeToFilter", "clipScreenshots", "clipCleanLinks",
                                        "clipPastedAlert", "keyboardLightKeys", "measureCosts"]
    private var flagSwitches: [String: LightSwitch] = [:]
    private var flagRowViews: [String: NSView] = [:]

    /// Pop-up choices: key → (title, saved value), in the order shown. `defaultChoice` is what Island
    /// uses when nothing is saved (else the first).
    /// AppDelegate.applySetting takes exactly these values.
    static let choices: [String: [(String, String)]] = [
        "hoverDelay": [("0.5 seconds", "0.5"), ("1 second", "1"), ("1.5 seconds", "1.5"), ("2 seconds", "2")],
        // -1: never by itself, only a click outside it. "Custom…" (a typed time) is added after these.
        "closeDelay": [("0.5 seconds", "0.5"), ("1 second", "1"), ("2 seconds", "2"), ("3 seconds", "3"),
                       ("Only on a click outside", "-1")],
        "clipForget": [("15 minutes", "900"), ("1 hour", "3600"), ("8 hours", "28800")],
        "clipLimit": [("4 copies", "4"), ("6 copies", "6"), ("8 copies", "8"), ("10 copies", "10")],
        "clipShortcut": [("⌥V", "optV"), ("⌃⌥V", "ctrlOptV"), ("⌥⇧V", "optShiftV"), ("⌃⌘V", "ctrlCmdV"), ("Off", "off")],
        "alertExtra": [("Normal", "0"), ("2 s longer", "2"), ("4 s longer", "4")],
        "lowBatteryLevels": [("20, 10, 5%", "20,10,5"), ("30, 15, 5%", "30,15,5"), ("15, 5%", "15,5"), ("10, 5%", "10,5")],
        "storageLimit": [("Under 10 GB", "10"), ("Under 20 GB", "20"), ("Under 50 GB", "50"), ("Under 5 GB", "5")],
    ]
    static let defaultChoice: [String: String] = ["hoverDelay": "1", "clipForget": "28800", "clipLimit": "8", "closeDelay": "0.5"]
    /// Pop-ups that also offer "Custom…" (a time you type), with the range it takes, in seconds.
    static let customRange: [String: ClosedRange<Double>] = ["closeDelay": 0.2...3]
    /// Saved as numbers (Island reads them as Double); the rest are saved as text.
    static let numberChoices: Set<String> = ["hoverDelay", "clipForget", "clipLimit", "alertExtra", "storageLimit", "closeDelay"]
    private var popups: [String: NSPopUpButton] = [:]

    init(apply: @escaping (String) -> Void, turnOff: @escaping () -> Void, clipCount: @escaping () -> Int,
         homeScreen: @escaping () -> NSScreen?, usage: @escaping (String) -> String?, measuring: @escaping (Bool) -> Void) {
        self.apply = apply; self.turnOff = turnOff; self.clipCount = clipCount; self.homeScreen = homeScreen
        self.usage = usage; self.measuring = measuring
        super.init()
        // Changed some other way (Terminal, a test hook, Reset): the open window follows.
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.window?.isVisible == true, !self.refreshQueued else { return }
            self.refreshQueued = true
            DispatchQueue.main.async { self.refreshQueued = false; self.refresh() }
        }
    }
    private var refreshQueued = false

    /// Test hook "settings:close": closes the window, as its close button does.
    func close() { window?.performClose(nil) }
    /// Test hook "settings:tab:<n>": picks a page as its page button does (nothing else), and says how
    /// much CPU that took, including the window's layout and drawing that follow at once.
    func pickTab(_ i: Int) -> String {
        guard i < pages.count else { return "no window" }
        let t0 = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        select(i)
        window?.layoutIfNeeded(); window?.displayIfNeeded()
        let ms = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - t0) / 1e6
        return String(format: "page %d: %.1f ms CPU, window %.0f×%.0f", i, ms, window?.frame.width ?? 0, window?.frame.height ?? 0)
    }
    func scrollTest(_ done: @escaping (String) -> Void) {
        guard current >= 0, current < pages.count else { done("no window"); return }
        pages[current].scrollTest(done: done)
    }
    /// Test hook "settings:press:<key>": presses a switch as a click (or VoiceOver) does.
    func press(_ key: String) -> Bool {
        if key == "runTests" { return runTests.accessibilityPerformPress() }    // the Run tests button
        return flagSwitches[key]?.accessibilityPerformPress() ?? false
    }
    /// Whether the window still exists (test hook "settings:alive").
    var exists: Bool { window != nil }

    func show(page: Int? = nil) {
        let w = window ?? makeWindow()
        window = w
        if let page { select(page) }
        refresh()
        // Opens in the middle of the island's own screen. center() would use the screen you last
        // typed on, which can be an extended display or an iPad.
        if !w.isVisible, let s = homeScreen() ?? NSScreen.screens.first {
            let v = s.visibleFrame, f = w.frame
            // A little above the middle, like center(), and never past the screen's top or bottom.
            let y = min(v.maxY - f.height, max(v.minY, v.midY - f.height / 2 + (v.height - f.height) / 6))
            w.setFrameOrigin(NSPoint(x: (v.midX - f.width / 2).rounded(), y: y.rounded()))
        }
        // Island has no Dock icon and never becomes the front app, so this is a panel that shows as
        // the active window without taking the front from the app you're in (like the island itself).
        w.orderFrontRegardless()
        w.makeKey()
        w.disableCursorRects()
        measuring(true)                  // counting starts now (if Measure costs is on), and stops on close
        refreshUsage()
        if usageTimer == nil {
            let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.refreshUsage(); self?.refreshPermissions() }
            RunLoop.main.add(t, forMode: .common)
            usageTimer = t
        }
    }

    /// Closed: the cost lines stop updating (nothing runs for a window nobody sees).
    func windowWillClose(_ notification: Notification) {
        usageTimer?.invalidate(); usageTimer = nil
        measuring(false)
        window?.title = "Island Settings"
    }

    private func refreshUsage() {
        let own = Usage.begin("measureCosts"); defer { Usage.end(own) }     // part of measuring's own cost
        for (k, l) in usageLabels {
            guard l.superview?.isHiddenOrHasHiddenAncestor != true else { continue }   // a page not showing
            let text = usage(k)
            if l.stringValue != (text ?? "") { l.stringValue = text ?? "" }
            usageCollapse[k]?.isActive = text == nil          // not measuring: the line takes no room
            l.isHidden = text == nil
        }
        // Island overall, in the title on every page.
        let title = usage("island").map { "Island Settings — \($0)" } ?? "Island Settings"
        if window?.title != title { window?.title = title }
        // Redrawn and sent to the screen now rather than at the end of the run loop, so the new text's
        // layout, drawing and commit are counted in measuring's own cost (the same work, done a moment sooner).
        if Usage.on { window?.displayIfNeeded(); CATransaction.flush() }
    }

    private final class Window: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    // MARK: Pages

    private static let width: CGFloat = 560

    /// One page: sections of grouped rows, sized to fit (scrolls only if taller than the screen).
    private final class Page: NSViewController {
        let stack = NSStackView()

        init(title: String, symbol: String) {
            super.init(nibName: nil, bundle: nil)
            self.title = title
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 6
            stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 20, right: 20)
            stack.translatesAutoresizingMaskIntoConstraints = false
            symbolName = symbol
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        }
        var image: NSImage?
        var symbolName = ""
        /// The page's own height, all rows showing.
        private(set) var natural: CGFloat = 0
        required init?(coder: NSCoder) { fatalError() }
        /// Every page gets the same height (the Music page's, fitting the screen): the window stays one size, so
        /// changing page doesn't resize and re-lay-out the window too.
        func fix(height: CGFloat) {
            // Always there (hidden until you scroll): a page can grow later, e.g. Measure costs turned on.
            (view.subviews.first as? NSScrollView)?.hasVerticalScroller = true
            preferredContentSize = NSSize(width: SettingsWindow.width, height: height)
        }
        override func loadView() {
            let doc = Flipped()
            doc.translatesAutoresizingMaskIntoConstraints = false
            doc.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
                stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
                stack.topAnchor.constraint(equalTo: doc.topAnchor),
                stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
                stack.widthAnchor.constraint(equalToConstant: SettingsWindow.width),
            ])
            for v in stack.arrangedSubviews where v is NSBox {
                v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
            }
            doc.layoutSubtreeIfNeeded(); doc.layoutSubtreeIfNeeded()   // wrapped text knows its height after a pass
            let h = ceil(stack.fittingSize.height)
            natural = h
            let room = (NSScreen.main?.visibleFrame.height ?? 800) - 140   // title bar and page buttons
            let scroll = NSScrollView()
            scroll.hasVerticalScroller = h > room
            scroll.autohidesScrollers = true
            scroll.drawsBackground = false
            scroll.automaticallyAdjustsContentInsets = false        // stays below the title bar
            scroll.documentView = doc
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
            let holder = NSView()                                   // a plain view first: nothing slides under the title bar
            scroll.translatesAutoresizingMaskIntoConstraints = false
            holder.addSubview(scroll)
            NSLayoutConstraint.activate([
                scroll.leadingAnchor.constraint(equalTo: holder.leadingAnchor),
                scroll.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
                scroll.topAnchor.constraint(equalTo: holder.topAnchor),
                scroll.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
            ])
            view = holder
            preferredContentSize = NSSize(width: SettingsWindow.width, height: min(h, room))
        }
        /// Test hook "settings:scrolltest": scrolls down and up smoothly for 4 s, one step a frame, as a
        /// trackpad does, and says how much CPU that took.
        func scrollTest(done: @escaping (String) -> Void) {
            guard let scroll = view.subviews.first as? NSScrollView, let doc = scroll.documentView else { done("no scroll"); return }
            let maxY = max(0, doc.bounds.height - scroll.contentView.bounds.height)
            guard maxY > 0 else { done("page doesn't scroll"); return }
            let t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            var cpu0 = rusage(); getrusage(RUSAGE_SELF, &cpu0)
            var frames = 0
            let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { t in
                frames += 1
                let el = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - t0) / 1e9
                let phase = el.truncatingRemainder(dividingBy: 2) / 2          // down 1 s, up 1 s
                let y = maxY * (phase < 0.5 ? phase * 2 : (1 - phase) * 2)
                scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
                scroll.reflectScrolledClipView(scroll.contentView)
                if el >= 4 {
                    t.invalidate()
                    var cpu1 = rusage(); getrusage(RUSAGE_SELF, &cpu1)
                    func ms(_ r: rusage) -> Double { Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec) * 1000 + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1000 }
                    done(String(format: "scrolled %.0f pt, %d frames, %.0f ms CPU in 4 s (%.1f%%)", maxY, frames, ms(cpu1) - ms(cpu0), (ms(cpu1) - ms(cpu0)) / 40))
                }
            }
            RunLoop.main.add(timer, forMode: .common)
        }
        func scrollTo(_ part: CGFloat) {
            guard let scroll = view.subviews.first as? NSScrollView, let doc = scroll.documentView else { return }
            doc.scroll(NSPoint(x: 0, y: max(0, doc.bounds.height - scroll.contentView.bounds.height) * part))
        }
    }
    private final class Flipped: NSView { override var isFlipped: Bool { true } }

    private func section(_ page: Page, _ title: String?, _ rows: [NSView]) {
        if let last = page.stack.arrangedSubviews.last { page.stack.setCustomSpacing(18, after: last) }
        if let title {
            let t = NSTextField(labelWithString: title)
            t.font = .systemFont(ofSize: 13, weight: .semibold)
            page.stack.addArrangedSubview(indent(t, by: 2))
        }
        page.stack.addArrangedSubview(group(rows))
    }

    private func makeWindow() -> NSWindow {
        let music = Page(title: "Music", symbol: "music.note")
        section(music, nil, [
            row("Show music", "Your music in the island: artwork, bars and the player.", [showMusic], usageKey: "showMusic"),
            musicRow(flagRow("findMusicApps"), flagSwitches["findMusicApps"]!),
            musicRow(row("Live music bars", "The bars follow the song. Off: they bounce on their own.", [liveBars], usageKey: "liveBars"), liveBars),
            musicRow(row("Song ring", "The song's progress round the artwork, glowing with the bass.", [songRing], usageKey: "songRing"), songRing),
            choiceRow("hoverDelay", "Peek after", "How long the pointer rests before the song's name shows."),
            musicRow(flagRow("lighterBars"), flagSwitches["lighterBars"]!),
        ])
        section(music, "Pause the music", [flagRow("pauseOnDisconnect"), flagRow("pauseForOtherAudio")])

        let activities = Page(title: "Activities", symbol: "circle.dashed")
        section(activities, nil, ["showDownloads", "showCopies", "showDevices"].map { flagRow($0) })

        let alerts = Page(title: "Alerts", symbol: "bell.badge")
        section(alerts, nil, [
            flagRow("alertsAll"),
            choiceRow("alertExtra", "Alert time", "How long alerts stay; warnings stay longer anyway."),
        ])
        func alertRow(_ k: String) -> NSView {
            let extra: NSControl? = k == "alertLowBattery" ? choicePopup("lowBatteryLevels")
                : k == "alertStorage" ? choicePopup("storageLimit") : nil
            return flagRow(k, preview: true, extra: extra)
        }
        // The alerts by kind, one tab showing at a time (so the page never needs to scroll).
        let tabs = SegmentBar(titles: Self.alertCategories.map(\.title))
        if let last = alerts.stack.arrangedSubviews.last { alerts.stack.setCustomSpacing(18, after: last) }
        alerts.stack.addArrangedSubview(tabs)
        tabs.widthAnchor.constraint(equalToConstant: Self.width - 40).isActive = true
        alertGroups = Self.alertCategories.map { cat in
            section(alerts, nil, cat.keys.map(alertRow))
            if let last = alerts.stack.arrangedSubviews.dropLast().last { alerts.stack.setCustomSpacing(12, after: last) }
            return alerts.stack.arrangedSubviews.last!
        }
        for (j, g) in alertGroups.enumerated() { g.isHidden = j != 0 }
        tabs.onPick = { [weak self] i in self?.showAlerts(i) }
        alertTabs = tabs

        let clipboard = Page(title: "Clipboard", symbol: "doc.on.clipboard")
        section(clipboard, nil, [
            choiceRow("clipLimit", "Keep", "How many copies the list holds. Pinned ones are extra."),
            choiceRow("clipShortcut", "Shortcut", "Opens the list from any app."),
            choiceRow("clipForget", "Forget copies after", "Pinned copies are always kept. Never saved to disk."),
            row("Clipboard history", "Removes every copy from the list, pinned ones too.", [clear], usageKey: "clipboard"),
        ])
        section(clipboard, nil, ["clipTypeToFilter", "clipScreenshots", "clipCleanLinks", "clipPastedAlert", "clipCopyText"].map { flagRow($0) })

        let general = Page(title: "General", symbol: "gearshape")
        // Like Alerts: one tab showing at a time.
        let generalSets: [(String, [NSView])] = [
            ("Behaviour", [
                choiceRow("closeDelay", "Close the open island", "After the pointer leaves. A click outside always closes it."),
                row("Keyboard light keys", "⌥ + ☀ keys set the keyboard backlight. Off: they open Displays settings.", [keyboardKeys], usageKey: "keyboardLightKeys"),
            ]),
            ("Upkeep", [flagRow("measureCosts"), flagRow("selfCheck")]),
            ("Testing", [
                row("Run tests", "Checks Island in Terminal, about 2 minutes. Your settings are put back.", [runTests]),
                row("Quick tests", "Run tests skips the screen recording check: about 1 minute.", [quickTests]),
            ]),
            ("Updates", [
                row("Check for update", "Asks GitHub now whether a newer Island is out. The island shows the answer.", [checkUpdate]),
                flagRow("autoUpdate"),
            ]),
            ("Help", [
                row("Report a problem", "Opens a filled-in report on Island's GitHub page. You read it and send it.", [report]),
                row("Reset settings", "Every setting back to how Island started. Copies are kept.", [reset]),
                row("Turn off Island", "Stops it now and at every login. It says how to turn it on again.", [off]),
            ]),
        ]
        let gTabs = SegmentBar(titles: generalSets.map(\.0))
        general.stack.addArrangedSubview(gTabs)
        gTabs.widthAnchor.constraint(equalToConstant: Self.width - 40).isActive = true
        generalGroups = generalSets.map { set in
            section(general, nil, set.1)
            if let last = general.stack.arrangedSubviews.dropLast().last { general.stack.setCustomSpacing(12, after: last) }
            return general.stack.arrangedSubviews.last!
        }
        for (j, g) in generalGroups.enumerated() { g.isHidden = j != 0 }
        gTabs.onPick = { [weak self] i in self?.showGeneral(i) }
        generalTabs = gTabs

        for c in [showMusic, liveBars, songRing, keyboardKeys, hideSharing, hideMirrored, lockAlerts, quickTests] as [NSControl] {
            c.target = self; c.action = #selector(changed(_:))
        }
        clear.target = self; clear.action = #selector(clearHistory)
        reset.target = self; reset.action = #selector(askReset)
        report.target = self; report.action = #selector(openReport)
        runTests.target = self; runTests.action = #selector(openTests)
        checkUpdate.target = self; checkUpdate.action = #selector(checkUpdateNow)
        off.target = self; off.action = #selector(askTurnOff)

        // Who else can see the island: calls and screenshots, a mirrored screen, the lock screen.
        let privacy = Page(title: "Privacy", symbol: "hand.raised")
        section(privacy, nil, [
            row("Hide from screen sharing", "Others in a call, and your screenshots, see the plain notch.", [hideSharing]),
            row("Hide while mirrored", "Gone while your screen is mirrored to an iPad, TV or monitor, on the Mac too.", [hideMirrored]),
            row("Alerts on the lock screen", "Network and battery alerts show while the Mac is locked. Nothing else does.", [lockAlerts]),
        ])

        // Permissions: what macOS lets Island do, each with a way to fix it. Checked while the page shows.
        let permissions = Page(title: "Permissions", symbol: "lock.shield")
        section(permissions, nil, [
            permissionRow("accessibility", "Accessibility", "Typing in the ⌥V list, click to paste, the Pasted alert and keyboard light keys.",
                          "Privacy_Accessibility"),
            permissionRow("location", "Location", "Wi-Fi names in network alerts. Without it they say Wi-Fi.",
                          "Privacy_LocationServices"),
            permissionRow("audio", "System audio", "Live music bars. Without it the bars bounce on their own.",
                          "Privacy_ScreenCapture"),
        ])
        section(permissions, "Automation", [
            permissionRow("auto:com.spotify.client", "Spotify", "The song, artwork and controls for Spotify.", "Privacy_Automation"),
            permissionRow("auto:com.apple.Music", "Music", "The song, artwork and controls for Apple Music.", "Privacy_Automation"),
        ])

        let pages = [music, activities, alerts, clipboard, general, privacy, permissions]
        let room = (NSScreen.main?.visibleFrame.height ?? 800) - 140
        // The tallest page's height (all are close to the Music page's now that Alerts has tabs), so no
        // page needs to scroll; fitting the screen.
        for p in pages { _ = p.view }
        let fixed = min(pages.map(\.natural).max() ?? music.natural, room)
        for p in pages { p.fix(height: fixed) }
        self.pages = pages
        let barH = PageBar.height
        let content = NSView(frame: NSRect(x: 0, y: 0, width: Self.width, height: fixed + barH + 1))
        for p in pages {
            p.view.frame = NSRect(x: 0, y: 0, width: Self.width, height: fixed)
            p.view.autoresizingMask = [.width, .height]
            content.addSubview(p.view)
        }
        let bar = PageBar(pages: pages.map { ($0.title ?? "", $0.symbolName) })
        bar.frame = NSRect(x: 0, y: fixed + 1, width: Self.width, height: barH)
        bar.autoresizingMask = [.width, .minYMargin]
        bar.onPick = { [weak self] i in self?.select(i) }
        content.addSubview(bar)
        pageBar = bar
        let line = NSBox(frame: NSRect(x: 0, y: fixed, width: Self.width, height: 1))
        line.boxType = .separator
        line.autoresizingMask = [.width, .minYMargin]
        content.addSubview(line)
        let w = Window(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: fixed + barH + 1),
                       styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        w.hidesOnDeactivate = false                   // panels hide when their app isn't in front; this one stays
        w.becomesKeyOnlyIfNeeded = false
        w.isReleasedWhenClosed = false
        // Opens where you are, over a full-screen app too (the island shows there, so Settings… can be chosen there).
        w.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        w.delegate = self
        w.contentView = content
        w.title = "Island Settings"
        // No text cursor anywhere in this window (no text fields; Custom… is its own sheet): without
        // cursor rects, scrolling doesn't walk every row's views to update them on every frame
        // (about a tenth less CPU while scrolling). Again each time it becomes key, in case AppKit
        // turns them back on.
        w.disableCursorRects()
        window = w
        current = -1
        select(0)
        return w
    }

    /// Shows page i (the others stay in the window, hidden).
    private func select(_ i: Int) {
        guard i >= 0, i < pages.count, i != current else { return }
        for (j, p) in pages.enumerated() where (j == i) == p.view.isHidden { p.view.isHidden = j != i }
        current = i
        pageBar?.selected = i
        refreshUsage()                        // its cost lines (hidden pages' lines aren't updated)
        refreshPermissions()                  // the Permissions page: checked as it shows
    }


    /// Test hooks settings:end / settings:mid: the page scrolled down, if it scrolls.
    func scrollTo(_ part: CGFloat) {
        if current >= 0, current < pages.count { pages[current].scrollTo(part) }
    }

    private func flagRow(_ key: String, preview: Bool = false, extra: NSControl? = nil) -> NSView {
        let r = Self.flagRows.first { $0.key == key }!
        let sw = LightSwitch()
        sw.target = self; sw.action = #selector(changed(_:))
        flagSwitches[key] = sw
        var controls: [NSControl] = []
        if let extra { controls.append(extra) }
        if preview {
            let b = NSButton(image: NSImage(systemSymbolName: "play.circle", accessibilityDescription: "Preview")!,
                             target: self, action: #selector(previewAlert(_:)))
            b.isBordered = false
            b.identifier = NSUserInterfaceItemIdentifier(key)
            b.toolTip = "Show this alert on the island now"
            b.contentTintColor = .secondaryLabelColor
            controls.append(b)
        }
        controls.append(sw)
        let v = row(r.title, r.detail, controls, usageKey: Self.measured.contains(key) ? key : nil)
        flagRowViews[key] = v
        return v
    }

    private func choicePopup(_ key: String) -> NSPopUpButton {
        let p = NSPopUpButton()
        p.target = self; p.action = #selector(changed(_:))
        p.controlSize = .regular
        popups[key] = p
        return p
    }
    private func musicRow(_ v: NSView, _ c: NSControl) -> NSView { musicRows.append((v, c)); return v }

    private func choiceRow(_ key: String, _ title: String, _ detail: String) -> NSView {
        row(title, detail, [choicePopup(key)])
    }

    private func indent(_ v: NSView, by x: CGFloat) -> NSView {
        let wrap = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: x),
            v.trailingAnchor.constraint(lessThanOrEqualTo: wrap.trailingAnchor),
            v.topAnchor.constraint(equalTo: wrap.topAnchor),
            v.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
        ])
        return wrap
    }

    /// One rounded box of rows with thin lines between them, like System Settings' groups.
    private func group(_ rows: [NSView]) -> NSBox {
        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 10
        box.borderWidth = 0
        box.fillColor = NSColor(name: nil) { a in
            a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor.white.withAlphaComponent(0.05)
                                                              : NSColor.black.withAlphaComponent(0.04)
        }
        box.contentViewMargins = .zero
        let inner = NSStackView()
        inner.orientation = .vertical
        inner.spacing = 0
        inner.translatesAutoresizingMaskIntoConstraints = false
        for (i, r) in rows.enumerated() {
            if i > 0 {
                let line = NSBox(); line.boxType = .separator
                inner.addArrangedSubview(line)
                line.leadingAnchor.constraint(equalTo: inner.leadingAnchor, constant: 12).isActive = true
                line.trailingAnchor.constraint(equalTo: inner.trailingAnchor, constant: -12).isActive = true
            }
            inner.addArrangedSubview(r)
            r.leadingAnchor.constraint(equalTo: inner.leadingAnchor).isActive = true
            r.trailingAnchor.constraint(equalTo: inner.trailingAnchor).isActive = true
        }
        box.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            inner.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            inner.topAnchor.constraint(equalTo: box.topAnchor),
            inner.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])
        return box
    }

    /// Title and a line of detail on the left, the controls on the right.
    // MARK: Permissions page

    /// key → its status text and Fix button.
    private var permissionViews: [String: (status: NSTextField, fix: NSButton)] = [:]
    private let permissionQueue = DispatchQueue(label: "island.permissions")
    private lazy var locator = CLLocationManager()

    private func permissionRow(_ key: String, _ title: String, _ detail: String, _ pane: String) -> NSView {
        let status = NSTextField(labelWithString: "…")
        status.font = .systemFont(ofSize: 12, weight: .medium)
        status.alignment = .right
        let fix = NSButton(title: "Fix", target: self, action: #selector(fixPermission(_:)))
        fix.bezelStyle = .rounded
        fix.controlSize = .small
        fix.identifier = NSUserInterfaceItemIdentifier("x-apple.systempreferences:com.apple.preference.security?" + pane)
        fix.isHidden = true
        permissionViews[key] = (status, fix)
        return row(title, detail, [status, fix])
    }

    @objc private func fixPermission(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        // Location never answered: macOS's own question again (Island isn't in that list until it's answered).
        if id == "ask-location" { locator.requestWhenInUseAuthorization(); return }
        if let url = URL(string: id) { NSWorkspace.shared.open(url) }
    }

    enum PermissionState { case on, off, notAsked, notRunning, notInstalled, unknown }

    /// Each permission's state, worked out off the main thread (asking about an app can take a moment).
    private func refreshPermissions() {
        guard current == pages.count - 1, window?.isVisible == true else { return }   // only while the page shows
        let location = locator.authorizationStatus
        let liveBars = UserDefaults.standard.object(forKey: "liveBars") as? Bool ?? true
        permissionQueue.async { [weak self] in
            var states: [String: PermissionState] = [:]
            states["accessibility"] = AXIsProcessTrusted() ? .on : .off
            switch location {
            case .authorizedAlways: states["location"] = .on
            case .denied, .restricted: states["location"] = .off
            case .notDetermined: states["location"] = .notAsked
            @unknown default: states["location"] = .unknown
            }
            // macOS can't be asked about System audio: On once real sound has come through (remembered,
            // so a restart before the next song doesn't show it as unconfirmed again).
            let heard = AudioLevelTap.heardSound || UserDefaults.standard.bool(forKey: "audioHeard")
            states["audio"] = heard ? .on : (liveBars ? .unknown : .notAsked)
            for bundle in ["com.spotify.client", "com.apple.Music"] { states["auto:" + bundle] = Self.automation(bundle) }
            DispatchQueue.main.async { self?.showPermissions(states, liveBars: liveBars) }
        }
    }

    private func showPermissions(_ states: [String: PermissionState], liveBars: Bool) {
        for (key, state) in states {
            guard let v = permissionViews[key] else { continue }
            let (text, color): (String, NSColor)
            switch state {
            case .on: (text, color) = ("On", .systemGreen)
            case .off: (text, color) = ("Off", .systemOrange)
            case .notAsked: (text, color) = (key == "audio" ? "Not used" : key == "location" ? "Not answered" : "Asks when used",
                                             .secondaryLabelColor)
            case .notRunning: (text, color) = ("Checked when it's open", .secondaryLabelColor)
            case .notInstalled: (text, color) = ("Not installed", .tertiaryLabelColor)
            case .unknown: (text, color) = ("Not confirmed yet", .secondaryLabelColor)
            }
            if v.status.stringValue != text { v.status.stringValue = text }
            v.status.textColor = color
            // Fix where something can be done: off, never asked, or (audio) bars on but no sound has come through.
            // An app never asked about isn't in System Settings' list yet: macOS asks the first time it's used.
            v.fix.isHidden = !(state == .off || (state == .notAsked && key == "location") || (state == .unknown && key == "audio"))
            if key == "location" {
                let ask = state == .notAsked
                v.fix.title = ask ? "Ask" : "Fix"
                v.fix.identifier = NSUserInterfaceItemIdentifier(ask ? "ask-location"
                    : "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")
            }
        }
    }

    /// Whether Island may control an app with Apple events, without asking (nothing pops up).
    static func automation(_ bundle: String) -> PermissionState {
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) != nil else { return .notInstalled }
        var addr = AEAddressDesc()
        let bytes = Array(bundle.utf8)
        guard AECreateDesc(DescType(typeApplicationBundleID), bytes, bytes.count, &addr) == noErr else { return .unknown }
        defer { AEDisposeDesc(&addr) }
        switch AEDeterminePermissionToAutomateTarget(&addr, AEEventClass(typeWildCard), AEEventID(typeWildCard), false) {
        case noErr: return .on
        case OSStatus(errAEEventNotPermitted): return .off
        case OSStatus(errAEEventWouldRequireUserConsent): return .notAsked
        case OSStatus(procNotFound): return .notRunning
        default: return .unknown
        }
    }

    private func row(_ title: String, _ detail: String, _ controls: [NSControl], usageKey: String? = nil) -> NSView {
        let r = NSView()
        let t = NSTextField(labelWithString: title)
        t.font = .systemFont(ofSize: 13)
        let d = NSTextField(wrappingLabelWithString: detail)
        d.font = .systemFont(ofSize: 11)
        d.textColor = .secondaryLabelColor
        // What it costs on this Mac, in a quieter line under the detail.
        let u: NSTextField? = usageKey.map { k in
            let l = NSTextField(wrappingLabelWithString: usage(k) ?? "")
            l.font = .systemFont(ofSize: 10.5)
            l.textColor = .tertiaryLabelColor
            usageLabels[k] = l
            // Measure costs on: the line shows as soon as the window opens, so it's there (with room
            // for it) when the page measures its height.
            let shown = UserDefaults.standard.object(forKey: "measureCosts") as? Bool ?? true
            if shown && l.stringValue.isEmpty { l.stringValue = "Measuring on this Mac…" }
            let collapse = l.heightAnchor.constraint(equalToConstant: 0)
            collapse.isActive = !shown
            usageCollapse[k] = collapse
            l.isHidden = !shown
            return l
        }
        let right = NSStackView(views: controls)
        right.orientation = .horizontal
        right.spacing = 10
        for v in [t, d, right] + (u.map { [$0] } ?? []) as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; r.addSubview(v) }
        for c in controls { c.setContentCompressionResistancePriority(.required, for: .horizontal) }
        right.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            t.leadingAnchor.constraint(equalTo: r.leadingAnchor, constant: 12),
            t.topAnchor.constraint(equalTo: r.topAnchor, constant: 7),
            t.trailingAnchor.constraint(lessThanOrEqualTo: right.leadingAnchor, constant: -16),
            d.leadingAnchor.constraint(equalTo: t.leadingAnchor),
            d.topAnchor.constraint(equalTo: t.bottomAnchor, constant: 2),
            d.trailingAnchor.constraint(lessThanOrEqualTo: right.leadingAnchor, constant: -16),
            right.trailingAnchor.constraint(equalTo: r.trailingAnchor, constant: -12),
            right.centerYAnchor.constraint(equalTo: r.centerYAnchor),
        ])
        if let u {
            NSLayoutConstraint.activate([
                u.leadingAnchor.constraint(equalTo: t.leadingAnchor),
                u.topAnchor.constraint(equalTo: d.bottomAnchor, constant: 1),
                u.trailingAnchor.constraint(lessThanOrEqualTo: right.leadingAnchor, constant: -16),
                u.bottomAnchor.constraint(equalTo: r.bottomAnchor, constant: -7),
            ])
        } else {
            d.bottomAnchor.constraint(equalTo: r.bottomAnchor, constant: -7).isActive = true
        }
        return r
    }

    /// The list changed (a copy, ✕, forgotten, cleared): Clear History follows while the window is open.
    func clipsChanged(empty: Bool) { clear.isEnabled = !empty }

    // Shown again: something may have changed meanwhile (copies forgotten or added, a setting reset).
    func windowDidBecomeKey(_ notification: Notification) { window?.disableCursorRects(); refresh() }

    private func refresh() {
        let d = UserDefaults.standard
        func bool(_ k: String) -> Bool { d.object(forKey: k) as? Bool ?? true }
        showMusic.state = bool("showMusic") ? .on : .off
        liveBars.state = bool("liveBars") ? .on : .off
        songRing.state = bool("songRing") ? .on : .off
        keyboardKeys.state = bool("keyboardLightKeys") ? .on : .off
        hideSharing.state = bool("hideFromSharing") ? .on : .off
        hideMirrored.state = d.bool(forKey: "hideWhenMirrored") ? .on : .off      // off unless turned on
        lockAlerts.state = d.bool(forKey: "alertsOnLockScreen") ? .on : .off      // off unless turned on
        quickTests.state = d.bool(forKey: "quickTests") ? .on : .off              // off: the full run
        // Show music off: the switches that only change the music fade (their own choice is kept).
        for (v, c) in musicRows { c.isEnabled = bool("showMusic"); v.alphaValue = bool("showMusic") ? 1 : 0.4 }
        for (k, sw) in flagSwitches {
            sw.state = bool(k) ? .on : .off
            // All alerts off: the single alerts fade (their own choice is kept, shown as it is).
            if k.hasPrefix("alert"), k != "alertsAll" {
                sw.isEnabled = bool("alertsAll")
                flagRowViews[k]?.alphaValue = bool("alertsAll") ? 1 : 0.4
            }
        }
        for (k, p) in popups {
            let list = Self.choices[k] ?? []
            // What's saved, as text ("1", "28800", "20,10,5"); a value set another way (e.g. 1.2 s from
            // an older Terminal command) shows as itself instead of being changed.
            var saved = Self.savedText(k) ?? Self.defaultChoice[k] ?? list.first?.1 ?? ""
            if k == "clipForget", saved == "0" || saved == "86400" { saved = "28800" }   // what Island uses for those
            // Rebuilt only when its items change (a value set another way comes or goes): rebuilding a
            // menu that's open would close it under the pointer.
            let i = list.firstIndex(where: { Self.same($0.1, saved) })
            // The choice Island uses when nothing is set says so: "1 second (Default)".
            let standard = Self.defaultChoice[k] ?? list.first?.1
            let titles = list.map { $0.1 == standard ? "\($0.0) (Default)" : $0.0 } + (i == nil ? [Self.describe(k, saved)] : [])
                + (Self.customRange[k] != nil ? [Self.customTitle] : [])
            if p.itemTitles != titles { p.removeAllItems(); p.addItems(withTitles: titles) }
            p.selectItem(at: i ?? list.count)
        }
        clear.isEnabled = clipCount() > 0
    }
    static func savedText(_ k: String) -> String? {
        let v = UserDefaults.standard.object(forKey: k)
        if let n = v as? NSNumber { return String(format: "%g", n.doubleValue) }
        return v as? String
    }
    private static func same(_ a: String, _ b: String) -> Bool {
        if let x = Double(a), let y = Double(b) { return x == y }
        return a == b
    }
    private static func describe(_ k: String, _ v: String) -> String {
        let n = Double(v) ?? 0
        switch k {
        case "hoverDelay", "closeDelay": return n == 1 ? "1 second" : String(format: "%g seconds", n)
        case "clipForget":
            let fmt = DateComponentsFormatter(); fmt.unitsStyle = .full; fmt.allowedUnits = [.hour, .minute, .second]
            return fmt.string(from: n) ?? "\(Int(n)) seconds"
        default: return v
        }
    }

    @objc private func changed(_ sender: NSControl) {
        func flag(_ s: LightSwitch) -> String { s.state == .on ? "1" : "0" }
        switch sender {
        case showMusic: apply("showMusic=\(flag(showMusic))")
        case liveBars: apply("liveBars=\(flag(liveBars))")
        case songRing: apply("songRing=\(flag(songRing))")
        case keyboardKeys: apply("keyboardLightKeys=\(flag(keyboardKeys))")
        case hideSharing: apply("hideFromSharing=\(flag(hideSharing))")
        case hideMirrored: apply("hideWhenMirrored=\(flag(hideMirrored))")
        case lockAlerts: apply("alertsOnLockScreen=\(flag(lockAlerts))")
        case quickTests: UserDefaults.standard.set(quickTests.state == .on, forKey: "quickTests")   // only Run tests reads it
        default:
            if let k = flagSwitches.first(where: { $0.value === sender })?.key, let sw = sender as? LightSwitch {
                apply("\(k)=\(flag(sw))")
            } else if let k = popups.first(where: { $0.value === sender })?.key, let p = sender as? NSPopUpButton {
                let list = Self.choices[k] ?? []
                let i = p.indexOfSelectedItem
                if p.titleOfSelectedItem == Self.customTitle { askCustom(k); return }
                if i >= 0, i < list.count { apply("\(k)=\(list[i].1)") }   // the custom one: as it is
            }
        }
        refresh()
    }

    static let customTitle = "Custom…"

    /// "Custom…": type a time in seconds (within the setting's range); Cancel leaves it as it was.
    private func askCustom(_ key: String) {
        guard let w = window, let range = Self.customRange[key] else { return }
        let ask = NSAlert()
        ask.messageText = "Close the open island after"
        ask.informativeText = String(format: "Seconds after the pointer leaves it, from %g to %g.", range.lowerBound, range.upperBound)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        field.placeholderString = "e.g. 1.5"
        if let v = Self.savedText(key).flatMap(Double.init), v > 0 { field.stringValue = String(format: "%g", v) }
        ask.accessoryView = field
        ask.addButton(withTitle: "Set")
        ask.addButton(withTitle: "Cancel")
        ask.window.initialFirstResponder = field
        ask.beginSheetModal(for: w) { [weak self] r in
            guard let self else { return }
            let typed = field.stringValue.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
            if r == .alertFirstButtonReturn, let v = Double(typed) {
                let clamped = min(max(v, range.lowerBound), range.upperBound)
                self.apply("\(key)=\(String(format: "%g", (clamped * 10).rounded() / 10))")   // tenths of a second
            }
            self.refresh()                                       // Cancel or nothing usable: back as it was
        }
    }

    @objc private func previewAlert(_ sender: NSButton) {
        guard let k = sender.identifier?.rawValue else { return }
        apply("preview=\(k)")
    }

    @objc private func clearHistory() {
        guard let w = window else { return }
        let ask = NSAlert()
        ask.messageText = "Clear clipboard history?"
        ask.informativeText = "Every copy in the island's list goes, pinned ones too. This can't be undone."
        ask.addButton(withTitle: "Clear")
        ask.addButton(withTitle: "Cancel")
        ask.beginSheetModal(for: w) { [weak self] r in
            guard r == .alertFirstButtonReturn else { return }
            self?.apply("clearClipboard=1")
            self?.refresh()
        }
    }

    @objc private func openReport() { NSWorkspace.shared.open(ProblemReport.url()) }

    /// Settings: Run tests. tests/check.sh from the folder Island was built in (build.sh notes it),
    /// in a Terminal window: a small .command file that Terminal opens and runs. No folder: says so.
    @objc private func openTests() {
        let folder = Bundle.main.infoDictionary?["IslandProjectFolder"] as? String ?? ""
        guard !folder.isEmpty, FileManager.default.isExecutableFile(atPath: folder + "/tests/check.sh") else {
            let say = NSAlert()
            say.messageText = "Can't find Island's tests"
            say.informativeText = "They're in the folder Island was built from (tests/check.sh), which isn't there any more. Build Island again with ./build.sh from its folder."
            if let w = window { say.beginSheetModal(for: w) } else { say.runModal() }
            return
        }
        let quoted = "'" + folder.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Island Tests.command")
        let quick = UserDefaults.standard.bool(forKey: "quickTests") ? " quick" : ""
        let script = "#!/bin/zsh\ncd \(quoted) && tests/check.sh\(quick)\n"
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            NSWorkspace.shared.open(url)
        } catch { NSSound.beep() }
    }

    @objc private func checkUpdateNow() { apply("checkUpdate=1") }

    @objc private func askReset() {
        guard let w = window else { return }
        let ask = NSAlert()
        ask.messageText = "Reset Island's settings?"
        ask.informativeText = "Every setting goes back to how Island started: everything on, the usual times and limits. Your clipboard copies are kept."
        ask.addButton(withTitle: "Reset")
        ask.addButton(withTitle: "Cancel")
        ask.beginSheetModal(for: w) { [weak self] r in
            guard r == .alertFirstButtonReturn else { return }
            self?.apply("reset=1")
            self?.refresh()
        }
    }

    @objc private func askTurnOff() {
        guard let w = window else { return }
        let ask = NSAlert()
        ask.messageText = "Turn off Island?"
        ask.informativeText = "It stops now and stays off at every login. Nothing is deleted. To turn it on again, type this in Terminal:\n\n~/Library/Application\\ Support/Island.noindex/island on"
        ask.addButton(withTitle: "Turn Off")
        ask.addButton(withTitle: "Cancel")
        ask.beginSheetModal(for: w) { [weak self] r in
            if r == .alertFirstButtonReturn { self?.turnOff() }
        }
    }
}

