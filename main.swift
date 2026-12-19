// Island — a Dynamic Island for the MacBook notch, modelled on Apple's Mac Dynamic Island
// (MacBook Pro, Oct 2026): home for Siri, music, clipboard history and live activities. Built only with Apple frameworks.
//
// Idle      just the black notch; it "lifts" slightly when the pointer is over it
// Compact   wings beside the notch while music plays (artwork + live waveform)
// Notice    drops down for a few seconds (charging, low battery, headphones)
// Expanded  click the island: music controls, clipboard, Siri and Settings buttons
// Clipboard click 📋 in the open island: the last things you copied; click one to copy it again
// Settings  the ⚙︎ button beside Siri in the open island (🗑 beside 📋 on the clipboard page: Clear History).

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

/// Island text white. Pure white text on the island's true black blooms on the mini-LED screen.
let islandWhiteLevel: CGFloat = 246.0 / 255   // a little brighter than menu bar text (237), softer than pure white
/// Wing text uses the menu bar's own font (13 pt regular) so it reads like the menu bar beside it.
let wingFont = Font.system(size: NSFont.menuBarFont(ofSize: 0).pointSize)   // same face; this form can shrink to fit
let wingNSFont = NSFont.menuBarFont(ofSize: 0)
/// Coloured numbers on the right: thin coloured strokes look soft on black, so they get medium weight.
let wingValueFont = Font.system(size: NSFont.menuBarFont(ofSize: 0).pointSize).weight(.medium).monospacedDigit()
/// Clipboard previews on the right ("hello from…", "brave.com"): one quiet size that
/// never shrinks, so every copy looks the same; too long ends in "…".
let wingPreviewSize: CGFloat = 12
let islandWhite = Color(white: islandWhiteLevel)

// MARK: - Model

struct NowPlaying: Equatable {
    var app: String            // "Spotify", "Music", "Tunes" or "YouTube Music" (see MusicPlayers)
    var title: String
    var artist: String
    var isPlaying: Bool
    /// Playing but still waiting for its data (YouTube Music on a slow connection): the song stays
    /// on the island, but its time holds and the bars rest until sound really starts.
    var loading = false
    var position: Double
    var duration: Double
    var fetchedAt: Date
    var artworkURL: String     // Spotify only

    /// Position right now, moving smoothly between the 1-second polls.
    func livePosition(at now: Date) -> Double {
        guard isPlaying, !loading else { return position }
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
    var trailingTint: Color = islandWhite
    var trailingIcon: NSImage? = nil     // app icon shown just before the trailing text
    var leadingIcon: NSImage? = nil      // an app icon in place of the symbol (Pasted/Dropped: where it came from)
    var trailingIsApp = false            // Pasted/Dropped: "→ App", white and the size of the title (not a small preview)
    var undoable = false                 // clicking it undoes what it reports (resumes the music)
    var opensClipboard = false           // "Copied": clicking it opens the clipboard list
    var opensApp: String? = nil          // bundle id: clicking it brings that app forward ("Claude · Done")
    var urgent = false                   // a warning (Low Battery, Not Ejected): background news waits for it
    var isAppAlert = false               // an `island alert` ("Claude · Done"): the next one may take its place at once
    var scrollsLong = false              // a name you gave (drive, screen, network): scrolls when too long, never "…"
    var level: Double? = nil             // Keyboard backlight: 0…1, a slim bar in the right wing instead of text
    /// The Mac's network and battery alerts (Online, Offline, Hotspot, Charging, Battery, Low Power…):
    /// the ones Settings → Alerts on the lock screen lets through while the Mac is locked.
    var forLockScreen: Bool {
        !isAppAlert && (symbol.hasPrefix("battery.") || ["bolt.fill", "wifi", "wifi.slash", "personalhotspot"].contains(symbol))
    }
}

struct BatteryInfo: Equatable {
    var percent: Int; var charging: Bool; var onAC: Bool
    var minutesToFull: Int? = nil      // macOS's estimate while charging (nil while it's still working it out)
}

/// Something you copied. Kept in memory only (never written to disk, except a dragged picture
/// for two minutes), cleared when Island restarts.
struct ClipItem: Identifiable, Equatable {
    enum Kind { case text, link, image, files }
    let id = UUID()
    let kind: Kind
    var text: String          // the text / link / file names (for files: paths joined by newlines)
    let image: NSImage?       // images: a small preview only (decoding the full picture to draw 22 pt costs a lot)
    var data: Data? = nil     // images: the original bytes, copied back as they were
    var dataType: NSPasteboard.PasteboardType? = nil
    var rtf: Data? = nil      // text with formatting (bold, links…), copied back with it
    var date: Date
    var pinned = false        // kept at the top; never pushed out or forgotten
    var source: String? = nil // the app it was copied from
    var sourceIcon: NSImage? = nil
    var sourcePath: String? = nil  // that app on disk, so its badge follows app updates
    var file: URL? = nil      // a screenshot saved as a file: where it is (↗ shows it in Finder)
    var expires: Date? = nil  // screenshots (5 min) and codes/cards/IBANs (1 min): gone from the list and clipboard
    var shotScreen: String? = nil  // a whole-screen screenshot while several screens are on: "Mac", "iPad"…
    var color: NSColor? = nil // a colour code (#FF6A00, rgb(…), hsl(…)): shown as a swatch
    var mask: String? = nil   // cards and IBANs: shown hidden ("Card •••• 4242"), pasted in full
    /// Something that can be opened: a web link, files or a saved screenshot (shown in Finder).
    var canOpen: Bool { kind == .link || kind == .files || file != nil }
    // id + what can change on an item (pin, time); comparing image data every redraw would cost a lot.
    static func == (a: ClipItem, b: ClipItem) -> Bool { a.id == b.id && a.pinned == b.pinned && a.date == b.date }
}

enum IslandState: Equatable { case idle, compact, notice, expanded, clipboard }
enum Activity: Equatable { case custom, task, download, music }

/// Something macOS is doing that takes a while: a Finder copy, a Time Machine backup.
struct SystemTask: Equatable {
    var title: String            // "Copying Movie.mov", "Backing Up"
    var symbol: String
    var fraction: Double?        // 0…1 when known
    var tint: NSColor
    var value: String { fraction.map { "\(Int(($0 * 100).rounded()))%" } ?? "" }
}

/// A file downloading in a browser (Chrome/Brave .crdownload, Safari .download, Firefox .part).
/// A screen the Mac is connected to (an iPad with Sidecar, a monitor, an AirPlay TV) and how.
struct ScreenLink: Equatable {
    var name: String          // "iPad", "LG UltraFine", "Living Room"
    var symbol: String        // ipad.landscape, display, airplayvideo
    var mirroring: Bool       // showing the same picture as the Mac (else extending it)
    var brand: String? = nil  // the maker, from the screen itself (a monitor's EDID, an AirPlay TV's announcement) or its name
    var kind: String? = nil   // what it is when the symbol can't say ("Mac" for AirPlay to a Mac)
    var mode: String { mirroring ? "Mirroring" : "Extended" }
}

struct DownloadInfo: Equatable {
    var name: String
    var fraction: Double?        // 0…1 when the browser reports it, else nil
    var bytes: Int64
    var count: Int               // downloads in progress
    var appIcon: NSImage? = nil  // the browser doing the download
    var appTint: NSColor? = nil  // its colour (from the icon)
    var total: Int64? = nil      // full size when known
}

/// An activity posted from Shortcuts or Terminal with the `island` command.
struct CustomActivity: Equatable {
    var title: String
    var symbol: String
    var fraction: Double?        // 0…1, or nil for no progress
    var detail: String
    var updated: Date
}

final class IslandModel: ObservableObject {
    // Notch geometry (points), set from the screen.
    @Published var notchWidth: CGFloat = 185
    @Published var notchHeight: CGFloat = 32
    /// No notch on this Mac (or the lid is closed): Island draws its own black notch at the top centre.
    @Published var drawnNotch = false
    /// Closed-island artwork: 20 pt, with 4 pt to spare above and below (a real notch is 28.5 pt or
    /// taller); only a drawn notch in a 24 pt menu bar gets smaller artwork (16 pt).
    var compactArt: CGFloat { min(20, max(14, (notchHeight - 8).rounded(.down))) }
    /// The app in front fills the drawn notch's screen (full screen): a drawn notch would cover its
    /// top, so it keeps out of the way until there's news or you open it (⌥V, a click on an alert).
    @Published var frontFullScreen = false
    /// The drawn notch is out of the way: nothing to see, and the pointer passes through to the app.
    var drawnHidden: Bool { drawnNotch && (frontFullScreen || videoFullScreen) && (state == .idle || state == .compact) }

    @Published var nowPlaying: NowPlaying? {
        didSet { WaveformDriver.shared.setLoading(nowPlaying?.loading == true) }   // loading: the bars rest
    }
    /// While the progress bar is dragged: the second under the pointer (the elapsed time shows it).
    @Published var scrubSeconds: Int?
    @Published var artwork: NSImage?
    @Published var artColor: NSColor = .white   // tint for the song ring and controls, taken from the artwork
    @Published var barColors: [NSColor] = Array(repeating: .white, count: MusicBars.count)   // each bar: its slice of the artwork, like Now Playing
    @Published var outputName = ""              // current sound output (for the output button icon)
    @Published var outputKind: UInt32 = 0
    @Published var notice: Notice? {
        didSet { if notice == nil { noticeClosing = false } }   // gone however it went: not closing any more
    }
    /// The notice that counts as showing: one that is closing is already gone for everything else
    /// (a copy, a tap, other news, the open island), though it is still drawn while it fades.
    var liveNotice: Notice? { noticeClosing ? nil : notice }
    @Published var battery: BatteryInfo?
    /// Connected Bluetooth devices that report a battery (AirPods, a Magic Mouse…), in ring order
    /// (see ringOrder): the first is the one the ring rests on.
    @Published var devices: [DeviceBattery] = []
    /// The ring shows the AirPods' case for 3 s, 3 s after the island opens.
    @Published var showingCase = false
    /// The device the ring shows while it steps through them after opening; nil = the first.
    @Published var ringName: String?
    @Published var download: DownloadInfo?
    @Published var custom: CustomActivity?
    @Published var task: SystemTask?                    // a Finder copy or Time Machine backup
    @Published var now = Date()

    @Published var expanded = false {
        didSet {
            isOpen = expanded
            guard !expanded else { return }
            if showingClipboard { showingClipboard = false }   // opens on the player next time
            if confirmClear { confirmClear = false }           // a half-done 🗑 click doesn't wait for next time
            if hoverClip != nil { hoverClip = nil }            // no row left lit for next time
            if clipFilter != nil { clipFilter = nil }          // typing ends with the list
            clipPointerY = nil; clipScrollY = 0
        }
    }
    @Published var lifted = false {        // pointer resting on the island
        didSet { isLifted = lifted; if lifted != oldValue { debugHoverLog(lifted ? "lift" : "drop") } }
    }
    /// Plain copies of `expanded` and `lifted` for the pointer check ~17 times a second: reading a
    /// @Published value goes through Combine (a type check each time), which was most of that check's cost.
    private(set) var isOpen = false, isLifted = false
    @Published var noticeShown = false     // drives the notice's slide-in
    /// The alert being replaced by another, on its own layer while it fades out (a crossfade).
    @Published var noticeOut: Notice? = nil
    @Published var noticeOutFading = false
    /// The notice is going: the island closes to what comes next while its text fades with it.
    @Published var noticeClosing = false
    var noticeShownAt = Date.distantFuture // when it slid in: a long name scrolls from then
    /// A video is playing full screen: keep to the bare notch (alerts still show).
    @Published var videoFullScreen = false
    /// The open island is showing clipboard history instead of the player.
    @Published var showingClipboard = false {
        didSet { if !showingClipboard, confirmClear { confirmClear = false } }
    }
    /// 🗑 beside 📋 was clicked once: it's red, and a second click within 3 s clears the list.
    @Published var confirmClear = false
    /// Pinned items first, then the rest newest first (at most `clipLimit` of those). Set with `arrange`.
    @Published var clips: [ClipItem] = [] {
        didSet {
            refilter(); relightClip(); keepPick()     // pin / remove / a new copy moves rows under a still pointer; all copies searched again
            if clips.isEmpty, confirmClear { confirmClear = false }   // emptied another way: 🗑 doesn't come back red with the next copy
        }
    }
    /// What's been typed while ⌥V's list is open (nil: the list didn't come from ⌥V, keys aren't taken).
    /// Only the rows that contain it show; it's never kept once the list closes.
    @Published var clipFilter: String? {
        didSet { if clipFilter != oldValue { refilter(typing: true); clipPick = 0; relightClip() } }
    }
    /// The row ↑↓ picked while typing (Return pastes it): an index into `shownClips`.
    @Published var clipPick = 0
    /// Something has been typed: the list is filtered and the typed text shows above it.
    var clipFiltering: Bool { !(clipFilter ?? "").isEmpty }
    /// The rows the list shows: all of them, or those matching what's typed. Worked out once when the
    /// copies or what's typed change (the list, its size and the pointer check read it many times a second).
    private(set) var shownClips: [ClipItem] = []
    /// Where what's typed is in each shown copy's text (a UTF-16 offset), so its row can show that line
    /// without searching a big copy again on every redraw.
    private(set) var matchAt: [UUID: Int] = [:]
    /// Each copy's text with case and accents taken out, made once when typing starts and dropped when the
    /// list closes. Searching it plainly takes ~8 ms for a 2 MB copy; ignoring case and accents while
    /// searching took ~130 ms each key, holding up the island.
    private var folded: [UUID: (text: String, sameLength: Bool)] = [:]
    private static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
    /// What the shown rows were found with (folded), so a letter added after it searches only those rows.
    private var filteredFor = ""
    /// typing: what's typed changed (not the copies). A letter added can only drop rows, so only the
    /// rows still showing are searched; Delete, Esc or a change to the copies searches them all again.
    private func refilter(typing: Bool = false) {
        guard let f = clipFilter?.trimmingCharacters(in: .whitespaces), !f.isEmpty else {
            shownClips = clips; matchAt = [:]; filteredFor = ""
            if clipFilter == nil { folded = [:] }
            return
        }
        let wanted = Self.fold(f)
        let narrowing = typing && !filteredFor.isEmpty && wanted.contains(filteredFor)
        filteredFor = wanted
        var at: [UUID: Int] = [:]
        shownClips = (narrowing ? shownClips : clips).filter { c in
            let fold: (text: String, sameLength: Bool)
            if let known = folded[c.id] { fold = known } else {
                // What the row says (a hidden card matches only what's shown: "Card •••• 4242"). Not the app it
                // came from: one letter would then match nearly everything copied from that app.
                let said: String
                switch c.kind {
                case .image: said = c.file == nil ? "Image" : "Screenshot " + (c.shotScreen ?? "")
                case .files: said = c.text.split(separator: "\n").map { URL(fileURLWithPath: String($0)).lastPathComponent }.joined(separator: " ")
                default: said = c.mask ?? c.text
                }
                let t = Self.fold(said)
                fold = (t, t.utf16.count == said.utf16.count)
                folded[c.id] = fold
            }
            guard let r = fold.text.range(of: wanted, options: .literal) else { return false }
            if c.kind == .text || c.kind == .link, c.mask == nil {
                if fold.sameLength {
                    // Same length folded: the place found is the same place in the text itself.
                    at[c.id] = fold.text.utf16.distance(from: fold.text.utf16.startIndex, to: r.lowerBound)
                } else if c.text.utf16.count <= 200_000,
                          // Folding changed its length (accents typed as two parts, as file names from Finder are):
                          // found again in the text itself, for copies small enough to search that way quickly.
                          let r = c.text.range(of: f, options: [.caseInsensitive, .diacriticInsensitive]) {
                    at[c.id] = c.text.utf16.distance(from: c.text.utf16.startIndex, to: r.lowerBound)
                }
            }
            return true
        }
        matchAt = at
    }
    /// The picked row, while ⌥V's list is open.
    var pickedClip: UUID? {
        guard clipFilter != nil, shownClips.indices.contains(clipPick) else { return nil }
        return shownClips[clipPick].id
    }
    private func keepPick() {
        if clipFilter != nil, clipPick >= shownClips.count { clipPick = max(0, shownClips.count - 1) }
    }
    /// Settings: Clipboard → Keep (4, 6, 8 or 10; 8 unless changed).
    var clipLimit: Int { min(10, max(1, (UserDefaults.standard.object(forKey: "clipLimit") as? NSNumber)?.intValue ?? 8)) }
    let pinLimit = 5

    /// Pinned on top (in the order they were pinned), then the others, trimmed to the limits.
    func arrange(_ list: [ClipItem]) -> [ClipItem] {
        Array(list.filter(\.pinned).prefix(pinLimit)) + Array(list.filter { !$0.pinned }.prefix(clipLimit))
    }
    /// Rows visible at once; scroll for the rest.
    let clipVisible = 3
    /// The clipboard row under the pointer (lit up; its time turns into pin / open / ✕).
    @Published var hoverClip: UUID?
    /// Where the pointer is in the list (nil = not over it) and how far the list is scrolled.
    /// The lit row is worked out from these two, so it's right after scrolling, pinning or
    /// removing, even if the pointer hasn't moved.
    var clipPointerY: CGFloat? { didSet { relightClip() } }
    var clipScrollY: CGFloat = 0 { didSet { if clipScrollY != oldValue { relightClip() } } }
    let clipRowHeight: CGFloat = 34
    /// The row showing what's typed (⌥V's list only).
    let clipFilterHeight: CGFloat = 24
    /// A row is being dragged right now.
    var clipDragging = false
    /// When the last row drag ended: the mouse-up that ended it isn't a click, so dropping a row
    /// back on the island never copies or pastes it.
    var clipDragEndedAt = Date.distantPast

    /// The list's frame in the island's own view (top-left origin), for finding the row under the pointer.
    var clipListFrame: CGRect = .zero

    func relightClip() {
        var lit: UUID? = nil
        if let y = clipPointerY {
            let i = Int(((y + clipScrollY) / clipRowHeight).rounded(.down))
            let shown = shownClips
            if shown.indices.contains(i) { lit = shown[i].id }
        }
        if hoverClip != lit { hoverClip = lit }
    }

    // Settings (the settings window), remembered between launches.
    @Published var showMusic = UserDefaults.standard.object(forKey: "showMusic") as? Bool ?? true
    /// The song's progress as a ring round the closed island's artwork (settings window: Song ring).
    @Published var songRing = UserDefaults.standard.object(forKey: "songRing") as? Bool ?? true
    /// The Bluetooth battery ring in the open island (settings window: Device batteries).
    @Published var showDevices = UserDefaults.standard.object(forKey: "showDevices") as? Bool ?? true
    /// macOS's Reduce Motion, kept current (see Motion).
    @Published var reduceMotion = Motion.reduced

    let wing: CGFloat = 54     // narrow enough to clear the menu bar items beside the notch
    let musicWing: CGFloat = 36   // music needs less: just the artwork and the slim bars

    /// Wing width beside the notch for what's showing (music is slimmer than % readouts).
    var activeWing: CGFloat { primary == .music ? musicWing : wing }
    /// Alerts (charging, AirPods…) widen the closed island briefly, always by the same 104 pt a side
    /// (room for "Low Power"). Every alert's words are chosen to fit (label ≤ 66 pt, value ≤ 88 pt at 13 pt); names that
    /// don't (a long drive or network name) end in "…". Text is never shrunk.
    let noticeWing: CGFloat = 104
    let hoverWing: CGFloat = 108    // pointer resting on the island during music: room for the song name (was 130)

    /// Pointer resting on the closed island while music shows: reveal title and artist.
    var showsSongPeek: Bool { lifted && primary == .music }

    /// Live activities shown beside the notch, most important first. Short-lived ones (your own
    /// activity, a download) take the island while they run; music comes back afterwards.
    var activities: [Activity] {
        if videoFullScreen { return [] }          // watching full screen: no wings beside the notch
        var list: [Activity] = []
        if custom != nil { list.append(.custom) }
        if task != nil { list.append(.task) }
        if download != nil { list.append(.download) }
        if showMusic, nowPlaying?.isPlaying == true { list.append(.music) }
        return list
    }
    var primary: Activity? { activities.first }
    /// Rows shown in the open island: an alert, your own activity, a download.
    var activityRowCount: Int { (liveNotice != nil ? 1 : 0) + (custom != nil ? 1 : 0) + (task != nil ? 1 : 0) + (download != nil ? 1 : 0) }

    var state: IslandState {
        if expanded { return showingClipboard ? .clipboard : .expanded }
        // A closing notice is already what comes next (the song, an activity): that fades in while the
        // notice's text fades out, instead of waiting for the notice to be gone (~1 s with no song).
        if notice != nil, !noticeClosing { return .notice }
        if primary != nil { return .compact }
        return .idle
    }

    func size(for state: IslandState) -> CGSize {
        let lift: (CGFloat, CGFloat) = lifted ? (12, 0) : (0, 0)   // hover: a little wider, never lower (was 4 pt lower)
        switch state {
        case .idle: return CGSize(width: notchWidth + lift.0, height: notchHeight + lift.1)
        case .compact:
            if showsSongPeek { return CGSize(width: notchWidth + hoverWing * 2, height: notchHeight + lift.1) }
            return CGSize(width: notchWidth + activeWing * 2 + lift.0, height: notchHeight + lift.1)
        case .notice:
            return CGSize(width: notchWidth + noticeWing * 2, height: notchHeight)
        case .expanded:
            // No music app running (or stopped): no music card, just the clipboard button and Siri.
            let hasMusic = showMusic && nowPlaying != nil
            let rows = CGFloat(activityRowCount)
            // (+6: the clipboard/Siri row is the menu bar's full height, so its icons line up with it.)
            let musicHeight: CGFloat = hasMusic ? 98 : (rows > 0 ? 12 : 0)   // no music, nothing else: level with the notch
            return CGSize(width: 312, height: notchHeight + musicHeight + rows * 34)   // was 360, then 336
        case .clipboard:
            // Top row (clipboard + Siri), then one 34 pt row per item ("Nothing copied yet" when empty).
            // Alerts, downloads and your activities stay as rows above the list, as on the player page.
            let rows = CGFloat(max(1, min(shownClips.count, clipVisible))) + CGFloat(activityRowCount)
            return CGSize(width: 312, height: notchHeight + 4 + rows * 34 + 8 + (clipFiltering ? clipFilterHeight : 0))
        }
    }
}

/// When Storage warns (orange, red): Settings → Alerts → Storage (under 10 GB unless changed), and
/// for a drive under 100 GB a share of it instead (10% / 3%), so a small stick isn't always "full".
func storageLimits(_ total: Int64) -> (low: Int64, veryLow: Int64) {
    let gb = UserDefaults.standard.object(forKey: "storageLimit") as? Double ?? 10
    let red: Double = [5: 1, 10: 3, 20: 5, 50: 10][Int(gb)] ?? 3
    return (min(Int64(gb * 1e9), total / 10), min(Int64(red * 1e9), total * 3 / 100))
}

/// macOS's Reduce Motion (Accessibility → Display), followed at once when it changes: the purely
/// decorative loops (the progress bar's sweep and breathing handle, the song ring's sweep and bass
/// glow) stop and alerts fade in place instead of sliding. What carries information keeps moving:
/// progress, the live bars, spinners, a long name scrolling so it can be read.
enum Motion {
    static let changed = Notification.Name("IslandMotionChanged")
    /// Test hook reducemotion:on|off|real — overrides macOS's setting until "real".
    static var override: Bool? { didSet { update() } }
    /// Kept, not asked each time: the song ring's bass glow checks it ~30 times a second.
    private(set) static var reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    private static func update() {
        reduced = override ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NotificationCenter.default.post(name: changed, object: nil)
    }
    static func follow() {
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                                          object: nil, queue: .main) { _ in update() }
    }
}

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

// MARK: - Watchdog

/// If anything ever holds up Island's main thread for 20 s (a hung app, service or disk it asked
/// something), Island quits and launchd starts it again at once (KeepAlive), instead of every
/// feature staying frozen. Counts awake time only, so the Mac sleeping never trips it. Writes one
/// line to Island.noindex/watchdog.log when it does.
/// Report a problem: a GitHub issue on Island's page, filled in with what went wrong and this Mac's
/// setup, which you read and send yourself (nothing is sent without you). After a crash or a freeze
/// Island says so once, on the next launch; clicking that opens the report.
enum ProblemReport {
    static let repo = "pavanjakku/Island"
    static let frozeFile = NSHomeDirectory() + "/Library/Application Support/Island.noindex/froze.txt"
    private static let seenKey = "problemsSeenUntil"      // crash reports older than this were already offered
    /// What went wrong last time, if anything: read once at launch.
    static var lastProblem: String?

    /// At launch and again 15 s in (macOS can still be writing a crash report when launchd has already
    /// restarted Island): the watchdog's note, or a crash report macOS wrote since the last look.
    /// Looking at once too means a crash that comes back within seconds is still noticed on a later start.
    /// The first launch ever only marks where to start, so crashes from before reporting existed aren't offered.
    static func checkLastRun(_ found: @escaping () -> Void) {
        func look() -> Bool {
            let d = UserDefaults.standard
            let since = d.object(forKey: seenKey) as? Double
            d.set(Date().timeIntervalSince1970, forKey: seenKey)
            var problems: [String] = []
            if let froze = try? String(contentsOfFile: frozeFile, encoding: .utf8) {
                problems.append(froze)
                try? FileManager.default.removeItem(atPath: frozeFile)
            }
            if let since, let crash = newestCrash(after: Date(timeIntervalSince1970: since)) { problems.append(crash) }
            guard !problems.isEmpty else { return false }
            lastProblem = problems.joined(separator: "\n\n")
            return true
        }
        if look() { DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: found); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { if look() { found() } }
    }

    /// The newest Island crash report after a time, cut down to what explains it: the kind of crash,
    /// Swift's own message, and the crashed thread's calls.
    static func newestCrash(after: Date) -> String? {
        let dir = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/DiagnosticReports")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let newest = files
            .filter { $0.lastPathComponent.hasPrefix("Island-") && $0.pathExtension == "ips" }
            .compactMap { u -> (URL, Date)? in
                guard let m = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, m > after else { return nil }
                return (u, m)
            }
            .max { $0.1 < $1.1 }
        guard let (url, date) = newest, let text = try? String(contentsOf: url, encoding: .utf8),
              let split = text.firstIndex(of: "\n"),
              let body = try? JSONSerialization.jsonObject(with: Data(text[split...].utf8)) as? [String: Any] else { return nil }
        var out = ["Crashed at \(date.formatted(date: .numeric, time: .standard))"]
        if let e = body["exception"] as? [String: Any] {
            out.append("Exception: \(e["type"] as? String ?? "?") \(e["signal"] as? String ?? "") \(e["subtype"] as? String ?? "")")
        }
        if let t = body["termination"] as? [String: Any], let i = t["indicator"] as? String { out.append("Termination: \(i)") }
        if let asi = body["asi"] as? [String: Any] {
            for case let lines as [String] in asi.values { out.append(contentsOf: lines.prefix(3)) }
        }
        let images = (body["usedImages"] as? [[String: Any]] ?? []).map { $0["name"] as? String ?? "?" }
        if let n = body["faultingThread"] as? Int, let threads = body["threads"] as? [[String: Any]], n < threads.count,
           let frames = threads[n]["frames"] as? [[String: Any]] {
            out.append("Crashed thread:")
            for f in frames.prefix(15) {
                let i = f["imageIndex"] as? Int ?? -1
                let image = i >= 0 && i < images.count ? images[i] : "?"
                let symbol = f["symbol"] as? String ?? "0x" + String(f["imageOffset"] as? Int ?? 0, radix: 16)
                out.append("  \(image)  \(symbol)")
            }
        }
        return out.joined(separator: "\n")
    }

    /// This Mac's setup: what a fix needs to know, nothing personal (your home folder shows as ~).
    static func details() -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        func sysctl(_ name: String) -> String {
            var size = 0
            sysctlbyname(name, nil, &size, nil, 0)
            var buf = [CChar](repeating: 0, count: max(size, 1))
            sysctlbyname(name, &buf, &size, nil, 0)
            return String(cString: buf)
        }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let notch = NSScreen.screens.contains { $0.safeAreaInsets.top > 0 }
        var lines = [
            "Island: \(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))",
            "macOS: \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            "Mac: \(sysctl("hw.model")), \(sysctl("machdep.cpu.brand_string"))",
            "Screens: \(NSScreen.screens.count), \(notch ? "with a notch" : "no notch (drawn)")",
        ]
        let quitLog = NSHomeDirectory() + "/Library/Application Support/Island.noindex/quit.log"
        if let q = try? String(contentsOfFile: quitLog, encoding: .utf8) {
            lines.append("Last quits:\n" + q.split(separator: "\n").suffix(5).joined(separator: "\n"))
        }
        return lines.joined(separator: "\n").replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    /// The new-issue page, filled in. Kept under GitHub's address length limit (about 8,000
    /// characters once encoded): the crash part is cut shorter until it fits.
    static func url() -> URL {
        let full = (lastProblem ?? "").replacingOccurrences(of: NSHomeDirectory(), with: "~")
        var keep = full.count
        while true {
            let u = url(problem: keep < full.count ? String(full.prefix(keep)) + "\n…" : full)
            if u.absoluteString.count <= 7500 || keep == 0 { return u }
            keep = keep * 3 / 4
        }
    }

    private static func url(problem: String) -> URL {
        let body = """
        **What happened?**
        (What you were doing, what you saw, and what you expected.)

        **Details** (filled in by Island)
        ```
        \(details())\(problem.isEmpty ? "" : "\n\n" + problem)
        ```
        """
        var parts = URLComponents(string: "https://github.com/\(repo)/issues/new")!
        parts.queryItems = [URLQueryItem(name: "title", value: problem.isEmpty ? "Problem: " : "Island crashed or froze"),
                            URLQueryItem(name: "body", value: body)]
        // A "+" left as it is reads as a space on GitHub ("operator+", a build's "-changes" stays as is).
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url!
    }
}

enum Watchdog {
    private static let queue = DispatchQueue(label: "island.watchdog", qos: .utility)
    private static var timer: DispatchSourceTimer?
    private static var pingSent: UInt64?             // awake-time ns when the unanswered ping went out
    static let limit: UInt64 = 20_000_000_000

    static func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 2, repeating: 2, leeway: .seconds(1))
        t.setEventHandler(handler: tick)
        t.resume()
        timer = t
    }

    private static func tick() {
        let now = DispatchTime.now().uptimeNanoseconds   // stops while the Mac sleeps
        if let sent = pingSent {
            guard now - sent > limit else { return }
            let line = "\(Date()) main thread held up for \((now - sent) / 1_000_000_000) s: restarting\n"
            // For the next launch: "Island froze" and Report a problem (see ProblemReport). One line, replaced each time.
            try? "Froze: the main thread was held up for \((now - sent) / 1_000_000_000) s, so Island restarted itself."
                .write(toFile: ProblemReport.frozeFile, atomically: false, encoding: .utf8)
            // Only for testing: Island leaves no records behind otherwise (launchd restarts it either way).
            if UserDefaults.standard.bool(forKey: "debugLogs") {
            let url = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Island.noindex/watchdog.log")
            if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); h.closeFile() }
            else { try? line.write(to: url, atomically: true, encoding: .utf8) }
            }
            _exit(3)        // at once: a normal exit runs clean-up that could wait on the frozen thread
        }
        pingSent = now
        DispatchQueue.main.async { queue.async { pingSent = nil } }
    }
}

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

private let springy = Animation(TrimmedSpring(response: 0.42, damping: 0.78))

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

// MARK: - Views

struct IslandView: View {
    @ObservedObject var m: IslandModel
    let actions: IslandActions

    var body: some View {
        let state = m.state
        let size = m.size(for: state)
        // Closed: the notch's own curve. Open: ~30% of the height, between 14 and 30 pt — the
        // short clipboard & Siri bar gets soft 14 pt corners without turning into a pill.
        let radius: CGFloat = [.idle, .compact, .notice].contains(state) ? 10 : min(30, max(14, size.height * 0.3))

        ZStack(alignment: .top) {
            ZStack(alignment: .top) {
                UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius,
                                       style: .continuous)
                    .fill(Color.black)
                content(state)
                    // Its own width: the closing alert's words beside it are wider, and the song's wings
                    // spread out to that width, past the island's edges, until the alert was gone.
                    .frame(width: size.width, alignment: .top)
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
                    // The two open pages are one view (openPage): 📋 swaps only what's under the top row,
                    // instead of the whole island being thrown away and drawn again.
                    .id(state == .clipboard ? IslandState.expanded : state)
                // The alert's words in their own layer, kept while the alert closes: the island already
                // shows what comes next (state isn't .notice then), and drawn inside `content` they were
                // removed in one frame instead of fading. Here their 0.12 s fade runs as the island shrinks.
                // Keyed by the alert, so one being replaced keeps its view (still drawn) while it fades
                // out, and the new one fades in over it.
                if !m.expanded {
                    ForEach([m.noticeOut, m.notice].compactMap { $0 }, id: \.id) { x in
                        noticeView(x).opacity(x.id == m.noticeOut?.id && m.noticeOutFading ? 0 : 1).transition(.swapNotice)
                    }
                }
            }
            // Pinned to the top: content taller than the island (for a moment while it springs smaller)
            // is cut at the bottom, never centred, which moved the top row up and down.
            .frame(width: size.width, height: size.height, alignment: .top)
            // Trimmed to the island's own rounded shape, not a rectangle: a notice fading out as the island
            // closes is drawn as one black layer, and a rectangle let it square off the rounded corners.
            .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius, style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture {
                if state == .notice, m.liveNotice?.undoable == true { actions.undoPause() }   // "Paused" → play again
                else if state == .notice, m.liveNotice?.opensClipboard == true { actions.openClipboard() }
                else if state == .notice, let app = m.liveNotice?.opensApp { actions.openApp(app) }
                else if [.idle, .compact, .notice].contains(state) { actions.expand() }
            }

        }
        // A drawn notch would cover the top of a full-screen app: nothing shows until there's news.
        .opacity(m.drawnHidden ? 0 : 1)
        .animation(springy, value: state)
        .animation(springy, value: m.primary)      // download → music: both "compact", different widths
        .animation(springy, value: m.notice)
        .animation(springy, value: m.noticeClosing)
        .animation(springy, value: m.lifted)
        .animation(springy, value: m.showsSongPeek)
        .animation(springy, value: m.clips.count)
        .animation(springy, value: m.shownClips.count)     // typing in ⌥V's list
        .animation(springy, value: m.clipFiltering)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundColor(islandWhite)   // soft white: pure white glows on the mini-LED black
        .preferredColorScheme(.dark)
    }

    @ViewBuilder func content(_ state: IslandState) -> some View {
        switch state {
        case .idle: Color.clear
        case .compact: compact
        // Each notice has its own identity (in body): a new one replaces the old instead of SwiftUI
        // morphing the text (that morph rendered off-screen and took ~60 MB of graphics memory for a moment).
        case .notice: Color.clear                    // its words: the layer above (see body)
        case .expanded, .clipboard: openPage
        }
    }

    // MARK: Compact: left wing + notch gap + right wing

    @ViewBuilder var compact: some View {
        if m.showsSongPeek, let p = m.nowPlaying { songPeek(p) } else { compactActivity }
    }

    /// Hover peek: artwork + scrolling title left of the camera, artist + waveform right of it.
    func songPeek(_ p: NowPlaying) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 4) {
                compactArtwork(p)
                Marquee(text: p.title, font: wingNSFont, color: NSColor(white: islandWhiteLevel, alpha: 1),
                        width: m.hoverWing - 10 - 20 - 4)
            }
            .frame(width: m.hoverWing - 10, alignment: .leading)
            .padding(.leading, 10)
            Spacer(minLength: m.notchWidth)
            HStack(spacing: 7) {
                Marquee(text: p.artist, font: wingNSFont, color: .gray,
                        width: m.hoverWing - 10 - 20 - 7, alignRight: true, alwaysScroll: true, speed: 20)
                MusicBars(colors: m.barColors)
            }
            .frame(width: m.hoverWing - 10, alignment: .trailing)
            .padding(.trailing, 10)
        }
        .frame(height: m.notchHeight)
        .transition(.opacity)
    }

    var compactActivity: some View {
        HStack(spacing: 0) {
            compactLeft(m.primary).frame(width: m.activeWing - 8, alignment: .leading).padding(.leading, 8)
            Spacer(minLength: m.notchWidth)
            compactRight(m.primary).frame(width: m.activeWing - 8, alignment: .trailing).padding(.trailing, 8)
        }
        .frame(height: m.notchHeight)
        .id(activityKey)          // a different activity replaces this one; the same one just updates
        .transition(.swap)
    }

    /// Which activity the wings show: changes when another one takes over (copy → backup,
    /// download → music), not when the same one moves on (its %, the next song).
    var activityKey: String {
        switch m.primary {
        case .task: return "task-" + (m.task?.symbol ?? "")
        case .custom: return "custom-" + (m.custom?.title ?? "")
        case .download: return "download"
        case .music: return "music"
        case nil: return "none"
        }
    }

    @ViewBuilder func compactLeft(_ a: Activity?) -> some View {
        switch a {
        case .music: if let p = m.nowPlaying { compactArtwork(p) } else { artworkView(size: m.compactArt, corner: m.compactArt / 4) }
        case .download:
            ProgressRing(fraction: m.download?.fraction, symbol: "arrow.down", tint: downloadTint,
                         icon: m.download?.appIcon)
        case .custom:
            if let c = m.custom { ProgressRing(fraction: c.fraction, symbol: c.symbol, tint: .cyan) }
        case .task:
            if let t = m.task { ProgressRing(fraction: t.fraction, symbol: t.symbol, tint: Color(nsColor: t.tint)) }
        case nil: EmptyView()
        }
    }

    @ViewBuilder func compactRight(_ a: Activity?) -> some View {
        switch a {
        case .music: MusicBars(colors: m.barColors)
        case .download:
            // The ring already shows the %, so beside the notch show how much has downloaded.
            if let d = m.download { compactValue(sizeText(d.bytes),
                                                  tint: downloadTint) }
        case .custom:
            if let c = m.custom { compactValue(customValue(c), tint: .cyan) }
        case .task:
            if let t = m.task { compactValue(t.value, tint: Color(nsColor: t.tint)) }
        case nil: EmptyView()
        }
    }

    /// Downloads use the browser's colour when known, else blue.
    var downloadTint: Color { m.download?.appTint.map { Color(nsColor: $0) } ?? .blue }

    func compactValue(_ text: String, tint: Color) -> some View {
        Text(text).font(wingValueFont).foregroundColor(tint)
            .lineLimit(1).minimumScaleFactor(0.7)
    }

    /// Open island: how much has downloaded, and of how much when known ("23.4 MB / 100 MB").
    func downloadSize(_ d: DownloadInfo) -> String {
        let done = sizeText(d.bytes)
        guard let t = d.total, t > 0 else { return done }
        return "\(done) / \(sizeText(t))"
    }

    func customValue(_ c: CustomActivity) -> String {
        if let f = c.fraction { return "\(Int((f * 100).rounded()))%" }
        return c.detail
    }

    // MARK: Activity rows (open island)

    @ViewBuilder var activityRows: some View {
        // An alert (charging, low battery…) that arrives while the island is open: a row of its own,
        // since the open island covers the spot beside the notch where it would otherwise show.
        if let n = m.liveNotice { noticeRow(n).id(n.id) }     // own identity: no text morph (memory)
        if let c = m.custom {
            activityRow(symbol: c.symbol, tint: .cyan, title: c.title, fraction: c.fraction,
                        value: customValue(c), fractionKnown: c.fraction != nil)
        }
        if let t = m.task {
            activityRow(symbol: t.symbol, tint: Color(nsColor: t.tint), title: t.title, fraction: t.fraction,
                        value: t.value, fractionKnown: t.fraction != nil)
                .id(t.symbol).transition(.swap)        // a copy row and a backup row don't morph
        }
        if let d = m.download {
            activityRow(symbol: "arrow.down", tint: downloadTint,
                        title: d.count > 1 ? "\(d.name) +\(d.count - 1) more" : d.name,
                        fraction: d.fraction, value: downloadSize(d), fractionKnown: d.fraction != nil,
                        icon: d.appIcon)
        }
    }

    func noticeRow(_ n: Notice) -> some View {
        HStack(spacing: 10) {
            Group {
                if let icon = n.leadingIcon {
                    Image(nsImage: icon).resizable().interpolation(.high).frame(width: 18, height: 18).iconEdge()
                } else {
                    Image(systemName: n.symbol).font(.system(size: 14, weight: .semibold)).foregroundColor(n.tint)
                }
            }
            .frame(width: 26, height: 26)
            Text(n.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 6)
            HStack(spacing: 4) {
                Text(n.trailing).font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundColor(n.trailingTint).lineLimit(1)
                if let icon = n.trailingIcon {
                    Image(nsImage: icon).resizable().interpolation(.high).frame(width: 16, height: 16)
                        .iconEdge()
                }
            }
        }
        .frame(height: 26)
        .contentShape(Rectangle())
        .onTapGesture {
            if n.undoable { actions.undoPause() }
            else if let app = n.opensApp { actions.openApp(app) }   // "Claude · Done" → the app it ran in
        }
        .transition(.swap)
    }

    func activityRow(symbol: String, tint: Color, title: String, fraction: Double?, value: String,
                     fractionKnown: Bool, icon: NSImage? = nil) -> some View {
        HStack(spacing: 10) {
            ProgressRing(fraction: fraction, symbol: symbol, tint: tint, icon: icon)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 6)
                    Text(value).font(.system(size: 11).monospacedDigit()).foregroundColor(.gray)
                }
                if fractionKnown { ProgressBar(fraction: fraction ?? 0, tint: icon == nil ? .white : tint).frame(height: 3) }
            }
        }
        .frame(height: 26)
    }

    // MARK: Notice

    /// Alerts live in the closed island, iPhone-style: icon + label left of the camera,
    /// value (battery %) right of it. The island just widens for a few seconds.
    func noticeView(_ n: Notice) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                // Every icon sits in the same 22 pt box, so every label starts at the same place.
                if let icon = n.leadingIcon {      // mirrors the app icon on the right side
                    Image(nsImage: icon).resizable().interpolation(.high).frame(width: 16, height: 16)
                        .iconEdge()
                        .frame(width: 22)
                } else {
                    // Battery symbols are twice as wide as the others: a size smaller fits them in the box.
                    Image(systemName: n.symbol)
                        .font(.system(size: n.symbol.hasPrefix("battery") ? 10.5 : 13, weight: .semibold))
                        .foregroundColor(n.tint)
                        .frame(width: 22)
                }
                if n.scrollsLong {
                    ScrollingName(text: n.title, font: wingFont, room: m.noticeWing - 9 - 22 - 6, medium: false,
                                  start: m.noticeShownAt)
                } else {
                    Text(n.title).font(wingFont).lineLimit(1).truncationMode(.tail)
                }
            }
            .frame(width: m.noticeWing - 9, alignment: .leading)
            .padding(.leading, 9)                // + the box's 3 pt = the same 12 pt edge as the right side
            .offset(x: m.noticeShown || m.noticeClosing || m.reduceMotion ? 0 : -14)   // closing (or Reduce Motion): fades where it is
            .opacity(m.noticeShown && !m.noticeClosing ? 1 : 0)
            Spacer(minLength: m.notchWidth)
            // Mirrors the left side: text, then the app icon at the outer edge (like the symbol on the
            // left). App icons carry ~10% transparent margin, so 16 pt reads as the 13 pt symbol's size;
            // the negative padding takes that margin back so the edge gaps match.
            HStack(spacing: 4) {
                let preview = n.opensClipboard && !n.trailingIsApp
                if let level = n.level {
                    LevelBar(level: level).frame(width: 64, height: 5)
                } else if n.scrollsLong && !n.trailingIsApp && !preview && n.trailingIcon == nil {
                    ScrollingName(text: n.trailing, font: wingValueFont, color: n.trailingTint, room: m.noticeWing - 12, medium: true,
                                  start: m.noticeShownAt)
                } else {
                    Text(n.trailing).font(n.trailingIsApp ? wingFont : preview ? .system(size: wingPreviewSize) : wingValueFont)
                        .foregroundColor(n.trailingIsApp ? islandWhite : n.trailingTint).lineLimit(1).truncationMode(.tail)
                }
                if let icon = n.trailingIcon {
                    Image(nsImage: icon).resizable().interpolation(.high).frame(width: 16, height: 16)
                        .iconEdge()
                        .padding(.trailing, -1)
                }
            }
            .frame(width: m.noticeWing - 12, alignment: .trailing)
            .padding(.trailing, 12)
            .offset(x: m.noticeShown || m.noticeClosing || m.reduceMotion ? 0 : 14)   // closing (or Reduce Motion): fades where it is
            .opacity(m.noticeShown && !m.noticeClosing ? 1 : 0)
        }
        .frame(height: m.notchHeight)
        .animation(Animation(TrimmedSpring(response: 0.45, damping: 0.82)), value: m.noticeShown)
        // Fades quicker than the island closes (0.12 s, easing out), so the text is gone before the
        // closing edges reach it instead of being cut through by them.
        .animation(.easeOut(duration: 0.12), value: m.noticeClosing)
    }

    // MARK: Expanded

    /// The open island, both pages: one top row (Siri, ⚙︎, the ring or 🗑, 📋) and the alert and
    /// activity rows under it stay where they are when 📋 switches pages; only the song or the list
    /// changes (the old one out, then the new one in).
    var openPage: some View {
        VStack(spacing: 0) {
            topRow
            // An alert, your activity or a download: on both pages, in the same place.
            VStack(spacing: 4) { activityRows }
                .padding(.top, m.activityRowCount > 0 ? 4 : 0)
            ZStack(alignment: .top) {
                // .swap: the old page is gone (0.08 s) before the new one fades in, so the song and the
                // list are never drawn over each other.
                if m.showingClipboard { clipboard.transition(.swap) }
                else { expanded.transition(.swap) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
    }

    /// The player page's own part: the music, 4 pt under the rows above it. No song: nothing, so the
    /// page is exactly the top row's height.
    @ViewBuilder var expanded: some View {
        if m.showMusic, m.nowPlaying != nil { music.padding(.top, 4) }
    }

    /// Closed island: the artwork with the song's progress running round it, in the same style as the
    /// open island's bar (artwork colour into white, glow, the sweep), drawn just outside the artwork
    /// so the artwork itself stays where it was.
    @ViewBuilder func compactArtwork(_ p: NowPlaying) -> some View {
        let art = m.compactArt
        if !m.songRing { artworkView(size: art, corner: art / 4) } else {
        artworkView(size: art, corner: art / 4)
            .overlay(SongRing(fraction: p.duration > 0 ? p.livePosition(at: Date()) / p.duration : 0,
                              tint: m.artColor, playing: p.isPlaying && !p.loading, duration: p.duration)
                .frame(width: art + 6, height: art + 6).allowsHitTesting(false))
        }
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
            let pos = p.livePosition(at: Date())
            // iPhone layout: artwork + title on top, progress below, ⏮ ⏯ ⏭ centred and the output
            // button at the right end of that row.
            VStack(spacing: 5) {
                HStack(spacing: 11) {
                    artworkView(size: 36, corner: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Text(p.artist).font(.system(size: 11)).foregroundColor(.gray).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if p.isPlaying { MusicBars(colors: m.barColors) }   // live waveform, like iPhone
                }
                // elapsed · bar · total length on one line, bar shorter than the panel.
                HStack(spacing: 10) {
                    // While dragging, the elapsed time follows the pointer (like iPhone).
                    ElapsedLabel(song: p, scrub: m.scrubSeconds).frame(width: 38, height: 14)
                    SongProgress(fraction: p.duration > 0 ? pos / p.duration : 0,
                                 tint: Color(nsColor: m.artColor), playing: p.isPlaying && !p.loading, duration: p.duration,
                                 onSeek: { f in m.scrubSeconds = nil; actions.seek(f) },
                                 onScrub: { f in
                                     let s = f.map { Int(($0 * p.duration).rounded(.down)) }
                                     if m.scrubSeconds != s { m.scrubSeconds = s }    // only when the second changes
                                 })
                    Text(timeText(p.duration)).padding(.trailing, -1.5)               // digits' side bearing
                        .frame(width: 38, alignment: .trailing)                        // total; on the right edge
                }
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundColor(.white.opacity(0.78))
                .padding(.vertical, 0)
                HStack(spacing: 0) {
                    // Left: the music app's own icon (Spotify / Apple Music); click to bring it to the
                    // front for everything the island doesn't do (playlists, likes, lyrics, queue).
                    // Mirrors the output button on the right, so ⏮ ⏯ ⏭ stay exactly centred.
                    Button(action: { actions.openPlayer() }) {
                        Image(nsImage: playerIcon(p.app)).resizable().interpolation(.high)
                            .frame(width: 18, height: 18)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressFade())
                    .help("Open \(p.app)")
                    // Its tile starts level with the artwork and the elapsed time above (an icon's own
                    // transparent margin taken off); 2 pt further left showed with a bright tile (Tunes).
                    .padding(.leading, -5.5)
                    .frame(width: 38, alignment: .leading)
                    Spacer()
                    // Ambient: the same colour as the progress bar (the artwork's, mixed with white so
                    // they stay crisp) and its soft glow; changes with each song.
                    HStack(spacing: 28) {
                        IconButton(symbol: "backward.fill", size: 15) { actions.previous() }
                        IconButton(symbol: p.isPlaying ? "pause.fill" : "play.fill", size: 20) { actions.playPause() }
                        IconButton(symbol: "forward.fill", size: 15) { actions.next() }
                    }
                    .foregroundColor(Color(nsColor: ambientControlColor(m.artColor)))
                    .shadow(color: Color(nsColor: m.artColor).opacity(0.3), radius: 3)
                    .animation(.easeInOut(duration: 0.6), value: m.artColor)
                    Spacer()
                    // Right: where the sound is playing (AirPods, speakers…); click to switch
                    IconButton(symbol: outputSymbol(name: m.outputName, kind: m.outputKind), size: 14) {
                        actions.chooseOutput()
                    }
                    .foregroundColor(.gray)
                    .help(m.outputName)
                    .padding(.trailing, -4)
                    .frame(width: 38, alignment: .trailing)               // on the right edge
                }
            }
        } else {
            HStack(spacing: 11) {
                artworkView(size: 36, corner: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Not Playing").font(.system(size: 13, weight: .semibold))
                    Text("Spotify or Apple Music").font(.system(size: 11)).foregroundColor(.gray)
                }
                Spacer()
            }
        }
    }

    /// Top band beside the notch: Siri and Settings on the left, a connected device's icon and battery
    /// (shown, not a button) and the clipboard on the right.
    /// Every row shares the same left edge (the artwork's) and right edge (the bars').
    /// Icon buttons have 5 pt of tap area around the glyph; the -5 puts the glyph on the edge.
    var topRow: some View {
        HStack {
            HStack(spacing: 2) {                // 8 pt between the two tiles, as between the ring and 📋
                SiriButton(size: 14) { actions.openSiri() }  // the Siri app's icon, as big as Settings' beside it
                SettingsButton(size: 14) { actions.openSettings() }   // Island's settings window
            }
            .padding(.leading, -5)               // the tiles 14 pt from the edge, as 📋 is on the right
            Spacer()
            HStack(spacing: 2) {
                // Beside the notch there's room for two: the battery ring, or 🗑 on a clipboard page with copies
                // (a third would sit under the notch, out of sight). The ring stays on the music page.
                let showClear = m.showingClipboard && !m.clips.isEmpty
                if !showClear, m.showDevices, let d = m.devices.first(where: { $0.name == m.ringName }) ?? m.devices.first {
                    DeviceRing(device: d, all: m.devices, showCase: m.showingCase)   // AirPods first (see ringOrder)
                }
                if showClear {
                    // Clear History, beside 📋 on the clipboard page. Two clicks: the first turns it red.
                    // Same size and colour as 📋 beside it; red once it's asking.
                    IconButton(symbol: m.confirmClear ? "trash.fill" : "trash", size: 15) { actions.clearClips() }
                        .foregroundColor(m.confirmClear ? .red : islandWhite)
                        .help(m.confirmClear ? "Click again to clear every copy, pinned ones too" : "Clear History")
                        .transition(.opacity)
                }
                IconButton(symbol: m.showingClipboard ? "doc.on.clipboard.fill" : "doc.on.clipboard", size: 15) {
                    actions.toggleClipboard()
                }
                .help(m.showingClipboard ? "Back to music" : "Clipboard history")
            }
            .padding(.trailing, -7)          // 📋's glyph is narrower than its box: 14 pt from the edge, as Siri is on the left
        }
        .frame(height: m.notchHeight)                     // centred like the menu bar's own items
    }

    // MARK: Clipboard history

    /// The clipboard page's own part: what's typed (⌥V), then the list.
    var clipboard: some View {
        VStack(spacing: 0) {
            if m.clipFiltering, let typed = m.clipFilter {
                // What's been typed in ⌥V's list (Esc clears it).
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium)).foregroundColor(.gray)
                    Text(typed).font(.system(size: 12)).lineLimit(1).truncationMode(.head)
                    Spacer(minLength: 0)
                }
                .frame(height: m.clipFilterHeight)
                // Gone at once on Esc: fading, it would sit over the rows sliding up into its place.
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
            let shown = m.shownClips
            let picked = m.hoverClip == nil ? m.pickedClip : nil      // the pointer's row wins over ↑↓'s
            let match = m.clipFiltering ? m.clipFilter : nil
            if shown.isEmpty {
                Text(m.clips.isEmpty ? "Nothing copied yet" : "No match").font(.system(size: 12)).foregroundColor(.gray)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: 34)
            } else {
                // Three rows show; the rest scroll (newest at the top).
                ScrollViewReader { scroller in
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        ForEach(shown) { c in
                            ClipRow(item: c, now: m.now, hover: m.hoverClip == c.id,
                                    picked: picked == c.id,
                                    match: match, matchAt: m.matchAt[c.id],
                                    onDelete: { actions.deleteClip(c) },
                                    onPin: { actions.pinClip(c) },
                                    onOpen: { actions.openClip(c) },
                                    onCopyText: c.kind == .image && UserDefaults.standard.bool(forKey: "clipCopyText")
                                        ? { actions.copyText(c) } : nil)
                                .contentShape(Rectangle())
                                // Typing in ⌥V's list: rows come and go at once (fading, the old ones would sit over
                                // the ones sliding into their place). Otherwise a new copy or a removed row fades.
                                .transition(m.clipFilter != nil ? .identity : .opacity)
                                .onTapGesture {
                                    // the end of a drag, not a click
                                    if m.clipDragging || Date().timeIntervalSince(m.clipDragEndedAt) < 0.4 { return }
                                    actions.copyClip(c)
                                }
                                // Drag it into Mail, Finder, Messages… Started with macOS's own drag system,
                                // which tells Island afterwards whether the app accepted it.
                                .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { _ in
                                    if !m.clipDragging { m.clipDragging = true; actions.dragClip(c) }
                                })
                        }
                    }
                    // Typing: rows take their new places at once (sliding, one would cross a row appearing).
                    .animation(nil, value: m.clipFilter)
                }
                // Rows reach 6 pt past the text on each side for their highlight; the scroll area
                // must include that or it clips the highlight's edges.
                .padding(.horizontal, -6)
                .frame(height: CGFloat(min(shown.count, m.clipVisible)) * m.clipRowHeight)
                // Typing in ⌥V's list: rows coming and going would flash the scroller (↑↓ keep the picked row in view).
                .scrollIndicators(m.clipFilter != nil ? .never : .automatic)
                // ↑↓ in ⌥V's list: the picked row scrolls into view.
                .onChange(of: m.pickedClip) { _, id in
                    if let id { scroller.scrollTo(id) }
                }
                // The lit row comes from the pointer's spot + the scroll offset (see relightClip),
                // so it follows scrolling instead of going dark until the pointer leaves the row.
                .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y + $0.contentInsets.top }) { _, y in
                    m.clipScrollY = y
                }
                // The pointer itself is followed by AppDelegate.trackPointer (SwiftUI's own hover
                // misses a pointer that was already on a row when the island started taking it).
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { f in m.clipListFrame = f }
                }
            }
        }
    }
}

/// One clipboard item: a small picture or symbol, one line of text, and how long ago it was copied.
/// The row lights up under the pointer; clicking copies it again.
struct ClipRow: View {
    let item: ClipItem
    let now: Date
    let hover: Bool
    /// Picked with ↑↓ in ⌥V's list: lit like a hovered row, without its buttons.
    var picked = false
    /// What's typed in ⌥V's list: marked where it is in the row's text.
    var match: String? = nil
    /// Where it is in the copy's text (UTF-16 offset), from the filter.
    var matchAt: Int? = nil
    var onDelete: () -> Void = {}
    var onPin: () -> Void = {}
    var onOpen: () -> Void = {}
    var onCopyText: (() -> Void)? = nil      // pictures, with Settings → Copy text from pictures on
    /// The picture under the pointer while dragging: just the icon and text (no time, no buttons).
    var dragging = false

    var body: some View {
        HStack(spacing: 10) {
            // Dragging: only what's being dragged — no text/link symbol, no app badge. A picture,
            // file or colour still shows itself, since that is the thing being dragged.
            if !dragging || item.color != nil || item.image != nil {
            ZStack(alignment: .bottomTrailing) {
            Group {
                if let c = item.color {
                    Image(nsImage: ClipSense.swatch(c)).resizable().frame(width: 22, height: 22)
                } else if item.kind == .files, let icon = item.image {
                    Image(nsImage: icon).resizable().frame(width: 22, height: 22)
                } else if let img = item.image {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                        .frame(width: 22, height: 22).clipShape(RoundedRectangle(cornerRadius: 4))
                } else {
                    Image(systemName: item.kind == .link ? "link" : "text.alignleft")
                        .font(.system(size: 12, weight: .medium)).foregroundColor(.gray)
                        .frame(width: 22, height: 22)
                }
            }
                // The app it was copied from, as a small badge on the corner.
                if !dragging, let icon = item.sourceIcon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                        .frame(width: 12, height: 12)
                        .iconEdge()
                        .offset(x: 4, y: 3)
                        .help(item.source ?? "")
                }
            }
            }
            shownText.font(.system(size: 12)).lineLimit(1).truncationMode(.tail)
            if !dragging {
                Spacer(minLength: 6)      // the text takes all the room the time / buttons don't need
                trailing
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(hover || picked ? 0.12 : 0)))
        .frame(height: 34)
    }

    private var trailing: some View {
        HStack(spacing: 0) {
            // Under the pointer the time turns into buttons: pin, open (links and files), remove.
            ZStack(alignment: .trailing) {
                HStack(spacing: 3) {
                    if item.pinned { Image(systemName: "pin.fill").font(.system(size: 9)).foregroundColor(.orange) }
                    Text(ago).font(.system(size: 11).monospacedDigit()).foregroundColor(.gray)
                }
                .opacity(hover ? 0 : 1)
                if hover {
                    HStack(spacing: 0) {
                        IconButton(symbol: item.pinned ? "pin.slash" : "pin", size: 12, action: onPin)
                            .foregroundColor(item.pinned ? .orange : .gray)
                            .help(item.pinned ? "Unpin" : "Pin to the top")
                        if let onCopyText {
                            IconButton(symbol: "text.viewfinder", size: 12, action: onCopyText)
                                .foregroundColor(.gray)
                                .help("Copy the text in this picture")
                        }
                        if item.canOpen {
                            IconButton(symbol: "arrow.up.forward.square", size: 12, action: onOpen)
                                .foregroundColor(.gray)
                                .help(item.kind == .link ? "Open link" : "Show in Finder")   // files and saved screenshots
                        }
                        IconButton(symbol: "xmark.circle.fill", size: 13, action: onDelete)
                            .foregroundColor(.gray)
                            .help("Remove from clipboard history")
                    }
                    .padding(.trailing, -5)
                }
            }
            .frame(minWidth: 30, alignment: .trailing)
        }
    }

    /// The row's text, with what's typed marked wherever it is: bright and semibold, the rest grey (as Spotlight does). A copy
    /// whose match is on a later line shows that line; a match far along a line shows from just before it.
    private var shownText: Text {
        guard let m = match?.trimmingCharacters(in: .whitespaces), !m.isEmpty else { return Text(label) }
        let opts: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        var line = Substring(label)
        if line.range(of: m, options: opts) == nil, let off = matchAt, off <= item.text.utf16.count,
           // (only where a letter starts: an offset inside an emoji or accent isn't a place to cut)
           let i = item.text.utf16.index(item.text.utf16.startIndex, offsetBy: off).samePosition(in: item.text) {
            // Not on the first line: a piece of the line it's on, from up to 30 letters before it.
            let t = item.text
            var from = i, to = i, n = 0
            while from > t.startIndex, n < 30 { let p = t.index(before: from); if t[p].isNewline { break }; from = p; n += 1 }
            n = 0
            while to < t.endIndex, n < 300, !t[to].isNewline { to = t.index(after: to); n += 1 }
            line = t[from..<to]
            while let c = line.first, c.isWhitespace { line = line.dropFirst() }
        }
        if let r = line.range(of: m, options: opts), line.distance(from: line.startIndex, to: r.lowerBound) > 20 {
            var start = line.index(r.lowerBound, offsetBy: -10)
            // from a whole word: the first one after a space in those 10 letters (if there is one)
            if let space = line[start..<r.lowerBound].firstIndex(where: \.isWhitespace) { start = line.index(after: space) }
            line = Substring("…" + line[start...].prefix(200).trimmingCharacters(in: .whitespaces))
        }
        var text = AttributedString(String(line.prefix(200)).trimmingCharacters(in: .whitespacesAndNewlines))
        text.foregroundColor = .gray                // the rest steps back, as in Spotlight
        var from = text.startIndex                  // every place it's found, as Find does
        while let r = text[from...].range(of: m, options: opts), !r.isEmpty {
            text[r].font = .system(size: 12, weight: .semibold)
            text[r].foregroundColor = islandWhite
            from = r.upperBound
        }
        return Text(text)
    }

    private var label: String {
        switch item.kind {
        case .image: return item.file == nil ? "Image" : item.shotScreen.map { "Screenshot · \($0)" } ?? "Screenshot"
        case .files:
            let names = item.text.split(separator: "\n").map { URL(fileURLWithPath: String($0)).lastPathComponent }
            return names.count > 1 ? "\(names[0]) + \(names.count - 1) more" : (names.first ?? "File")
        default:
            if let mask = item.mask { return mask }        // a card or IBAN: never shown in full
            // First line that has something on it, spaces squeezed. Read line by line (the row is redrawn
            // every second while open; splitting a big copy into all its lines each time would cost).
            var rest = item.text[...]
            while !rest.isEmpty {
                let end = rest.firstIndex(where: \.isNewline) ?? rest.endIndex
                let line = rest[..<end]
                if line.contains(where: { !$0.isWhitespace }) { return String(line.prefix(200)).trimmingCharacters(in: .whitespaces) }
                rest = end == rest.endIndex ? "" : rest[rest.index(after: end)...]
            }
            return ""
        }
    }

    private var ago: String {
        let s = max(0, Int(now.timeIntervalSince(item.date)))
        if s < 60 { return "now" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86400 { return "\(s / 3600)h" }
        return "\(s / 86400)d"
    }
}

/// A name too long for its wing, shown whole, the way Apple Music scrolls a long song title: it rests
/// on its start while the alert slides in and you read it, glides left until a copy that follows
/// a gap behind it is back in the same place, then rests on its start again. So it always begins and
/// ends on a readable name, never on a cut-off piece. The right edge fades where more text is hidden;
/// the left edge fades only while it moves. A name that fits just sits still.
struct ScrollingName: View {
    let text: String
    let font: Font
    var color: Color? = nil
    let room: CGFloat
    let medium: Bool
    let start: Date                       // when the alert slid in

    static let speed: CGFloat = 35        // pt a second
    static let wait: Double = 1.2         // rests on its start first (the alert slides in, you read the start)
    static let gap: CGFloat = 28          // between the name and the copy that follows it
    static let rest: Double = 1.5         // on its start again before the alert goes

    var body: some View {
        let width = wingTextWidth(text, medium: medium)
        if ceil(width) + 1 <= room {
            Text(text).font(font).foregroundColor(color ?? islandWhite).lineLimit(1)
        } else {
            // Each copy sits in a slot of a fixed width, so one slot and one gap is exactly where the copy
            // lands: it ends where the name began and rests without a jump.
            let slot = ceil(width) + 2
            let travel = slot + Self.gap
            let duration = Double(travel / Self.speed)
            let fade = min(10, room / 6) / room
            // A box exactly the wing's room (one line high); Core Animation slides the name and its
            // copy inside it, timed from when the alert slid in. (A SwiftUI TimelineView redrew the
            // whole island every frame: ~10% CPU and dropped frames while a name scrolled.)
            Text(text).font(font).lineLimit(1).hidden()
                .frame(width: room, alignment: .leading)
                .overlay {
                    ScrollingStrip(look: "\(text)|\(String(describing: color))", picture: { Text(text).font(font).foregroundColor(color ?? islandWhite)
                                                             .lineLimit(1).fixedSize() },
                                   slot: slot, travel: travel, duration: duration, fade: fade, start: start)
                }
        }
    }

    /// How long an alert with this name must stay up: until it has scrolled round once, then 1.5 s
    /// resting on its start. 0 for a name that fits.
    static func neededTime(_ text: String, room: CGFloat, medium: Bool) -> Double {
        let width = wingTextWidth(text, medium: medium)
        return ceil(width) + 1 > room ? 0.05 + wait + Double((ceil(width) + 2 + gap) / speed) + rest : 0
    }
}

/// The moving part of a ScrollingName, all Core Animation: rests on the name's start for `wait`,
/// glides one slot + gap to the left (gentle start and stop), and the copy lands where the name began.
/// The left edge fades only while it moves. Nothing is redrawn while it runs.
struct ScrollingStrip<Picture: View>: NSViewRepresentable {
    let look: String                      // the name and its colour: a new one is drawn when it changes
    /// The name as SwiftUI draws it (CATextLayer draws text ~20% thinner), turned into a picture once.
    @ViewBuilder let picture: () -> Picture
    let slot: CGFloat
    let travel: CGFloat
    let duration: Double
    let fade: CGFloat
    let start: Date

    final class Coordinator { var key = "" }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        v.wantsLayer = true
        v.layer?.masksToBounds = true
        let strip = CALayer()
        for _ in 0..<2 {
            let t = CALayer()
            t.contentsGravity = .topLeft          // drawn from the top, as Text sits in the same box
            strip.addSublayer(t)
        }
        v.layer?.addSublayer(strip)
        let mask = CAGradientLayer()
        mask.startPoint = CGPoint(x: 0, y: 0.5)
        mask.endPoint = CGPoint(x: 1, y: 0.5)
        v.layer?.mask = mask
        return v
    }

    func updateNSView(_ v: NSView, context: Context) {
        DispatchQueue.main.async { configure(v, context.coordinator) }   // after SwiftUI has sized the view
    }

    private func configure(_ v: NSView, _ c: Coordinator) {
        guard let root = v.layer, let strip = root.sublayers?.first,
              let first = strip.sublayers?.first, let copy = strip.sublayers?.last,
              let mask = root.mask as? CAGradientLayer else { return }
        let b = v.bounds
        let key = "\(look)|\(slot)|\(b.width)x\(b.height)|\(start.timeIntervalSinceReferenceDate)"
        guard b.width > 0, key != c.key else { return }
        c.key = key

        let scale = v.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let renderer = ImageRenderer(content: picture())
        renderer.scale = scale
        let image = renderer.cgImage
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        strip.removeAllAnimations(); mask.removeAllAnimations()
        for layer in [first, copy] { layer.contents = image; layer.contentsScale = scale }
        first.frame = CGRect(x: 0, y: 0, width: slot, height: b.height)
        copy.frame = CGRect(x: travel, y: 0, width: slot, height: b.height)
        strip.frame = CGRect(x: 0, y: 0, width: travel + slot, height: b.height)
        mask.frame = b
        let solid = NSColor.black.cgColor
        mask.locations = [0, NSNumber(value: Double(fade)), NSNumber(value: Double(1 - fade)), 1]
        mask.colors = [solid, solid, solid, NSColor.clear.cgColor]
        CATransaction.commit()

        // Starts `wait` after the alert slid in (already under way if the view was made late).
        let begin = root.convertTime(CACurrentMediaTime(), from: nil)
            + start.addingTimeInterval(ScrollingName.wait).timeIntervalSinceNow
        let move = CABasicAnimation(keyPath: "transform.translation.x")
        move.fromValue = 0
        move.toValue = -travel
        move.timingFunction = CAMediaTimingFunction(controlPoints: 0.37, 0, 0.63, 1)   // (1 - cos πt) / 2
        move.duration = duration
        move.beginTime = begin
        move.fillMode = .both
        move.isRemovedOnCompletion = false
        strip.add(move, forKey: "scroll")

        // The left edge fades in over the first 1/12 of the glide and back out over the last 1/12.
        let edge = CAKeyframeAnimation(keyPath: "colors")
        let soft = NSColor.clear.cgColor
        edge.values = [[solid, solid, solid, soft], [soft, solid, solid, soft],
                       [soft, solid, solid, soft], [solid, solid, solid, soft]]
        edge.keyTimes = [0, NSNumber(value: 1.0 / 12), NSNumber(value: 11.0 / 12), 1]
        edge.duration = duration
        edge.beginTime = begin
        edge.fillMode = .both
        edge.isRemovedOnCompletion = false
        mask.add(edge, forKey: "edge")
    }
}

/// Keyboard backlight level in the right wing: a slim white bar on a faint track, like the
/// level bar in macOS's own brightness HUD. It glides to each new level as you press the keys.
struct LevelBar: View {
    var level: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.22))
                Capsule().fill(islandWhite).frame(width: max(0, min(1, level)) * g.size.width)
            }
        }
        .animation(.easeOut(duration: 0.15), value: level)
    }
}

extension AnyTransition {
    /// One thing replacing another on the same spot (a notice by the next notice, a copy ring by a
    /// backup ring): the old one is gone in 0.08 s before the new one fades in, so the two never
    /// overlap and look like one text morphing into the other.
    static var swap: AnyTransition {
        .asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.18).delay(0.08)),
                    removal: .opacity.animation(.easeOut(duration: 0.08)))
    }
    /// The same for notices in the wings, whose label and value slide in by themselves.
    /// One alert taking another's place fades in over it (the old one fades out on its own layer,
    /// noticeOut). A first alert slides in by itself, its words starting hidden.
    static var swapNotice: AnyTransition {
        .asymmetric(insertion: .opacity.animation(.easeInOut(duration: 0.22)), removal: .opacity.animation(.easeOut(duration: 0.08)))
    }
}

extension View {
    /// A faint light rim that follows an app icon's own outline, so dark icons (TextEdit, Terminal,
    /// Notes… with the Dark icon style) don't vanish into the island's black. Also 1 pt lower: macOS
    /// icons keep room for a shadow under their tile, which otherwise sits ~1.25 pt above the text's centre.
    func iconEdge() -> some View { shadow(color: .white.opacity(0.5), radius: 0.7).offset(y: 1) }
}

/// Small circular progress ring with a symbol inside (a short static arc when progress is unknown).
struct ProgressRing: View {
    let fraction: Double?
    let symbol: String
    let tint: Color
    var icon: NSImage? = nil     // app icon in the middle (e.g. the downloading browser)
    var body: some View {
        ZStack {
            Circle().stroke(tint.opacity(0.25), lineWidth: 2.2)
            if let f = fraction {
                RingFill(fraction: max(0.02, min(f, 1)), color: NSColor(tint))   // eased by Core Animation
            } else {
                // % unknown: a quarter arc spinning about once a second (Core Animation: no redraws).
                SpinningArc(color: NSColor(tint))
            }
            if let icon {
                Image(nsImage: icon).resizable().interpolation(.high).frame(width: 13, height: 13)
            } else {
                Image(systemName: symbol).font(.system(size: 8, weight: .bold)).foregroundColor(tint)
            }
        }
        .frame(width: 18, height: 18)
    }
}

/// The filled part of a progress ring; Core Animation eases it to each new value (no redraws).
struct RingFill: NSViewRepresentable {
    let fraction: Double
    let color: NSColor
    func makeNSView(context: Context) -> NSView {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
        v.wantsLayer = true
        let ring = CAShapeLayer()
        ring.frame = v.bounds
        // Start at 12 o'clock, clockwise (the view's layer is flipped vs. SwiftUI's).
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: 9, y: 9), radius: 7.9, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        ring.path = path
        ring.fillColor = nil; ring.lineWidth = 2.2; ring.lineCap = .round
        ring.strokeEnd = 0
        v.layer?.addSublayer(ring)
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {
        guard let ring = v.layer?.sublayers?.first as? CAShapeLayer else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.3)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        ring.strokeColor = color.cgColor
        ring.strokeEnd = CGFloat(fraction)
        CATransaction.commit()
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? { CGSize(width: 18, height: 18) }
}

/// A quarter arc that spins once a second, drawn and turned by Core Animation.
struct SpinningArc: NSViewRepresentable {
    let color: NSColor
    func makeNSView(context: Context) -> NSView {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 18, height: 18))
        v.wantsLayer = true
        let arc = CAShapeLayer()
        arc.frame = v.bounds
        arc.path = CGPath(ellipseIn: v.bounds.insetBy(dx: 1.1, dy: 1.1), transform: nil)
        arc.fillColor = nil; arc.lineWidth = 2.2; arc.lineCap = .round
        arc.strokeStart = 0; arc.strokeEnd = 0.25
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        spin.fromValue = 0; spin.toValue = -2 * Double.pi
        spin.duration = 1; spin.repeatCount = .infinity
        arc.add(spin, forKey: "spin")
        v.layer?.addSublayer(arc)
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {
        (v.layer?.sublayers?.first as? CAShapeLayer)?.strokeColor = color.cgColor
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? { CGSize(width: 18, height: 18) }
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

/// The System Settings app's own icon (the one in the Dock), as the Siri button is Siri's orb. Drawn
/// 8 pt larger than the 14 pt symbols: app icons carry ~10% transparent margin on each side and the
/// dark tile's edge barely shows on black, so its tile reads about the height of the 📋 glyph.
/// Taken from the app each time icons change, so it follows Light/Dark/Tinted icon styles.
struct SettingsButton: View {
    static let app = "/System/Applications/System Settings.app"
    let size: CGFloat
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Group {
                if FileManager.default.fileExists(atPath: Self.app) {
                    Image(nsImage: appIcon(atPath: Self.app)).resizable().interpolation(.high)
                        .frame(width: size + 8, height: size + 8)
                } else {
                    Image(systemName: "gearshape.fill").font(.system(size: size))   // the app gone or moved
                }
            }
            .frame(width: size + 10, height: size + 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFade())
        .help("Settings")
        .accessibilityLabel("Settings")             // a picture, so VoiceOver needs its name
    }
}

/// A connected Bluetooth device's battery: its icon inside a ring that fills with the level, like
/// iPhone's Batteries widget (green, red at 20% and under). No number; the hover text has every
/// device's exact numbers. Only shown, not a button.
struct DeviceRing: View {
    let device: DeviceBattery
    let all: [DeviceBattery]
    var showCase = false                          // the AirPods' case instead (3 s after the island opens)
    static let diameter: CGFloat = 22             // outer edge; larger than Siri, Settings and 📋 (18 pt) on purpose
    var body: some View {
        let onCase = showCase && device.caseLevel != nil
        let percent = onCase ? device.caseLevel! : device.percent
        let symbol = onCase ? (device.caseSymbol ?? "airpods.chargingcase.fill") : device.symbol
        let charging = onCase ? device.caseCharging : device.charging
        let tint: Color = charging || percent > 20 ? .green : .red
        ZStack {
            Circle().strokeBorder(islandWhite.opacity(0.22), lineWidth: 2.25)
            Circle().inset(by: 1.125).trim(from: 0, to: CGFloat(max(0, min(100, percent))) / 100)
                .stroke(tint, style: StrokeStyle(lineWidth: 2.25, lineCap: .round))
                .rotationEffect(.degrees(-90))      // fills clockwise from 12 o'clock, like iPhone's Batteries widget
            Image(systemName: symbol).resizable().scaledToFit().fontWeight(.semibold)
                .frame(width: 13.5, height: 11)     // fits inside the ring (17.5 pt across) for tall and wide icons alike
                .foregroundColor(islandWhite)
                .id(symbol)
                .transition(.opacity)
        }
        .frame(width: Self.diameter, height: Self.diameter)
        // Charging: a small bolt on the ring's lower right, on a black dot so it reads over the ring.
        .overlay(alignment: .bottomTrailing) {
            if charging {
                Image(systemName: "bolt.fill").font(.system(size: 6.5, weight: .bold)).foregroundColor(.green)
                    .frame(width: 9, height: 9).background(Circle().fill(Color.black))
                    .offset(x: 2.5, y: 2.5)
            }
        }
        // Another device or its case: the icon cross-fades and the ring slides to the new level and colour.
        .animation(.easeInOut(duration: 0.35), value: "\(device.name)|\(onCase)")
        .frame(width: 26, height: 26)
        .padding(.trailing, -1)                     // 8 pt to 📋, the same gap as Siri to Settings
        .help(all.map { "\($0.name): \($0.detail)" }.joined(separator: "\n"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(all.map { "\($0.name) \($0.detail)" }.joined(separator: ", "))
    }
}

/// The Siri app's own icon (as in the Dock and Launchpad), the same size as the Settings icon beside it
/// and following the Light/Dark/Tinted icon style. If the app is ever missing: a Siri-style orb.
struct SiriButton: View {
    static let app = "/System/Applications/Siri.app"
    let size: CGFloat
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Group {
                if FileManager.default.fileExists(atPath: Self.app) {
                    Image(nsImage: appIcon(atPath: Self.app)).resizable().interpolation(.high)
                        .frame(width: size + 8, height: size + 8)
                } else {
                    Circle()
                        .fill(AngularGradient(colors: [.purple, .pink, .orange, .blue, .purple], center: .center))
                        .frame(width: size, height: size)
                        .overlay(Circle().fill(Color.black.opacity(0.35)).padding(size * 0.28))
                }
            }
            .frame(width: size + 10, height: size + 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFade())
        .help("Siri")
        .accessibilityLabel("Siri")
    }
}

/// Dims while pressed (no @State needed: the command-line SDK lacks SwiftUI's macro plugins).
struct PressFade: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.5 : 1)
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
    }
}

/// Song progress: slim bar with a gradient in the artwork's colour flowing into a lighter shade of it. While the
/// song plays a soft light sweeps along the filled part and the handle gently breathes.
/// Core Animation layers (like the music bars): the sweep and breathing run on the graphics
/// hardware, so the open island isn't redrawn 30 times a second (that cost ~15% CPU).
struct SongProgress: NSViewRepresentable {
    let fraction: Double
    let tint: Color
    let playing: Bool
    var duration: Double = 0
    var onSeek: (Double) -> Void = { _ in }
    var onScrub: (Double?) -> Void = { _ in }

    func makeNSView(context: Context) -> SongProgressView { SongProgressView() }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SongProgressView, context: Context) -> CGSize? {
        // A 4 pt line drawn in the middle of a 14 pt strip, so it's easy to click or drag.
        CGSize(width: proposal.width ?? 200, height: 14)
    }
    func updateNSView(_ v: SongProgressView, context: Context) {
        v.onSeek = onSeek
        v.onScrub = onScrub
        v.set(fraction: min(max(fraction, 0), 1), tint: NSColor(tint), playing: playing, duration: duration)
    }
}

/// The elapsed time beside the progress bar. It ticks by itself in a Core Animation text layer, so
/// the open island isn't re-laid out by SwiftUI every second (that was most of its CPU).
struct ElapsedLabel: NSViewRepresentable {
    let song: NowPlaying
    let scrub: Int?
    func makeNSView(context: Context) -> ElapsedLabelView { ElapsedLabelView() }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ElapsedLabelView, context: Context) -> CGSize? {
        CGSize(width: 38, height: 14)
    }
    func updateNSView(_ v: ElapsedLabelView, context: Context) { v.song = song; v.scrub = scrub; v.tick() }
}

final class ElapsedLabelView: NSView {
    var song: NowPlaying?
    var scrub: Int?
    private let text = CATextLayer()
    private var timer: Timer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        text.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        text.fontSize = 11
        text.foregroundColor = NSColor(white: 1, alpha: 0.78).cgColor
        text.alignmentMode = .left
        text.contentsScale = 2
        text.actions = ["contents": NSNull(), "string": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(text)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let h: CGFloat = 13
        text.frame = CGRect(x: 0, y: (bounds.height - h) / 2 - 0.5, width: bounds.width, height: h)
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        text.contentsScale = window?.backingScaleFactor ?? 2
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate(); timer = nil
        guard window != nil else { return }
        // Twice a second so the change lands within ½ s of the real second; only redraws on change.
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
    func tick() {
        guard let song else { return }
        let s = timeText(scrub.map(Double.init) ?? song.livePosition(at: Date()))
        if (text.string as? String) != s { text.string = s }
    }
}

/// Passes "a glint pass ended" on without keeping the view alive: an animation holds its delegate
/// strongly, so a view thrown away while its glint ran (the island opened or closed) stayed alive and
/// kept starting new passes out of sight.
final class GlintPassEnd: NSObject, CAAnimationDelegate {
    private weak var target: CAAnimationDelegate?
    init(_ target: CAAnimationDelegate) { self.target = target }
    func animationDidStop(_ anim: CAAnimation, finished: Bool) { target?.animationDidStop?(anim, finished: finished) }
}

final class SongProgressView: NSView, CAAnimationDelegate {
    private var motionWatch: NSObjectProtocol?      // Reduce Motion changes; let go with the view
    deinit { if let motionWatch { NotificationCenter.default.removeObserver(motionWatch) } }
    private let track = CALayer(), glow = CALayer(), fill = CALayer(), gradient = CAGradientLayer()
    private let sweep = CAGradientLayer(), knob = CALayer()
    private var fraction = 0.0, playing = false, tint = NSColor.white, shown = false
    /// The bar's far end: the artwork's colour with 35% white, like the ring round the artwork (into
    /// plain white, the bar looked white for most of the song).
    static func lighter(_ c: NSColor) -> NSColor {
        let t = c.usingColorSpace(.sRGB) ?? c
        return NSColor(srgbRed: t.redComponent + (1 - t.redComponent) * 0.35, green: t.greenComponent + (1 - t.greenComponent) * 0.35,
                       blue: t.blueComponent + (1 - t.blueComponent) * 0.35, alpha: 0.95)
    }
    /// Constant-speed playback: where the bar was aimed from (fraction + time) and the song length.
    private var anchorFraction = 0.0, anchorDate = Date.distantPast, songLength = 0.0, running = false
    var onSeek: (Double) -> Void = { _ in }
    /// Where the pointer is while dragging (nil when the drag ends without a seek).
    var onScrub: (Double?) -> Void = { _ in }
    /// While dragging, and briefly after letting go, the bar follows the pointer, not the player.
    private var held: Double?
    private var heldUntil = Date.distantPast
    private var lastDrag = Date.distantPast
    /// True while the bar is being dragged: the island stays open even if the pointer slips off it.
    static var dragging = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { drag(event) }
    override func mouseDragged(with event: NSEvent) { drag(event) }
    override func mouseUp(with event: NSEvent) {
        drag(event)
        Self.dragging = false
        if let f = held {
            onSeek(f)
            run(from: f)                                      // jump there and carry on at song speed
        }
        heldUntil = Date().addingTimeInterval(1.5)            // until the player reports the new spot
    }
    private func drag(_ event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        let f = min(max(Double(x / max(bounds.width, 1)), 0), 1)
        held = f
        heldUntil = .distantFuture
        lastDrag = Date()
        Self.dragging = true
        onScrub(f)
        stopRunning()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        fraction = f; layoutBar()
        CATransaction.commit()
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        track.backgroundColor = NSColor(white: 1, alpha: 0.13).cgColor
        glow.shadowOpacity = 0.45; glow.shadowRadius = 3; glow.shadowOffset = .zero
        fill.masksToBounds = true
        gradient.startPoint = CGPoint(x: 0, y: 0.5); gradient.endPoint = CGPoint(x: 1, y: 0.5)
        sweep.startPoint = CGPoint(x: 0, y: 0.5); sweep.endPoint = CGPoint(x: 1, y: 0.5)
        sweep.colors = [NSColor.clear.cgColor, NSColor(white: 1, alpha: 0.7).cgColor, NSColor.clear.cgColor]
        knob.backgroundColor = NSColor.white.cgColor
        knob.shadowOpacity = 0.9; knob.shadowOffset = .zero
        for l in [fill, glow, gradient] as [CALayer] { l.anchorPoint = CGPoint(x: 0, y: 0.5) }   // grow rightwards
        fill.addSublayer(gradient); fill.addSublayer(sweep)
        motionWatch = NotificationCenter.default.addObserver(forName: Motion.changed, object: nil, queue: .main) { [weak self] _ in self?.updateMotion() }
        [track, glow, fill, knob].forEach { layer?.addSublayer($0) }
    }
    required init?(coder: NSCoder) { fatalError() }

    func set(fraction incoming: Double, tint t: NSColor, playing p: Bool, duration: Double) {
        // A release that never arrived (pointer left the island mid-drag): let go after 2 s.
        if heldUntil == .distantFuture, Date().timeIntervalSince(lastDrag) > 2 {
            heldUntil = .distantPast; Self.dragging = false
            DispatchQueue.main.async { self.onScrub(nil) }   // elapsed time back to the player's
        }
        let playingChanged = p != playing || !shown
        let tintChanged = t != tint
        tint = t; playing = p; songLength = duration
        if Self.dragging { return }                           // the pointer is in charge
        if held != nil, Date() < heldUntil { shown = true; if playingChanged { updateMotion() }; return }  // just seeked
        held = nil
        if p && duration > 1 {
            // Already running at song speed and still on time (within ¾ s)? Leave it alone —
            // re-aiming every second is what made it speed up and slow down.
            let expected = anchorFraction + Date().timeIntervalSince(anchorDate) / duration
            if !running || playingChanged || abs(incoming - expected) * duration > 0.75 {
                run(from: incoming)
            } else if tintChanged {
                CATransaction.begin(); CATransaction.setDisableActions(true); recolour(); CATransaction.commit()
            }
        } else {
            stopRunning()
            CATransaction.begin()
            if shown, duration > 1, abs(incoming - fraction) * duration < 3 {   // a small settle; no length known: jump
                CATransaction.setAnimationDuration(0.25)           // small settle when paused
            } else { CATransaction.setDisableActions(true) }      // big change (seek, new song): jump
            fraction = incoming; layoutBar()
            CATransaction.commit()
        }
        if playingChanged { updateMotion() }
        shown = true
    }

    /// Jump to `f` and move from there to the end of the song at exactly the song's speed
    /// (one Core Animation run — smooth and constant, no per-second steps).
    private func run(from f: Double) {
        stopRunning()
        fraction = f
        CATransaction.begin(); CATransaction.setDisableActions(true); layoutBar(); CATransaction.commit()
        guard playing, songLength > 1 else { return }
        anchorFraction = f; anchorDate = Date(); running = true
        guard bounds.width > 0 else { return }          // not laid out yet: layout() starts it
        let remaining = max(0.1, (1 - f) * songLength)
        let wNow = max(bounds.width * f, 4), wEnd = bounds.width
        func grow(_ key: String, _ from: CGFloat, _ to: CGFloat) -> CABasicAnimation {
            let a = CABasicAnimation(keyPath: key)
            a.fromValue = from; a.toValue = to; a.duration = remaining
            a.fillMode = .forwards; a.isRemovedOnCompletion = false
            a.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 30)
            return a
        }
        for l in [fill, glow, gradient] as [CALayer] { l.add(grow("bounds.size.width", wNow, wEnd), forKey: "progress") }
        knob.add(grow("position.x", wNow, wEnd), forKey: "progress")
    }

    private func stopRunning() {
        // Keep what's on screen while stopping (no jump back).
        if running, let pf = fill.presentation()?.bounds.width, bounds.width > 0 {
            fraction = min(max(Double(pf / bounds.width), 0), 1)
        }
        running = false
        for l in [fill, glow, gradient, knob] as [CALayer] { l.removeAnimation(forKey: "progress") }
    }

    private func recolour() {
        glow.shadowColor = tint.cgColor
        gradient.colors = [tint.withAlphaComponent(0.85).cgColor, Self.lighter(tint).cgColor]
        knob.shadowColor = tint.cgColor
    }

    override func layout() {
        super.layout()
        if running {
            let now = anchorFraction + Date().timeIntervalSince(anchorDate) / max(songLength, 1)
            run(from: min(max(now, 0), 1))
        } else {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            layoutBar()
            CATransaction.commit()
        }
        updateMotion()
    }

    private func layoutBar() {
        let b = bounds, h: CGFloat = 4, y = b.midY - h / 2
        let w = max(b.width * fraction, 4)
        track.frame = CGRect(x: 0, y: y, width: b.width, height: h); track.cornerRadius = h / 2
        fill.frame = CGRect(x: 0, y: y, width: w, height: h); fill.cornerRadius = h / 2
        glow.frame = fill.frame; glow.cornerRadius = h / 2
        glow.backgroundColor = tint.withAlphaComponent(0.01).cgColor
        glow.shadowColor = tint.cgColor
        gradient.frame = CGRect(x: 0, y: 0, width: w, height: h)
        gradient.colors = [tint.withAlphaComponent(0.85).cgColor, Self.lighter(tint).cgColor]
        sweep.frame = CGRect(x: -36, y: 0, width: 36, height: h)
        knob.bounds = CGRect(x: 0, y: 0, width: 8, height: 8); knob.cornerRadius = 4
        knob.position = CGPoint(x: w, y: b.midY)
        knob.shadowColor = tint.cgColor
    }

    /// The glint runs along the played part of the bar only (to just past the handle), then again;
    /// none while the played part is shorter than the glint. With the breathing handle it runs only
    /// while the song plays, eases in when the music starts (the glint fades in, the handle starts
    /// breathing from its resting size) and eases out on pause; a layout leaves a running lap alone.
    private var lapWait: DispatchWorkItem?
    private func addLap() {
        lapWait?.cancel(); lapWait = nil
        let filled = fill.presentation()?.bounds.width ?? fill.bounds.width
        guard filled >= 36 else {                             // shorter than the glint: look again in a second
            let w = DispatchWorkItem { [weak self] in
                guard let self, self.playing, self.window != nil, self.bounds.width > 0, !Motion.reduced,
                      self.sweep.animation(forKey: "sweep") == nil else { return }
                self.addLap()
            }
            lapWait = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: w)
            return
        }
        let move = CABasicAnimation(keyPath: "position.x")
        move.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        move.fromValue = -18; move.toValue = filled + 18
        // Each pass brightens as it sets off and dims as it arrives, at one steady speed (a soft start).
        let shade = { (a: CGFloat) in [NSColor.clear.cgColor, NSColor(white: 1, alpha: a).cgColor, NSColor.clear.cgColor] }
        let glow = CAKeyframeAnimation(keyPath: "colors")
        glow.values = [shade(0), shade(0.7), shade(0.7), shade(0)]; glow.keyTimes = [0, 0.3, 0.75, 1]
        let g = CAAnimationGroup(); g.animations = [move, glow]
        g.duration = 3.0 * Double(filled + 36) / Double(max(bounds.width, 1) + 36)   // one speed (full width in 3 s): only the distance changes
        g.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 20, preferred: 20)   // slow: 20 fps is smooth
        g.delegate = GlintPassEnd(self)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        sweep.add(g, forKey: "sweep")
        CATransaction.commit()
    }
    func animationDidStop(_ anim: CAAnimation, finished: Bool) {
        guard finished, playing, window != nil, bounds.width > 0, !Motion.reduced, sweep.animation(forKey: "sweep") == nil else { return }
        addLap()
    }
    /// Off screen (the island changed shape): no glint; back on screen: as the song is.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { lapWait?.cancel(); lapWait = nil; sweep.removeAnimation(forKey: "sweep") }
        else { updateMotion() }
    }
    private var glintRunning: Bool { sweep.animation(forKey: "sweep") != nil || lapWait != nil }

    private func updateMotion() {
        let want = playing && bounds.width > 0 && !Motion.reduced
        if Motion.reduced {                                 // Reduce Motion: a still bar and handle
            lapWait?.cancel(); lapWait = nil
            sweep.removeAllAnimations(); sweep.opacity = 0; knob.removeAllAnimations()
            knob.shadowRadius = 2
            return
        }
        if !want {
            lapWait?.cancel(); lapWait = nil
            guard sweep.animation(forKey: "sweep") != nil || knob.animation(forKey: "breathe") != nil else { sweep.opacity = 0; return }
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, !self.playing else { return }
                self.sweep.removeAnimation(forKey: "sweep")
            }
            CATransaction.setDisableActions(true)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = sweep.presentation()?.opacity ?? 1; fade.toValue = 0; fade.duration = 0.35
            sweep.opacity = 0; sweep.add(fade, forKey: "fade")
            // The handle settles back to its resting size and halo instead of snapping there.
            let scale = (knob.presentation()?.value(forKeyPath: "transform.scale") as? CGFloat) ?? 1
            let radius = knob.presentation()?.shadowRadius ?? 2
            knob.removeAnimation(forKey: "breathe"); knob.removeAnimation(forKey: "halo")
            knob.shadowRadius = 2
            let s1 = CABasicAnimation(keyPath: "transform.scale"); s1.fromValue = scale; s1.toValue = 1; s1.duration = 0.3
            let h1 = CABasicAnimation(keyPath: "shadowRadius"); h1.fromValue = radius; h1.toValue = 2; h1.duration = 0.3
            knob.add(s1, forKey: "settle"); knob.add(h1, forKey: "settleHalo")
            CATransaction.commit()
            return
        }
        let had = glintRunning
        if !had { addLap() }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if !had || sweep.opacity != 1 {
            let fadeIn = CABasicAnimation(keyPath: "opacity")
            fadeIn.fromValue = had ? (sweep.presentation()?.opacity ?? 0) : 0; fadeIn.toValue = 1
            fadeIn.duration = had ? 0.35 : 1.2
            fadeIn.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            sweep.opacity = 1; sweep.add(fadeIn, forKey: "fade")
        }
        if knob.animation(forKey: "breathe") == nil {
            knob.shadowRadius = 2
            // Both start half way through their swing, where they match the resting handle (scale 1,
            // halo ~3 pt), and grow from there: no jump on play.
            let breathe = CABasicAnimation(keyPath: "transform.scale")
            breathe.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            breathe.fromValue = 0.88; breathe.toValue = 1.12
            breathe.duration = 0.98; breathe.autoreverses = true; breathe.repeatCount = .infinity
            breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            breathe.timeOffset = 0.49
            knob.add(breathe, forKey: "breathe")
            let halo = CABasicAnimation(keyPath: "shadowRadius")
            halo.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            halo.fromValue = 1.5; halo.toValue = 4.5
            halo.duration = 0.98; halo.autoreverses = true; halo.repeatCount = .infinity
            halo.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            halo.timeOffset = 0.49
            knob.add(halo, forKey: "halo")
        }
        CATransaction.commit()
    }
}

/// Song progress as a ring round the closed island's artwork. Moves like the open island's bar:
/// one Core Animation run from where the song is to its end at the song's own speed (no per-second
/// steps), re-aimed only when the player says it's more than ¾ s off; the sweep runs while playing.
struct SongRing: NSViewRepresentable {
    let fraction: Double, tint: NSColor, playing: Bool, duration: Double
    func makeNSView(context: Context) -> SongRingView { SongRingView() }
    func updateNSView(_ v: SongRingView, context: Context) {
        v.set(fraction: fraction, tint: tint, playing: playing, duration: duration)
    }
}

final class SongRingView: NSView, CAAnimationDelegate {
    private var motionWatch: NSObjectProtocol?      // Reduce Motion changes; let go with the view
    deinit { if let motionWatch { NotificationCenter.default.removeObserver(motionWatch) } }
    private let track = CAShapeLayer(), glow = CAShapeLayer(), shape = CAShapeLayer()
    private let filled = CALayer(), gradient = CAGradientLayer(), sweep = CAShapeLayer()
    /// The played part flashing whiter with each bass hit, so the beat shows with any artwork colour
    /// (a coloured halo alone was hard to see unless the colour was white).
    private let beatFlash = CAShapeLayer()
    private var fraction = 0.0, playing = false, tint = NSColor.white, shown = false, glowLevel: CGFloat = -1
    /// How light the song's colour is, 0 (a full colour, like red) … 1 (white). A white ring can't flash
    /// any whiter, so the lighter it is, the more the beat is carried by a dimmer resting ring, a deeper
    /// swing in the glow and a wider halo instead.
    private var light: CGFloat = 0
    /// Rings on screen, so the bars' readings can make their glow beat with the bass.
    private static let rings = NSHashTable<SongRingView>.weakObjects()
    /// Rings still alive (for `./test.sh status`): ones thrown away must not linger.
    static var alive: Int { rings.allObjects.count }
    private var anchorFraction = 0.0, anchorDate = Date.distantPast, songLength = 0.0, running = false
    static let line: CGFloat = 2

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        track.fillColor = nil; track.strokeColor = NSColor(white: 1, alpha: 0.13).cgColor
        glow.fillColor = nil; glow.shadowOpacity = 0.95; glow.shadowRadius = 4; glow.shadowOffset = .zero; glow.opacity = 0.5
        shape.fillColor = nil; shape.strokeColor = NSColor.black.cgColor        // the mask: only its stroke counts
        sweep.fillColor = nil; sweep.strokeColor = NSColor(white: 1, alpha: 0.7).cgColor
        gradient.type = .conic
        // The colours' seam sits ~8° before 6 o'clock, so the start's round cap (reaching ~4° back) stays
        // in the artwork's colour instead of showing a white tick.
        gradient.startPoint = CGPoint(x: 0.5, y: 0.5); gradient.endPoint = CGPoint(x: 0.57, y: 0.005)
        for l in [track, glow, shape, sweep] { l.lineWidth = Self.line; l.lineCap = .round }
        for l in [glow, shape] { l.strokeEnd = 0 }
        sweep.strokeEnd = 0                                    // between laps: nothing (laps are animations)
        motionWatch = NotificationCenter.default.addObserver(forName: Motion.changed, object: nil, queue: .main) { [weak self] _ in self?.updateMotion() }
        filled.mask = shape                                    // gradient and sweep show only over the filled part
        beatFlash.fillColor = nil; beatFlash.strokeColor = NSColor.white.cgColor
        beatFlash.lineWidth = Self.line; beatFlash.lineCap = .round; beatFlash.opacity = 0
        filled.addSublayer(gradient); filled.addSublayer(beatFlash); filled.addSublayer(sweep)
        [track, glow, filled].forEach { layer?.addSublayer($0) }
        Self.rings.add(self)
    }

    /// The bass bar's level (0…1), ~30 times a second while the bars are live: the glow under the
    /// filled part swells and brightens with each beat.
    static func beat(_ bass: Float) {
        let _u = Usage.begin("songRing"); defer { Usage.end(_u) }
        guard !Motion.reduced else { return }
        for ring in rings.allObjects where ring.window != nil && ring.playing { ring.pulse(CGFloat(min(max(bass, 0), 1))) }
    }
    private func pulse(_ level: CGFloat) {
        guard abs(level - glowLevel) > 0.08 else { return }       // too small to see: no redraw
        glowLevel = level
        // Only the glow's opacity changes, set straight (no glide): 30 readings a second already look
        // smooth, and changing the shadow itself each reading cost Island ~0.4–0.6% CPU.
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let rest = 0.25 - 0.17 * light
        glow.opacity = Float(rest + (1 - rest) * level)
        // Only the strong part of a hit flashes: quiet bass leaves the ring its colour.
        beatFlash.opacity = Float(max(0, level - 0.35) / 0.65 * (0.5 + 0.5 * light))
        CATransaction.commit()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// A rounded square round the artwork, starting at 6 o'clock and going clockwise (layers count
    /// y upwards, so minY is the bottom).
    private func ringPath() -> CGPath {
        let r = bounds.insetBy(dx: Self.line / 2, dy: Self.line / 2), c = bounds.width * 7 / 26   // 7 pt at 26 pt
        let p = CGMutablePath()
        p.move(to: CGPoint(x: r.midX, y: r.minY))
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.minX, y: r.maxY), radius: c)
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.maxX, y: r.maxY), radius: c)
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.maxX, y: r.minY), radius: c)
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.midX, y: r.minY), radius: c)
        p.closeSubpath()
        return p
    }

    func set(fraction incoming: Double, tint t: NSColor, playing p: Bool, duration: Double) {
        let playingChanged = p != playing || !shown
        if t != tint { tint = t; CATransaction.begin(); CATransaction.setDisableActions(true); recolour(); CATransaction.commit() }
        playing = p; songLength = duration
        if p && duration > 1 {
            let expected = anchorFraction + Date().timeIntervalSince(anchorDate) / duration
            if !running || playingChanged || abs(incoming - expected) * duration > 0.75 { run(from: incoming) }
        } else {
            stopRunning()
            CATransaction.begin()
            if shown, duration > 1, abs(incoming - fraction) * duration < 3 { CATransaction.setAnimationDuration(0.25) }   // no length known: jump
            else { CATransaction.setDisableActions(true) }
            fraction = incoming; glow.strokeEnd = CGFloat(fraction); shape.strokeEnd = CGFloat(fraction)
            CATransaction.commit()
        }
        if playingChanged { updateMotion() }
        shown = true
    }

    private func run(from f: Double) {
        stopRunning()
        fraction = f
        CATransaction.begin(); CATransaction.setDisableActions(true)
        glow.strokeEnd = CGFloat(f); shape.strokeEnd = CGFloat(f)
        CATransaction.commit()
        guard playing, songLength > 1 else { return }
        anchorFraction = f; anchorDate = Date(); running = true
        // Not laid out yet (just appeared): layout() starts it from where the song is by then. Without
        // this the ring stood still until the player's next update (up to ~20 s), then leapt ahead.
        guard bounds.width > 0 else { return }
        let a = CABasicAnimation(keyPath: "strokeEnd")
        a.fromValue = f; a.toValue = 1; a.duration = max(0.1, (1 - f) * songLength)
        a.fillMode = .forwards; a.isRemovedOnCompletion = false
        // Round the artwork the end moves well under a point a second: a few frames a second is smooth.
        a.preferredFrameRateRange = CAFrameRateRange(minimum: 2, maximum: 10, preferred: 5)
        glow.add(a, forKey: "progress"); shape.add(a, forKey: "progress")
    }

    private func stopRunning() {
        if running, let pf = shape.presentation()?.strokeEnd { fraction = min(max(Double(pf), 0), 1) }
        running = false
        glow.removeAnimation(forKey: "progress"); shape.removeAnimation(forKey: "progress")
    }

    /// The bass glow's colour: the artwork's colour, lifted towards white (in linear light) until it's
    /// clearly bright to the eye, keeping its hue. Pure reds and blues look dark on black, so their
    /// glow barely showed its beat while a white one was plain to see.
    static func glowTint(_ c: NSColor) -> NSColor {
        guard let t = c.usingColorSpace(.sRGB) else { return c }
        func lin(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let lum = 0.2126 * lin(t.redComponent) + 0.7152 * lin(t.greenComponent) + 0.0722 * lin(t.blueComponent)
        let target: CGFloat = 0.42
        guard lum < target else { return t }
        // Mixing with white in linear light: this much white brings it to the target.
        let mix = (target - lum) / (1 - lum)
        func up(_ v: CGFloat) -> CGFloat {
            let l = lin(v) + mix * (1 - lin(v))
            return l <= 0.0031308 ? l * 12.92 : 1.055 * pow(l, 1 / 2.4) - 0.055
        }
        return NSColor(srgbRed: up(t.redComponent), green: up(t.greenComponent), blue: up(t.blueComponent), alpha: 1)
    }

    /// 0 for colours at or below the glow's brightness target (they flash whiter well), rising to 1 for white.
    static func lightness(_ c: NSColor) -> CGFloat {
        guard let t = c.usingColorSpace(.sRGB) else { return 0 }
        func lin(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let lum = 0.2126 * lin(t.redComponent) + 0.7152 * lin(t.greenComponent) + 0.0722 * lin(t.blueComponent)
        return min(max((lum - 0.42) / (0.85 - 0.42), 0), 1)
    }

    private func recolour() {
        let g = Self.glowTint(tint)
        light = Self.lightness(tint)
        glow.strokeColor = g.cgColor; glow.shadowColor = g.cgColor
        glow.shadowRadius = 4 + 3 * light            // set once per song, never per beat (that cost CPU)
        glowLevel = -1                               // the next reading applies the new swing
        // The conic gradient runs anticlockwise here (layers count y upwards): the lighter shade first, so
        // going clockwise from 6 o'clock it's the artwork's colour flowing into a lighter shade of it (35%
        // white) by the song's end. Into plain white, the ring looked white most of the song.
        // Light colours rest a little dimmer, so the beat's flash to white shows on them too.
        let t = tint.usingColorSpace(.sRGB) ?? tint
        let lighter = NSColor(srgbRed: t.redComponent + (1 - t.redComponent) * 0.35, green: t.greenComponent + (1 - t.greenComponent) * 0.35,
                              blue: t.blueComponent + (1 - t.blueComponent) * 0.35, alpha: 0.95 - 0.3 * light)
        gradient.colors = [lighter.cgColor, tint.withAlphaComponent(0.85 - 0.25 * light).cgColor]
    }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let path = ringPath()
        for l in [track, glow, shape, sweep, beatFlash] { l.frame = bounds; l.path = path }
        // The sweep goes round the ring twice in one path, so its bright stretch can cross 6 o'clock
        // (where a lap starts and ends) at full length instead of shrinking to a dot and waiting there.
        let twice = CGMutablePath(); twice.addPath(path); twice.addPath(path)
        sweep.path = twice
        filled.frame = bounds; gradient.frame = bounds
        recolour()
        CATransaction.commit()
        if running {
            let now = anchorFraction + Date().timeIntervalSince(anchorDate) / max(songLength, 1)
            run(from: min(max(now, 0), 1))
        }
        updateMotion()
    }

    /// The glint: a short bright stretch running along the played part of the ring only, from just
    /// before 6 o'clock to just past where the song is, then again. Nothing runs over the unplayed part,
    /// and while the played part is shorter than the glint there's none (it would only be a dot).
    /// It fades in when the music starts and out on pause; a resize leaves a running lap alone.
    private static let glintLength = 0.18                       // share of the ring
    private var lapWait: DispatchWorkItem?

    private func addLap() {
        lapWait?.cancel(); lapWait = nil
        let len = Self.glintLength
        let f = Double(shape.presentation()?.strokeEnd ?? CGFloat(fraction))
        guard f >= len else {
            // Too short yet: look again in a second.
            let w = DispatchWorkItem { [weak self] in
                guard let self, self.playing, self.window != nil, self.bounds.width > 0, !Motion.reduced,
                      self.sweep.animation(forKey: "sweep") == nil else { return }
                self.addLap()
            }
            lapWait = w
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: w)
            return
        }
        // The sweep's path goes round twice; ring position x (−1…1) is 0.5 + x/2 along it, so the glint
        // can start just before 6 o'clock (hidden) and slide in.
        func at(_ x: Double) -> Double { 0.5 + x / 2 }
        let tail = CABasicAnimation(keyPath: "strokeStart"); tail.fromValue = at(-len); tail.toValue = at(f)
        let head = CABasicAnimation(keyPath: "strokeEnd"); head.fromValue = at(0); head.toValue = at(f + len)
        // Each pass brightens as it sets off and dims as it arrives, at one steady speed: a soft start
        // (easing the movement instead made it creep out of 6 o'clock as a dot).
        let glow = CAKeyframeAnimation(keyPath: "strokeColor")
        // In the artwork's colour (lifted like the bass glow), not white, and softer (was white at 0.7).
        let c = Self.glowTint(tint)
        let shade = { (a: CGFloat) in c.withAlphaComponent(a).cgColor }
        glow.values = [shade(0), shade(0.5), shade(0.5), shade(0)]; glow.keyTimes = [0, 0.3, 0.75, 1]
        let g = CAAnimationGroup(); g.animations = [tail, head, glow]
        g.duration = 3.0 * (f + len) / (1 + len)               // one speed (a full lap in 3 s): only the distance changes
        g.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 20, preferred: 20)   // slow: 20 fps is smooth
        g.delegate = GlintPassEnd(self)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        sweep.add(g, forKey: "sweep")
        CATransaction.commit()
    }
    func animationDidStop(_ anim: CAAnimation, finished: Bool) {
        guard finished, playing, window != nil, bounds.width > 0, !Motion.reduced, sweep.animation(forKey: "sweep") == nil else { return }
        addLap()
    }
    /// Off screen (the island changed shape): no glint; back on screen: as the song is.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { lapWait?.cancel(); lapWait = nil; sweep.removeAnimation(forKey: "sweep") }
        else { updateMotion() }
    }
    private var glintRunning: Bool { sweep.animation(forKey: "sweep") != nil || lapWait != nil }

    private func updateMotion() {
        let wantSweep = playing && bounds.width > 0 && !Motion.reduced
        if !playing {
            glowLevel = -1
            CATransaction.begin(); CATransaction.setAnimationDuration(0.3)
            glow.opacity = 0.5; beatFlash.opacity = 0
            CATransaction.commit()
        }
        if Motion.reduced {                                  // Reduce Motion: no glint, a steady glow
            lapWait?.cancel(); lapWait = nil
            sweep.removeAllAnimations(); sweep.opacity = 0; glowLevel = -1
            CATransaction.begin(); CATransaction.setDisableActions(true); glow.opacity = 0.5; beatFlash.opacity = 0; CATransaction.commit()
            return
        }
        if !wantSweep {
            lapWait?.cancel(); lapWait = nil
            guard sweep.animation(forKey: "sweep") != nil, sweep.opacity != 0 else { sweep.opacity = 0; return }
            // Fade out where it is, then stop the lap (unless the music started again meanwhile).
            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, !self.playing else { return }
                self.sweep.removeAnimation(forKey: "sweep")
            }
            CATransaction.setDisableActions(true)
            let out = CABasicAnimation(keyPath: "opacity")
            out.fromValue = sweep.presentation()?.opacity ?? 1; out.toValue = 0; out.duration = 0.35
            out.timingFunction = CAMediaTimingFunction(name: .easeOut)
            sweep.opacity = 0; sweep.add(out, forKey: "fade")
            CATransaction.commit()
            return
        }
        if glintRunning, sweep.opacity == 1 { return }       // already running: leave it
        let had = glintRunning
        if !had { addLap() }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let fadeIn = CABasicAnimation(keyPath: "opacity")
        fadeIn.fromValue = had ? (sweep.presentation()?.opacity ?? 0) : 0; fadeIn.toValue = 1
        fadeIn.duration = had ? 0.35 : 1.2                   // a new start: brightens over its first pass
        fadeIn.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        sweep.opacity = 1; sweep.add(fadeIn, forKey: "fade")
        CATransaction.commit()
    }
}

struct ProgressBar: View {
    let fraction: Double
    var tint: Color = .white
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.2))
                Capsule().fill(tint).frame(width: g.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: 4)
    }
}

/// iPhone-style waveform: six thin rounded bars that grow from the centre, tinted with the album
/// artwork's colour. When Island may hear system audio they follow the music (WaveformDriver);
/// otherwise they loop an uneven idle rhythm in Core Animation.
struct MusicBars: NSViewRepresentable {
    var colors: [NSColor]

    // Six bars as wide and as far apart as macOS's Now Playing bars (measured on screen): 1.75 pt
    // wide, 1.1 pt apart (16 pt across), up to 16 pt tall like theirs, bass on the left.
    static let count = 6
    private static let barWidth: CGFloat = 1.75
    private static let gap: CGFloat = 1.1
    static let height: CGFloat = 16
    private static var width: CGFloat { CGFloat(count) * barWidth + CGFloat(count - 1) * gap }

    // Idle motion (Live Music Bars off): a recording of the real live bars from a song (about
    // 16 s at ~23 readings/s, end blended into the start so it loops seamlessly), played back
    // exactly as it moved. Real music motion, just not the song that's playing.
    static let patterns: [[Double]] = [
        [0.54, 0.46, 0.39, 0.31, 0.26, 0.92, 0.92, 0.78, 0.50, 0.32, 0.26, 0.22, 0.78, 0.69, 0.55, 0.45, 0.38, 0.32, 0.25, 0.91, 0.92, 0.80, 0.51, 0.32, 0.25, 0.22, 0.77, 0.70, 0.53, 0.44, 0.39, 0.33, 0.25, 0.91, 0.92, 0.82, 0.52, 0.32, 0.25, 0.22, 0.73, 0.65, 0.51, 0.44, 0.40, 0.34, 0.27, 0.91, 0.92, 0.86, 0.50, 0.33, 0.28, 0.25, 0.32, 0.67, 0.53, 0.46, 0.41, 0.36, 0.32, 0.90, 0.92, 0.85, 0.52, 0.32, 0.28, 0.25, 0.22, 0.74, 0.58, 0.49, 0.43, 0.38, 0.33, 0.89, 0.92, 0.87, 0.54, 0.33, 0.28, 0.25, 0.23, 0.72, 0.56, 0.47, 0.42, 0.37, 0.32, 0.88, 0.92, 0.88, 0.56, 0.33, 0.27, 0.26, 0.23, 0.70, 0.54, 0.47, 0.44, 0.37, 0.34, 0.88, 0.92, 0.81, 0.58, 0.36, 0.28, 0.25, 0.22, 0.76, 0.59, 0.48, 0.44, 0.38, 0.34, 0.85, 0.92, 0.83, 0.60, 0.38, 0.29, 0.26, 0.22, 0.77, 0.60, 0.49, 0.43, 0.37, 0.32, 0.80, 0.92, 0.85, 0.61, 0.38, 0.28, 0.25, 0.22, 0.81, 0.59, 0.50, 0.43, 0.40, 0.33, 0.78, 0.92, 0.86, 0.62, 0.38, 0.29, 0.25, 0.22, 0.84, 0.60, 0.51, 0.43, 0.39, 0.33, 0.32, 0.62, 0.89, 0.77, 0.89, 0.81, 0.89, 0.69, 0.82, 0.82, 0.61, 0.61, 0.73, 0.67, 0.67, 0.72, 0.55, 0.70, 0.52, 0.50, 0.52, 0.57, 0.42, 0.47, 0.47, 0.73, 0.59, 0.48, 0.49, 0.45, 0.53, 0.61, 0.55, 0.52, 0.40, 0.65, 0.47, 0.41, 0.47, 0.40, 0.39, 0.35, 0.40, 0.38, 0.37, 0.34, 0.29, 0.37, 0.43, 0.30, 0.34, 0.31, 0.32, 0.28, 0.25, 0.45, 0.39, 0.72, 0.55, 0.40, 0.35, 0.35, 0.44, 0.49, 0.46, 0.40, 0.38, 0.31, 0.31, 0.28, 0.24, 0.22, 0.23, 0.25, 0.25, 0.26, 0.31, 0.32, 0.36, 0.41, 0.40, 0.43, 0.42, 0.40, 0.39, 0.38, 0.37, 0.36, 0.36, 0.34, 0.30, 0.26, 0.23, 0.22, 0.21, 0.20, 0.20, 0.20, 0.22, 0.22, 0.26, 0.30, 0.37, 0.45, 0.48, 0.46, 0.43, 0.41, 0.39, 0.34, 0.34, 0.35, 0.32, 0.55, 0.45, 0.86, 0.76, 0.76, 0.67, 0.60, 0.67, 0.59, 0.53, 0.49, 0.49, 0.50, 0.54, 0.58, 0.58, 0.55, 0.50, 0.49, 0.51, 0.49, 0.53, 0.45, 0.40, 0.43, 0.46, 0.44, 0.57, 0.54, 0.49, 0.54, 0.59, 0.58, 0.61, 0.68, 0.60, 0.62, 0.66, 0.67, 0.71, 0.75, 0.76, 0.85, 0.84, 0.80, 0.82, 0.81, 0.86, 0.84, 0.92, 0.92, 0.91, 0.88, 0.79, 0.70, 0.57, 0.86, 0.87, 0.71, 0.51, 0.45, 0.49, 0.69, 0.77, 0.90, 0.80, 0.57, 0.56, 0.43, 0.39, 0.50, 0.47, 0.40, 0.65, 0.70, 0.69, 0.58, 0.58, 0.50, 0.45, 0.77, 0.71, 0.62, 0.55, 0.48, 0.40, 0.31, 0.91, 0.54],
        [0.59, 0.51, 0.43, 0.42, 0.80, 0.67, 0.47, 0.41, 0.34, 0.33, 0.30, 0.29, 0.55, 0.48, 0.43, 0.39, 0.37, 0.36, 0.59, 0.66, 0.37, 0.27, 0.25, 0.28, 0.31, 0.28, 0.65, 0.58, 0.50, 0.41, 0.35, 0.30, 0.35, 0.70, 0.40, 0.30, 0.27, 0.26, 0.26, 0.28, 0.49, 0.43, 0.76, 0.74, 0.63, 0.51, 0.41, 0.74, 0.48, 0.37, 0.36, 0.37, 0.41, 0.42, 0.74, 0.56, 0.45, 0.44, 0.55, 0.49, 0.45, 0.75, 0.45, 0.38, 0.34, 0.35, 0.35, 0.40, 0.48, 0.42, 0.43, 0.45, 0.50, 0.45, 0.45, 0.79, 0.48, 0.40, 0.36, 0.37, 0.48, 0.53, 0.58, 0.57, 0.54, 0.58, 0.58, 0.60, 0.61, 0.83, 0.62, 0.55, 0.54, 0.54, 0.60, 0.60, 0.54, 0.69, 0.59, 0.60, 0.57, 0.58, 0.53, 0.84, 0.56, 0.51, 0.51, 0.46, 0.45, 0.46, 0.68, 0.60, 0.54, 0.47, 0.43, 0.44, 0.50, 0.83, 0.48, 0.35, 0.28, 0.26, 0.26, 0.32, 0.50, 0.71, 0.56, 0.51, 0.46, 0.42, 0.35, 0.89, 0.49, 0.36, 0.30, 0.30, 0.30, 0.32, 0.64, 0.55, 0.45, 0.45, 0.45, 0.44, 0.43, 0.89, 0.51, 0.33, 0.27, 0.29, 0.30, 0.34, 0.44, 0.50, 0.50, 0.47, 0.45, 0.51, 0.56, 0.85, 0.86, 0.73, 0.62, 0.71, 0.55, 0.47, 0.47, 0.68, 0.67, 0.58, 0.53, 0.50, 0.50, 0.63, 0.59, 0.66, 0.64, 0.53, 0.53, 0.49, 0.45, 0.49, 0.51, 0.53, 0.59, 0.65, 0.67, 0.58, 0.71, 0.64, 0.73, 0.70, 0.63, 0.59, 0.63, 0.76, 0.75, 0.77, 0.75, 0.81, 0.64, 0.58, 0.80, 0.87, 0.74, 0.63, 0.57, 0.53, 0.81, 0.91, 0.90, 0.75, 0.69, 0.66, 0.59, 0.80, 0.92, 0.86, 0.72, 0.73, 0.71, 0.71, 0.87, 0.81, 0.76, 0.67, 0.62, 0.60, 0.65, 0.80, 0.77, 0.77, 0.88, 0.85, 0.71, 0.69, 0.76, 0.77, 0.73, 0.74, 0.64, 0.76, 0.68, 0.71, 0.63, 0.62, 0.65, 0.74, 0.73, 0.74, 0.74, 0.67, 0.61, 0.64, 0.65, 0.63, 0.60, 0.58, 0.57, 0.67, 0.64, 0.78, 0.70, 0.74, 0.69, 0.92, 0.85, 0.85, 0.91, 0.87, 0.80, 0.62, 0.67, 0.74, 0.73, 0.76, 0.86, 0.83, 0.75, 0.91, 0.89, 0.79, 0.68, 0.66, 0.57, 0.64, 0.70, 0.78, 0.70, 0.60, 0.56, 0.61, 0.60, 0.61, 0.66, 0.68, 0.65, 0.67, 0.75, 0.67, 0.77, 0.75, 0.69, 0.66, 0.62, 0.75, 0.69, 0.76, 0.85, 0.71, 0.88, 0.74, 0.63, 0.57, 0.69, 0.86, 0.83, 0.71, 0.66, 0.69, 0.64, 0.82, 0.88, 0.76, 0.67, 0.63, 0.65, 0.70, 0.82, 0.81, 0.89, 0.78, 0.81, 0.69, 0.63, 0.82, 0.84, 0.75, 0.64, 0.76, 0.73, 0.69, 0.77, 0.64, 0.82, 0.75, 0.60, 0.63, 0.54, 0.61, 0.51, 0.50, 0.64, 0.58, 0.54, 0.48, 0.43, 0.39, 0.60, 0.66, 0.59],
        [0.69, 0.66, 0.64, 0.70, 0.81, 0.65, 0.71, 0.68, 0.60, 0.52, 0.50, 0.53, 0.68, 0.60, 0.51, 0.41, 0.49, 0.47, 0.73, 0.52, 0.44, 0.45, 0.41, 0.42, 0.48, 0.49, 0.63, 0.54, 0.65, 0.66, 0.58, 0.57, 0.76, 0.57, 0.47, 0.41, 0.41, 0.39, 0.44, 0.42, 0.89, 0.86, 0.78, 0.92, 0.92, 0.89, 0.83, 0.85, 0.83, 0.86, 0.85, 0.83, 0.79, 0.88, 0.89, 0.80, 0.80, 0.75, 0.74, 0.71, 0.76, 0.82, 0.79, 0.73, 0.71, 0.75, 0.77, 0.71, 0.83, 0.89, 0.86, 0.80, 0.82, 0.80, 0.86, 0.84, 0.70, 0.73, 0.74, 0.75, 0.70, 0.68, 0.75, 0.80, 0.86, 0.79, 0.75, 0.83, 0.74, 0.72, 0.60, 0.62, 0.69, 0.72, 0.69, 0.81, 0.88, 0.75, 0.72, 0.65, 0.60, 0.65, 0.65, 0.76, 0.79, 0.76, 0.85, 0.84, 0.79, 0.84, 0.91, 0.81, 0.71, 0.82, 0.82, 0.76, 0.72, 0.75, 0.65, 0.65, 0.57, 0.58, 0.61, 0.66, 0.73, 0.76, 0.69, 0.70, 0.67, 0.66, 0.72, 0.71, 0.64, 0.68, 0.60, 0.61, 0.76, 0.80, 0.82, 0.82, 0.70, 0.75, 0.71, 0.60, 0.66, 0.73, 0.59, 0.59, 0.58, 0.53, 0.57, 0.62, 0.90, 0.86, 0.79, 0.71, 0.77, 0.72, 0.59, 0.84, 0.91, 0.91, 0.87, 0.76, 0.85, 0.78, 0.89, 0.89, 0.89, 0.88, 0.80, 0.79, 0.74, 0.87, 0.88, 0.82, 0.78, 0.80, 0.84, 0.83, 0.84, 0.83, 0.74, 0.86, 0.79, 0.72, 0.55, 0.58, 0.58, 0.70, 0.62, 0.55, 0.47, 0.41, 0.70, 0.64, 0.72, 0.65, 0.70, 0.87, 0.79, 0.89, 0.91, 0.87, 0.71, 0.68, 0.71, 0.73, 0.89, 0.85, 0.82, 0.65, 0.66, 0.89, 0.88, 0.90, 0.87, 0.88, 0.92, 0.92, 0.76, 0.83, 0.84, 0.86, 0.84, 0.83, 0.87, 0.79, 0.78, 0.85, 0.86, 0.76, 0.77, 0.66, 0.57, 0.58, 0.54, 0.75, 0.70, 0.68, 0.73, 0.66, 0.71, 0.66, 0.59, 0.62, 0.77, 0.76, 0.58, 0.52, 0.59, 0.65, 0.64, 0.75, 0.82, 0.64, 0.67, 0.58, 0.61, 0.55, 0.65, 0.88, 0.57, 0.39, 0.48, 0.79, 0.66, 0.60, 0.58, 0.54, 0.48, 0.57, 0.91, 0.92, 0.87, 0.90, 0.87, 0.89, 0.89, 0.88, 0.82, 0.87, 0.86, 0.82, 0.86, 0.79, 0.73, 0.90, 0.91, 0.90, 0.78, 0.70, 0.73, 0.78, 0.74, 0.74, 0.72, 0.62, 0.58, 0.62, 0.51, 0.84, 0.76, 0.71, 0.63, 0.60, 0.71, 0.90, 0.84, 0.75, 0.69, 0.71, 0.78, 0.89, 0.91, 0.91, 0.80, 0.64, 0.73, 0.66, 0.65, 0.69, 0.64, 0.60, 0.55, 0.51, 0.79, 0.77, 0.78, 0.79, 0.78, 0.75, 0.69, 0.68, 0.91, 0.90, 0.91, 0.79, 0.89, 0.80, 0.89, 0.85, 0.88, 0.88, 0.79, 0.60, 0.58, 0.61, 0.57, 0.59, 0.54, 0.55, 0.64, 0.58, 0.53, 0.45, 0.50, 0.48, 0.71, 0.52, 0.69],
        [0.80, 0.77, 0.87, 0.78, 0.88, 0.61, 0.46, 0.40, 0.35, 0.34, 0.34, 0.42, 0.46, 0.43, 0.40, 0.42, 0.36, 0.37, 0.78, 0.47, 0.36, 0.30, 0.29, 0.29, 0.34, 0.40, 0.41, 0.39, 0.34, 0.42, 0.38, 0.36, 0.88, 0.67, 0.43, 0.33, 0.31, 0.29, 0.32, 0.35, 0.59, 0.50, 0.43, 0.40, 0.41, 0.41, 0.60, 0.64, 0.55, 0.52, 0.56, 0.51, 0.52, 0.57, 0.81, 0.67, 0.59, 0.64, 0.58, 0.55, 0.74, 0.73, 0.51, 0.47, 0.46, 0.44, 0.46, 0.47, 0.50, 0.48, 0.48, 0.55, 0.50, 0.54, 0.53, 0.66, 0.59, 0.64, 0.65, 0.57, 0.43, 0.39, 0.78, 0.78, 0.73, 0.67, 0.70, 0.58, 0.69, 0.73, 0.63, 0.52, 0.45, 0.42, 0.39, 0.41, 0.62, 0.74, 0.75, 0.73, 0.74, 0.73, 0.67, 0.78, 0.69, 0.63, 0.58, 0.53, 0.51, 0.51, 0.56, 0.51, 0.50, 0.57, 0.49, 0.48, 0.64, 0.70, 0.48, 0.38, 0.34, 0.34, 0.30, 0.37, 0.48, 0.44, 0.46, 0.40, 0.37, 0.40, 0.35, 0.60, 0.41, 0.33, 0.29, 0.32, 0.30, 0.36, 0.47, 0.45, 0.42, 0.41, 0.43, 0.38, 0.39, 0.84, 0.53, 0.36, 0.45, 0.37, 0.33, 0.38, 0.89, 0.91, 0.92, 0.87, 0.89, 0.83, 0.78, 0.90, 0.77, 0.63, 0.62, 0.58, 0.59, 0.59, 0.63, 0.57, 0.60, 0.57, 0.53, 0.55, 0.60, 0.63, 0.63, 0.57, 0.51, 0.54, 0.56, 0.51, 0.65, 0.66, 0.73, 0.66, 0.91, 0.62, 0.47, 0.46, 0.70, 0.77, 0.77, 0.59, 0.45, 0.42, 0.75, 0.92, 0.85, 0.78, 0.86, 0.83, 0.86, 0.90, 0.84, 0.75, 0.77, 0.70, 0.92, 0.80, 0.83, 0.86, 0.91, 0.88, 0.88, 0.81, 0.81, 0.76, 0.80, 0.77, 0.81, 0.74, 0.72, 0.78, 0.90, 0.85, 0.79, 0.74, 0.86, 0.85, 0.83, 0.77, 0.85, 0.86, 0.78, 0.67, 0.56, 0.52, 0.51, 0.69, 0.61, 0.51, 0.51, 0.47, 0.46, 0.46, 0.47, 0.43, 0.36, 0.36, 0.37, 0.40, 0.42, 0.41, 0.40, 0.38, 0.90, 0.60, 0.41, 0.37, 0.42, 0.37, 0.32, 0.71, 0.61, 0.39, 0.38, 0.90, 0.79, 0.70, 0.65, 0.58, 0.64, 0.80, 0.76, 0.65, 0.56, 0.52, 0.51, 0.50, 0.54, 0.61, 0.58, 0.57, 0.56, 0.58, 0.56, 0.60, 0.82, 0.70, 0.61, 0.62, 0.59, 0.71, 0.84, 0.86, 0.85, 0.86, 0.89, 0.79, 0.60, 0.55, 0.72, 0.84, 0.66, 0.58, 0.58, 0.53, 0.61, 0.86, 0.89, 0.83, 0.73, 0.84, 0.85, 0.77, 0.78, 0.82, 0.81, 0.61, 0.83, 0.87, 0.91, 0.90, 0.76, 0.55, 0.48, 0.66, 0.84, 0.76, 0.89, 0.79, 0.74, 0.79, 0.81, 0.72, 0.74, 0.86, 0.84, 0.86, 0.82, 0.82, 0.77, 0.78, 0.81, 0.74, 0.73, 0.59, 0.51, 0.47, 0.44, 0.49, 0.49, 0.48, 0.48, 0.45, 0.42, 0.43, 0.38, 0.38, 0.74, 0.47, 0.80],
        [0.61, 0.57, 0.62, 0.60, 0.88, 0.68, 0.49, 0.39, 0.31, 0.28, 0.42, 0.60, 0.52, 0.49, 0.37, 0.33, 0.26, 0.24, 0.75, 0.46, 0.31, 0.25, 0.28, 0.23, 0.21, 0.41, 0.29, 0.23, 0.21, 0.54, 0.33, 0.24, 0.88, 0.82, 0.48, 0.31, 0.25, 0.22, 0.21, 0.23, 0.35, 0.27, 0.71, 0.75, 0.58, 0.47, 0.50, 0.63, 0.53, 0.54, 0.61, 0.58, 0.63, 0.62, 0.69, 0.50, 0.38, 0.49, 0.35, 0.30, 0.88, 0.86, 0.68, 0.63, 0.63, 0.61, 0.62, 0.57, 0.58, 0.61, 0.62, 0.63, 0.66, 0.70, 0.65, 0.73, 0.60, 0.56, 0.53, 0.53, 0.44, 0.38, 0.91, 0.79, 0.71, 0.77, 0.86, 0.78, 0.80, 0.79, 0.60, 0.55, 0.48, 0.47, 0.44, 0.48, 0.54, 0.78, 0.81, 0.82, 0.78, 0.74, 0.60, 0.61, 0.58, 0.60, 0.58, 0.54, 0.48, 0.46, 0.42, 0.37, 0.33, 0.49, 0.37, 0.31, 0.73, 0.81, 0.53, 0.35, 0.28, 0.25, 0.23, 0.22, 0.35, 0.28, 0.24, 0.22, 0.22, 0.21, 0.20, 0.65, 0.38, 0.27, 0.23, 0.24, 0.22, 0.21, 0.40, 0.29, 0.25, 0.36, 0.41, 0.28, 0.27, 0.92, 0.63, 0.36, 0.32, 0.28, 0.23, 0.22, 0.88, 0.85, 0.92, 0.90, 0.80, 0.74, 0.54, 0.82, 0.76, 0.60, 0.55, 0.53, 0.57, 0.56, 0.58, 0.55, 0.52, 0.52, 0.53, 0.53, 0.53, 0.50, 0.52, 0.49, 0.50, 0.52, 0.49, 0.44, 0.60, 0.54, 0.69, 0.67, 0.64, 0.46, 0.43, 0.92, 0.90, 0.76, 0.69, 0.45, 0.36, 0.32, 0.32, 0.77, 0.77, 0.70, 0.60, 0.59, 0.55, 0.52, 0.52, 0.54, 0.58, 0.51, 0.46, 0.72, 0.71, 0.66, 0.55, 0.50, 0.54, 0.55, 0.50, 0.51, 0.49, 0.42, 0.37, 0.33, 0.43, 0.47, 0.50, 0.49, 0.57, 0.51, 0.52, 0.58, 0.58, 0.62, 0.64, 0.70, 0.54, 0.44, 0.36, 0.30, 0.31, 0.59, 0.57, 0.39, 0.30, 0.26, 0.25, 0.23, 0.22, 0.22, 0.21, 0.21, 0.20, 0.20, 0.20, 0.21, 0.20, 0.20, 0.22, 0.21, 0.20, 0.20, 0.20, 0.20, 0.20, 0.21, 0.20, 0.20, 0.30, 0.92, 0.92, 0.92, 0.73, 0.56, 0.46, 0.47, 0.53, 0.54, 0.54, 0.51, 0.45, 0.57, 0.56, 0.52, 0.50, 0.53, 0.47, 0.52, 0.52, 0.49, 0.56, 0.50, 0.53, 0.61, 0.49, 0.64, 0.65, 0.79, 0.80, 0.73, 0.81, 0.72, 0.53, 0.41, 0.86, 0.85, 0.76, 0.81, 0.72, 0.74, 0.82, 0.90, 0.92, 0.82, 0.68, 0.73, 0.79, 0.68, 0.73, 0.64, 0.57, 0.43, 0.52, 0.69, 0.65, 0.64, 0.85, 0.90, 0.83, 0.61, 0.79, 0.71, 0.65, 0.58, 0.63, 0.67, 0.66, 0.70, 0.82, 0.85, 0.72, 0.70, 0.86, 0.82, 0.75, 0.78, 0.71, 0.64, 0.72, 0.72, 0.56, 0.43, 0.36, 0.43, 0.44, 0.49, 0.43, 0.41, 0.34, 0.31, 0.26, 0.24, 0.70, 0.44, 0.61]
    ]
    static let loopSeconds = 15.80
    static var durations: [Double] { patterns.map { _ in loopSeconds } }

    func makeNSView(context: Context) -> NSView {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: Self.width, height: Self.height))
        v.wantsLayer = true
        for i in 0..<Self.count {
            let bar = CALayer()
            bar.backgroundColor = colors[i % colors.count].cgColor   // its slice of the artwork, like Now Playing
            bar.cornerRadius = Self.barWidth / 2
            bar.frame = CGRect(x: CGFloat(i) * (Self.barWidth + Self.gap), y: 0,
                               width: Self.barWidth, height: Self.height)
            bar.anchorPoint = CGPoint(x: 0.5, y: 0.5)   // grows up and down from the middle
            v.layer?.addSublayer(bar)
        }
        WaveformDriver.shared.attach(v)
        return v
    }

    static func dismantleNSView(_ v: NSView, coordinator: ()) { WaveformDriver.shared.detach(v) }

    /// Looping idle rhythm for one bar (used when live audio levels aren't available).
    static func idleAnimation(_ i: Int) -> CAAnimation {
        // The bar's height itself (not a stretch, which squashed its round ends flat).
        let a = CAKeyframeAnimation(keyPath: "bounds.size.height")
        a.values = patterns[i % patterns.count].map { $0 * Double(height) }
        a.duration = durations[i % patterns.count]
        if i >= patterns.count { a.timeOffset = loopSeconds / 2 }     // the sixth bar: the first recording, half a loop on
        a.repeatCount = .infinity
        // Each move eases in and out, like a bar bouncing to the beat (not a slow drift).
        a.calculationMode = .linear                                  // recorded readings, played as they came
        a.timeOffset = 0                              // keep the bars in step, as recorded
        // 20 frames a second (recorded at ~23): each frame of the island costs WindowServer a lot.
        a.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 20, preferred: 20)
        a.isRemovedOnCompletion = false
        return a
    }

    func updateNSView(_ v: NSView, context: Context) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.4)          // fade to the new song's colour
        for (i, bar) in (v.layer?.sublayers ?? []).enumerated() { bar.backgroundColor = colors[i % colors.count].cgColor }
        CATransaction.commit()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        CGSize(width: Self.width, height: Self.height)
    }
}

/// Single line of text that, when too long to fit, scrolls continuously from right to left like a
/// ticker: the title slides out to the left while a copy follows it in from the right, with a short
/// pause each time the start comes round. Soft faded edges. Pure Core Animation, no app CPU.
struct Marquee: NSViewRepresentable {
    let text: String
    let font: NSFont
    let color: NSColor
    let width: CGFloat
    var alignRight = false
    var alwaysScroll = false               // scroll even when the text fits (used for the artist)
    var speed: CGFloat = 30                // points per second

    private var height: CGFloat { ceil(font.ascender - font.descender) + 2 }
    private let gap: CGFloat = 28          // space between the end of the title and its next copy
    private let fadeWidth: CGFloat = 10    // soft edge; scrolling text starts just inside it

    func makeNSView(context: Context) -> NSView {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        v.wantsLayer = true
        v.layer?.masksToBounds = true
        let strip = CALayer()                         // holds the title and its follow-on copy
        for _ in 0..<2 {
            let t = CATextLayer()
            t.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
            t.truncationMode = .none
            strip.addSublayer(t)
        }
        v.layer?.addSublayer(strip)
        configure(v)
        return v
    }

    func updateNSView(_ v: NSView, context: Context) { configure(v) }

    private func configure(_ v: NSView) {
        guard let strip = v.layer?.sublayers?.first,
              let first = strip.sublayers?.first as? CATextLayer,
              let copy = strip.sublayers?.last as? CATextLayer else { return }
        let attributed = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        if (first.string as? NSAttributedString)?.isEqual(to: attributed) == true { return }   // unchanged

        strip.removeAllAnimations()
        let size = attributed.size()
        let textWidth = ceil(size.width)
        let scrolls = alwaysScroll || textWidth > width
        // Short text: space the copy so only one is in view at a time, like a ticker.
        let spacing = max(gap, width - fadeWidth - textWidth + gap)
        let y = (height - size.height) / 2 - 1

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        first.string = attributed
        copy.string = attributed
        first.frame = CGRect(x: 0, y: y, width: textWidth, height: size.height + 2)
        copy.frame = CGRect(x: textWidth + spacing, y: y, width: textWidth, height: size.height + 2)
        copy.isHidden = !scrolls
        let startX: CGFloat = scrolls ? fadeWidth : (alignRight ? width - textWidth : 0)
        strip.frame = CGRect(x: startX, y: 0, width: textWidth * 2 + spacing, height: height)
        CATransaction.commit()

        guard scrolls else { v.layer?.mask = nil; return }

        // Soft fade at both edges while scrolling.
        let fade = CAGradientLayer()
        fade.frame = CGRect(x: 0, y: 0, width: width, height: height)
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        let edge = Double(min(fadeWidth / width, 0.2))
        fade.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        fade.locations = [0, NSNumber(value: edge), NSNumber(value: 1 - edge), 1]
        v.layer?.mask = fade

        // Pause with the title's start visible, then glide one full title-length to the left;
        // the copy then sits exactly where the title started, so the loop is seamless.
        let distance = textWidth + spacing
        let pause = 1.4
        let travel = Double(distance / speed)
        let a = CAKeyframeAnimation(keyPath: "transform.translation.x")
        a.values = [0, 0, -distance]
        a.keyTimes = [0, NSNumber(value: pause / (pause + travel)), 1]
        a.timingFunctions = [CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .linear)]
        a.duration = pause + travel
        a.repeatCount = .infinity
        a.isRemovedOnCompletion = false
        strip.add(a, forKey: "marquee")
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        CGSize(width: width, height: height)
    }
}

/// Moves the waveform bars: live from audio levels when available, idle loop otherwise.
/// Every set of bars on screen is driven (closed island, hover peek, open island). Driving only
/// the newest set froze the bars whenever SwiftUI brought an older set back during a quick
/// hover or open/close.
final class WaveformDriver {
    static let shared = WaveformDriver()
    private var views: [Weak] = []
    private(set) var live = false

    private final class Weak { weak var view: NSView?; init(_ v: NSView) { view = v } }
    private var allBars: [[CALayer]] {
        views.compactMap { $0.view?.layer?.sublayers }
    }
    /// Only bars actually on screen (a fading-out or hidden copy needs no updates).
    private var visibleBars: [[CALayer]] {
        views.compactMap { w -> [CALayer]? in
            guard let v = w.view, v.window != nil, !v.isHiddenOrHasHiddenAncestor else { return nil }
            return v.layer?.sublayers
        }
    }

    func attach(_ view: NSView) {
        silent = OutputSilence.shared.isSilent    // bars just appeared (play pressed): as it is now
        views.removeAll { $0.view == nil || $0.view === view }
        views.append(Weak(view))
        apply(view.layer?.sublayers ?? [])
    }

    func detach(_ view: NSView) { views.removeAll { $0.view == nil || $0.view === view } }

    func setLive(_ on: Bool) {
        guard on != live else { return }
        live = on
        allBars.forEach(apply)
    }

    /// Not listening (Live Music Bars off) but the song is ending or just starting: rest as still
    /// dots instead of the idle motion.
    private(set) var resting = false
    func setResting(_ on: Bool) {
        guard on != resting else { return }
        resting = on
        allBars.forEach(apply)
    }

    /// The Mac is muted or at volume 0: nothing can be heard, so the bars rest as still dots —
    /// also in the moment between pressing play and the listener starting (no idle bounce).
    private(set) var silent = false
    /// How long a bar glides to a new reading: a little longer than the 33 ms between readings, and as
    /// fast as Now Playing's bars rise (~50 ms; 70 ms rose ~20 ms behind them, measured with test tones).
    static let glideTime = 0.05
    var light = false            // Settings: Lighter bars on battery (half the readings)
    /// Each bar's last glide (start height, end height, when it began), to know where it is on screen.
    private var glides: [ObjectIdentifier: (from: CGFloat, to: CGFloat, start: CFTimeInterval)] = [:]

    /// The bar's height on screen now: along its ease-out glide, or where it was set if something
    /// else moved it since (resting, the idle loop).
    private func onScreenScale(_ bar: CALayer, at now: CFTimeInterval) -> CGFloat {
        let model = bar.bounds.height / MusicBars.height
        guard let g = glides[ObjectIdentifier(bar)], abs(g.to - model) < 0.0001,
              bar.animation(forKey: "glide") != nil else { return model }
        let t = min(max((now - g.start) / Self.glideTime, 0), 1)
        let eased = 1 - (1 - t) * (1 - t)                // close to Core Animation's ease-out
        return g.from + (g.to - g.from) * CGFloat(eased)
    }

    /// Test hook "glidecheck": how far the worked-out heights are from what Core Animation draws, and
    /// how many bars are mid-glide (a glide that does nothing would show 0 moving).
    func glideCheck() -> String {
        let now = CACurrentMediaTime()
        var diffs: [CGFloat] = [], moving = 0
        for bars in visibleBars {
            for bar in bars {
                guard let drawn = bar.presentation()?.bounds.height else { continue }
                let shown = drawn / MusicBars.height
                diffs.append(abs(onScreenScale(bar, at: now) - shown))
                if abs(shown - bar.bounds.height / MusicBars.height) > 0.01 { moving += 1 }
            }
        }
        guard !diffs.isEmpty else { return "no bars" }
        return String(format: "bars %d · mid-glide %d · worked-out vs drawn: avg %.3f, max %.3f", diffs.count, moving,
                      diffs.reduce(0, +) / CGFloat(diffs.count), diffs.max() ?? 0)
    }

    func setSilent(_ on: Bool) {
        guard on != silent else { return }
        silent = on
        allBars.forEach(apply)
    }

    /// The song is still loading (YouTube Music on a slow connection): nothing to hear yet, so the
    /// bars rest as still dots instead of bouncing over the silence.
    private(set) var loading = false
    func setLoading(_ on: Bool) {
        guard on != loading else { return }
        loading = on
        allBars.forEach(apply)
    }

    private func apply(_ bars: [CALayer]) {
        for (i, bar) in bars.enumerated() {
            if live && !loading {
                bar.removeAnimation(forKey: "wave")
            } else if resting || silent || loading {
                bar.removeAnimation(forKey: "wave")
                CATransaction.begin(); CATransaction.setAnimationDuration(0.5)
                bar.bounds.size.height = MusicBars.height * 0.125        // settle to a round dot
                CATransaction.commit()
            } else if bar.animation(forKey: "wave") == nil {
                bar.bounds.size.height = MusicBars.height
                bar.add(MusicBars.idleAnimation(i), forKey: "wave")
            }
        }
    }

    /// Levels 0…1 for each bar, ~30 times a second.
    func show(_ levels: [Float]) {
        guard live, !loading else { return }     // loading: the bars rest (see apply)
        if levels.count > 1 { SongRingView.beat(max(levels[0], levels[1])) }     // the two bass bars
        let sets = visibleBars
        guard !sets.isEmpty else { return }
        // Glide smoothly from where each bar is now to the new reading, at up to 60 fps. (Without it,
        // or capped at 30 fps or 20 readings a second, the bars looked jerky; a plain implicit glide ran
        // at the display's full 120 Hz on ProMotion — costly.)
        let now = CACurrentMediaTime()
        // Bars come and go (open, closed, a new song): forget the glides of ones no longer shown.
        if glides.count > 40 {
            let shown = Set(sets.flatMap { $0 }.map(ObjectIdentifier.init))
            glides = glides.filter { shown.contains($0.key) }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bars in sets {
            for (i, bar) in bars.enumerated() where i < levels.count {
                // Like Now Playing: a round dot (the bar's width, 12.5% of its height) up to full height.
                let scale = CGFloat(0.125 + 0.875 * min(max(levels[i], 0), 1))
                // Where the bar is on screen right now, worked out from the glide Island last gave it
                // (asking Core Animation, presentation(), for 5 bars each reading was most of the
                // bars' cost). Under half a pixel of change (16 pt bar): not worth a redraw.
                let from = onScreenScale(bar, at: now)
                if abs(from - scale) < 0.025 { continue }
                // The height itself changes (a stretch squashed the round ends flat).
                bar.bounds.size.height = MusicBars.height * scale
                glides[ObjectIdentifier(bar)] = (from, scale, now)
                let glide = CABasicAnimation(keyPath: "bounds.size.height")
                glide.fromValue = MusicBars.height * from
                glide.toValue = MusicBars.height * scale
                glide.duration = light ? Self.glideTime * 2 : Self.glideTime
                glide.timingFunction = CAMediaTimingFunction(name: .easeOut)
                glide.preferredFrameRateRange = light ? CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
                    : CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
                bar.add(glide, forKey: "glide")
            }
        }
        CATransaction.commit()
    }
}

/// Listens to the music app's audio (macOS Core Audio process tap; asks once for permission),
/// splits it into 6 frequency bands with an FFT, and reports smoothed levels. Nothing is recorded:
/// each block of samples is measured and thrown away.
final class AudioLevelTap {
    /// Real sound has come through since Island started: System Audio Recording is allowed (Settings → Permissions).
    static var heardSound = false
    var onLevels: (([Float]) -> Void)?

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "island.audiotap", qos: .userInteractive)
    private(set) var bundleID: String?

    // Analysis state (touched only on `queue`)
    /// 2048 samples (~43 ms): what Now Playing's bars use, by their bass (1024 let the two bass bars bleed
    /// into each other) and their ~50 ms rise.
    private let n = 2048
    private let log2n: vDSP_Length = 11
    private lazy var fft = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
    private lazy var window: [Float] = {
        var w = [Float](repeating: 0, count: n)
        vDSP_hann_window(&w, vDSP_Length(n), Int32(vDSP_HANN_NORM))
        return w
    }()
    private var samples: [Float] = []
    private var sampleRate: Double = 48_000
    private var ceilingDB = [Float](repeating: -40, count: 5)   // recent loudest, per band
    private var averageDB = [Float](repeating: -60, count: 5)   // slower running average (for beats)
    private var smoothed = [Float](repeating: 0, count: 5)
    private var quietRun = 1_000                // silent readings in a row (a fresh start counts as long silence)

    /// When the next reading may go to the bars. Sound arrives in chunks every ~21 ms, each giving two
    /// readings at once; a plain "33 ms since the last" let only every other chunk through (~23 a second).
    /// Going by a schedule sends the newest reading of a chunk when it's due: ~30 a second, evenly.
    private var nextSend: TimeInterval = 0          // Mac uptime: never jumps when the clock is set back
    private var pendingDisplay: [Float]?
    /// The bars wait this long before showing a reading: the tap hears the music as it leaves the app,
    /// but Bluetooth headphones play it ~170 ms later. Set from the output device on start and each second.
    private var delay: TimeInterval = 0
    /// When the last reading is due on screen (on `queue`): a later one is never due before it, so a
    /// shorter wait (AirPods leaving call mode) can't show older readings after newer ones.
    private var lastDue = DispatchTime.now()
    /// Counts starts (main thread; copied to `queue`): readings still waiting from before a restart
    /// (another output, another app) are dropped instead of shown among the new ones.
    private var generation = 0
    private var queueGeneration = 0
    /// The meter is already late by itself (a 1024-frame chunk to arrive, the analysis window, the
    /// smoothing and the bars' 70 ms glide), and on AirPods macOS starts the sound a little early.
    /// Tuned by ear on AirPods Pro: no wait was early, 171 ms and 104 ms late, 51 ms nearly right
    /// but later "delayed more". 140 ms → waits ~31 ms.
    static let ownLag = 0.14
    /// macOS's own Now Playing bars, recorded beside Island's (AirPods Pro), showed each sound a little
    /// after Island did: the bars wait that much more, so they move with Apple's.
    static let nowPlayingLag = 0.04
    /// What the bars wait now (for `./test.sh status`), and a fake output delay for `./test.sh latency:<ms>`.
    private(set) var waitNow: TimeInterval = 0
    private(set) var analyses = 0, sent = 0, delivered = 0, dropped = 0   // for `./test.sh status`
    var latencyOverride: TimeInterval?

    /// Reads the output's delay again and changes the wait if it moved. Called on start and each second
    /// while running: AirPods switching to call mode (an app using their microphone) keep the same
    /// output but change their delay, which no output-change event reports. A few property reads, no sound.
    func updateDelay(force: Bool = false) {
        let wait = max(0, (latencyOverride ?? outputLatency(defaultOutputID())) - Self.ownLag) + Self.nowPlayingLag
        guard force || abs(wait - waitNow) > 0.005 else { return }
        waitNow = wait
        if force { queue.sync { self.delay = wait } } else { queue.async { self.delay = wait } }
    }

    /// Note: while this tap runs, macOS treats Bluetooth headphones as busy, so AirPods don't
    /// switch to another device automatically (you chose live bars over that; use the
    /// "Move to iPhone" banner). ScreenCaptureKit avoided it but was removed: it keeps a screen
    /// capture running.
    var isRunning: Bool { procID != nil || fromTab }
    /// YouTube Music in Brave: the bars come from the extension measuring that tab alone (other Brave
    /// tabs don't move them). If its readings stop for a second, back to listening to all of Brave.
    private(set) var fromTab = false
    private var tabSince = Date.distantPast
    /// The tab's readings sit on another loudness scale than the tap's: on a switch, the bars' memory
    /// of the recent loudest and the running average start again from the first reading (on `queue`).
    private var scaleIsTab: Bool?
    private var rescale = false
    private func noteScale(tab: Bool) {
        queue.sync { if self.scaleIsTab != tab { self.scaleIsTab = tab; self.rescale = true } }
    }
    // Diagnostics for `./test.sh status`
    private(set) var callbacks = 0
    private(set) var lastShape = ""
    private(set) var startLog = ""

    @discardableResult
    func start(bundleID: String) -> Bool {
        // Starting afresh (a song starts): wait for the tab if it measured lately. Already running (the
        // 2 s check, a refresh): follow only readings that are coming now, so a silent tab falls back.
        let tab = bundleID == MusicPlayers.brave && (BraveLink.shared.levelsFresh || (!isRunning && BraveLink.shared.tabMeasures))
        if isRunning && self.bundleID == bundleID && fromTab == tab { return true }
        stop()
        self.bundleID = bundleID
        if tab { return startFromTab() }
        noteScale(tab: false)

        // Tap only the music app's own processes (e.g. Spotify + its helpers), so system
        // sounds don't move the bars. Fall back to all audio if they can't be found.
        let processes = audioProcesses(bundlePrefix: bundleID)
        startLog = "procs=\(processes.count)"
        // Not making sound yet (just launched): try again shortly rather than listening to everything.
        guard !processes.isEmpty else { self.bundleID = nil; return false }
        let desc = CATapDescription(stereoMixdownOfProcesses: processes)
        desc.uuid = UUID()
        desc.muteBehavior = .unmuted
        desc.isPrivate = true
        var tap = AudioObjectID(kAudioObjectUnknown)
        let tapStatus = AudioHardwareCreateProcessTap(desc, &tap)
        startLog += " tap=\(tapStatus)"
        guard tapStatus == noErr else { return false }
        tapID = tap

        // The meter only needs a clock. Use the Mac's built-in speakers (silently — nothing is
        // played) rather than the current output: clocking from the AirPods kept them "in use"
        // by the Mac, which stopped them switching to the iPhone automatically.
        guard let outputUID = builtInOutputUID() ?? defaultOutputUID() else { stop(); return false }
        startLog += " clock=\(outputUID.contains("BuiltIn") ? "built-in" : "output")"
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Island Level Meter",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: false,
                                               kAudioSubTapUIDKey: desc.uuid.uuidString]],
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        let aggStatus = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &agg)
        startLog += " agg=\(aggStatus)"
        guard aggStatus == noErr else { stop(); return false }
        aggregateID = agg

        var rate = Float64(48_000)
        var size = UInt32(MemoryLayout<Float64>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        if AudioObjectGetPropertyData(agg, &addr, 0, nil, &size, &rate) == noErr { sampleRate = rate }

        var proc: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&proc, agg, queue) { [weak self] _, input, _, _, _ in
            self?.consume(input)
        }
        guard status == noErr, let proc else { stop(); return false }
        procID = proc
        // Bigger chunks than the default = fewer wake-ups of macOS's sound service; 1024 still gives the bars 30 readings/s.
        var frames: UInt32 = 1024        // ~47 chunks/s → the bars get their full 30 readings a second
        var fAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyBufferFrameSize,
                                               mScope: kAudioObjectPropertyScopeGlobal,
                                               mElement: kAudioObjectPropertyElementMain)
        AudioObjectSetPropertyData(agg, &fAddr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &frames)
        generation += 1
        let gen = generation
        queue.sync { self.queueGeneration = gen; self.lastDue = .now() }
        updateDelay(force: true)                       // before the first reading, not after
        startLog += String(format: " delay=%.0fms", waitNow * 1000)
        let startStatus = AudioDeviceStart(agg, proc)
        startLog += " start=\(startStatus)"
        guard startStatus == noErr else { stop(); return false }
        return true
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
        if fromTab { fromTab = false; BraveLink.shared.levelSink = nil }
        bundleID = nil
        queue.async {
            self.samples.removeAll()
            self.pendingDisplay = nil                  // a reading from before the stop never goes out
            self.smoothed = [Float](repeating: 0, count: 5)
            self.averageDB = [Float](repeating: -60, count: 5)
            self.quietRun = 1_000
        }
    }

    // MARK: Audio thread

    private func consume(_ input: UnsafePointer<AudioBufferList>) {
        feed(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)))
    }

    /// Mixes any buffer layout (interleaved, or one buffer per channel) down to mono and analyses it.
    private func feed(_ list: UnsafeMutableAudioBufferListPointer) {
        let _u = Usage.begin("liveBars"); defer { Usage.end(_u) }
        callbacks += 1
        if callbacks % 200 == 1 {
            lastShape = "buffers=\(list.count) " + list.map { "ch\($0.mNumberChannels)/\($0.mDataByteSize)B" }.joined(separator: ",")
        }
        guard let first = list.first, first.mData != nil else { return }
        let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / max(Int(first.mNumberChannels), 1)
        var total = 0
        var mix = [Float](repeating: 0, count: frames)
        for buf in list {
            guard let data = buf.mData else { continue }
            let ch = max(Int(buf.mNumberChannels), 1)
            let ptr = data.assumingMemoryBound(to: Float.self)
            for f in 0..<frames { for c in 0..<ch { mix[f] += ptr[f * ch + c] } }
            total += ch
        }
        if total > 1 { for f in 0..<frames { mix[f] /= Float(total) } }
        samples.append(contentsOf: mix)
        while samples.count >= n {
            analyze(Array(samples.prefix(n)))
            samples.removeFirst(n / 4)        // 75% overlap → ~94 analyses/s at 48 kHz
        }
        sendIfDue()
    }

    /// The chunk's newest reading, if one is due (30 a second; a chunk early by under half its length counts).
    /// Tried 20 to save WindowServer work (each frame of the island over the menu bar costs it a fixed,
    /// large amount), but the bars looked jerky even with a glide: 30 it stays.
    private func sendIfDue() {
        let now = ProcessInfo.processInfo.systemUptime
        guard let display = pendingDisplay, now >= nextSend - 0.011 else { return }
        pendingDisplay = nil
        nextSend = max(nextSend + 1.0 / 30, now)
        // Shown when you hear it, not when the app sends it (AirPods ~170 ms later), and in order.
        let due = max(DispatchTime.now() + delay, lastDue)
        lastDue = due
        let gen = queueGeneration
        sent += 1
        DispatchQueue.main.asyncAfter(deadline: due) { [weak self] in
            guard let self else { return }
            guard gen == self.generation, self.isRunning else { self.dropped += 1; return }
            self.delivered += 1
            self.onLevels?(display)
        }
    }

    /// Test hook "recordraw": 12 s of each band's raw loudness (dB, before any smoothing), so different
    /// bar settings can be tried on the same music. Written to Island.noindex/raw.txt.
    private var raw: [String]?
    func recordRaw() { queue.async { self.raw = [] } }

    private func analyze(_ block: [Float]) {
        guard let fft else { return }
        analyses += 1
        var windowed = [Float](repeating: 0, count: n)
        vDSP_vmul(block, 1, window, 1, &windowed, 1, vDSP_Length(n))
        var real = [Float](repeating: 0, count: n / 2)
        var imag = [Float](repeating: 0, count: n / 2)
        var mags = [Float](repeating: 0, count: n / 2)
        real.withUnsafeMutableBufferPointer { rp in
            imag.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { wp in
                    wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: n / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(n / 2))
                    }
                }
                vDSP_fft_zrip(fft, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &mags, 1, vDSP_Length(n / 2))
            }
        }

        // Silence gate: below about -50 dBFS there's no music to show (between songs, quiet
        // intros). Without this the auto-gain would blow background hiss up to full height.
        var rms: Float = 0
        vDSP_rmsqv(block, 1, &rms, vDSP_Length(n))
        let silent = rms < 0.003

        // Six bands exactly as macOS's Now Playing bars take them (measured with test tones, played and
        // recorded): FFT slices (23 Hz each at 48 kHz) with hard edges, each bar adding up its slices'
        // magnitudes. Bar 1 ≈ up to 63 Hz, 2 ≈ 63–170, 3 ≈ 170–530, 4 ≈ 530–1600, 5 ≈ 1.6–4.8 kHz,
        // 6 ≈ 4.8–10 kHz; nothing above 10 kHz counts. Calibrated so each bar is as tall as Now
        // Playing's for the same tone (its higher bars sit a little lower).
        let binHz = sampleRate / Double(n)
        var dbs = [Float](repeating: 0, count: 6)
        defer {
            if raw != nil {
                raw!.append((silent ? "1," : "0,") + dbs.map { String(format: "%.2f", $0) }.joined(separator: ","))
                if raw!.count >= 1080 {                    // ~12 s at ~90 analyses a second
                    try? raw!.joined(separator: "\n").write(to: URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Island.noindex/raw.txt"),
                                                         atomically: true, encoding: .utf8)
                    raw = nil
                }
            }
        }
        var amps = [Float](repeating: 0, count: n / 2)
        var count = Int32(n / 2)
        vvsqrtf(&amps, mags, &count)                         // magnitudes, not powers
        for b in 0..<6 {
            let lo = max(1, Int((Self.npEdges[b] / binHz).rounded())), hi = min(n / 2, max(lo + 1, Int((Self.npEdges[b + 1] / binHz).rounded())))
            var sum: Float = 0
            vDSP_sve(Array(amps[lo..<hi]), 1, &sum, vDSP_Length(hi - lo))
            dbs[b] = 20 * log10(sum + 1e-9) - Self.npCalibration[b]   // dB of a sine at full scale = 0
        }
        process(dbs, silent: silent)
    }

    /// macOS's Now Playing bars, measured by playing test tones and recording them: slice edges (Hz) of
    /// the six bars, and dB per bar so a −12 dB tone stands as tall as on Now Playing.
    static let npEdges: [Double] = [16, 63, 170, 530, 1_600, 4_800, 10_000]
    static let npCalibration: [Float] = [65.8, 68.4, 70.5, 71.2, 72.8, 74.9]
    /// The Brave tab's readings (the browser's analyser: Blackman window, |X|/N) for the same tone read
    /// this many dB from Island's own, per range (worked out with test tones through both).
    static let tabCalibration: [Float] = [-11.8, -8.7, -6.3, -5.7, -4.1, -1.9]
    /// Height on Now Playing's scale: full at 0 dB, on a square curve from −46 dB, so quiet sounds still
    /// lift the bars as they do on Now Playing (from −40 they stayed at the dot; measured against it).
    /// Its bars rise in ~50 ms and fall in ~60 ms with no other smoothing.
    static func npLevel(_ db: Float) -> Float { let x = min(max((db + 46) / 46, 0), 1); return x * x }

    /// One reading's band loudness (dB) → the bars.
    private func process(_ dbs: [Float], silent: Bool, nowPlaying: Bool = true) {
        if nowPlaying {
            // Listening to the app: Now Playing's way (above), on the bars' full height.
            let levels = (0..<6).map { silent ? 0 : Self.npLevel(dbs[$0]) }
            // The highest of the ~3 readings between two frames, so a quiet sound that dips for one
            // reading doesn't drop its bar to the dot (Now Playing's bars stay lit through those).
            if let held = pendingDisplay, held.count == 6 { pendingDisplay = zip(held, levels).map { max($0, $1) } }
            else { pendingDisplay = levels }
            return
        }
        // An older extension's readings (five ranges, a different scale): each bar inside a moving 28 dB
        // window under its recent peak, as before; its bass shows on both bass bars.
        var levels = [Float](repeating: 0, count: 5)
        if rescale, !silent { rescale = false; ceilingDB = dbs; averageDB = dbs }
        // Music starting (first sound, or back after half a second of silence): start each bar's average
        // here and its peak a little above, so the bars build up instead of all jumping to the top.
        if silent { quietRun += 1 } else {
            if quietRun > 45 { for b in 0..<5 { averageDB[b] = dbs[b]; ceilingDB[b] = max(ceilingDB[b], dbs[b] + 6) } }
            quietRun = 0
        }
        for b in 0..<5 {
            let db = dbs[b]
            var level: Float = 0
            if !silent {
                ceilingDB[b] = max(db, ceilingDB[b] - 0.03)          // peak falls ~2.7 dB/s
                averageDB[b] += (db - averageDB[b]) * 0.05           // ~0.2 s average
                level = min(max((db - (ceilingDB[b] - 28)) / 28, 0), 1)
                level = pow(level, 2.0)                             // quiet parts low, hits high
                // Beat kick: a sudden jump above the running average pushes the bar up extra.
                let jump = db - averageDB[b]
                if jump > 5 { level = min(1, level + (jump - 5) / 20) }
            }
            let rise: Float = b == 4 ? 0.55 : 0.8, fall: Float = b == 4 ? 0.24 : (b == 0 ? 0.5 : 0.38)
            smoothed[b] = level > smoothed[b] ? smoothed[b] + (level - smoothed[b]) * rise
                                              : smoothed[b] + (level - smoothed[b]) * fall
            levels[b] = smoothed[b]
        }

        // Bar order on screen.
        let order = [0, 0, 1, 2, 3, 4]        // like Apple's: bass on the left, treble on the right
        // On the bars' Now Playing scale (a dot at 12.5%), the same heights as before (20–92%).
        pendingDisplay = order.map { (0.075 + 0.72 * levels[$0]) / 0.875 }      // the newest; sent at ~30 a second
    }

    /// Bars from the Brave tab's own readings (BraveLink), no tap: nothing else Brave plays counts.
    private func startFromTab() -> Bool {
        noteScale(tab: true)
        fromTab = true
        startLog = "tab"
        tabSince = Date()
        generation += 1
        let gen = generation
        queue.sync { self.queueGeneration = gen; self.lastDue = .now() }
        updateDelay(force: true)
        BraveLink.shared.levelSink = { [weak self] readings in
            self?.queue.async {
                guard let self, self.queueGeneration == gen else { return }
                for r in readings {
                    if r.count == 7 {                      // extension 1.8+: Now Playing's six ranges
                        self.analyses += 1
                        let dbs = (0..<6).map { r[$0 + 1] - Self.tabCalibration[$0] }
                        self.process(dbs, silent: r[0] != 0, nowPlaying: true)
                    } else if r.count == 6 {               // an older extension: five ranges, the old way
                        self.analyses += 1
                        self.process(Array(r[1...]), silent: r[0] != 0, nowPlaying: false)
                    }
                }
                self.sendIfDue()
            }
        }
        return true
    }

    /// Tab readings started or stopped: switch between the tab and listening to all of Brave.
    func checkSource() {
        guard isRunning, let b = bundleID, b == MusicPlayers.brave,
              BraveLink.shared.levelsFresh != fromTab else { return }
        // Just started on the tab: give its readings 2 s to come before listening to all of Brave.
        if fromTab, Date().timeIntervalSince(tabSince) < 2 { return }
        start(bundleID: b)
    }

    // MARK: Helpers

    private func audioProcesses(bundlePrefix: String) -> [AudioObjectID] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr
        else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr
        else { return [] }
        return ids.filter { id in
            var a = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID,
                                               mScope: kAudioObjectPropertyScopeGlobal,
                                               mElement: kAudioObjectPropertyElementMain)
            var name: Unmanaged<CFString>?
            var sz = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(id, &a, 0, nil, &sz, &name) == noErr, let n = name else { return false }
            let bundle = n.takeRetainedValue() as String
            if bundle.hasPrefix(bundlePrefix) { return true }
            // A web player (Tunes) plays through a WebKit helper: take the one working for it.
            guard bundle.hasPrefix("com.apple.WebKit") else { return false }
            var pid: pid_t = 0
            var psz = UInt32(MemoryLayout<pid_t>.size)
            var pa = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyPID,
                                                mScope: kAudioObjectPropertyScopeGlobal,
                                                mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(id, &pa, 0, nil, &psz, &pid) == noErr else { return false }
            return ResponsibleApp.bundle(of: pid) == bundlePrefix
        }
    }

    /// UID of the Mac's built-in speakers, if any.
    private func builtInOutputUID() -> String? {
        guard let dev = outputDevices().first(where: { $0.kind == kAudioDeviceTransportTypeBuiltIn }) else { return nil }
        var uid: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(dev.id, &addr, 0, nil, &size, &uid) == noErr, let u = uid else { return nil }
        return u.takeRetainedValue() as String
    }

    private func defaultOutputUID() -> String? {
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr
        else { return nil }
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        addr.mSelector = kAudioDevicePropertyDeviceUID
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &uid) == noErr, let u = uid else { return nil }
        return u.takeRetainedValue() as String
    }
}

/// The music bars' colours, as macOS's Now Playing bars take them (learned from 36 different artworks,
/// Now Playing's bars measured on screen). In OKLab (lightness + colour): each bar's colour is 80% the
/// whole artwork's average and 20% its own slice of it, left to right, at full strength; its lightness
/// is the artwork's own, a touch lighter, kept between 0.69 and 0.80 so dark art still shows, and dark
/// art gets more colour.
/// Island's bars show on screen lighter and paler than the colour they're given (measured on tall bars:
/// L 0.114 + 0.902×, a ×0.705, b ×0.812), so each colour is set to land on Now Playing's once drawn.
func barsColors(for image: NSImage?) -> [NSColor] {
    let white = Array(repeating: NSColor.white, count: MusicBars.count)
    guard let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return white }
    let n = MusicBars.count
    var px = [UInt8](repeating: 0, count: 4 * n)
    guard let ctx = CGContext(data: &px, width: n, height: 1, bitsPerComponent: 8, bytesPerRow: 4 * n,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return white }
    ctx.interpolationQuality = .medium
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: 1))   // each pixel averages one slice
    let slices = (0..<n).map { k in (0..<3).map { Double(px[4 * k + $0]) / 255 } }
    let whole = (0..<3).map { c in slices.map { $0[c] }.reduce(0, +) / Double(n) }
    let w = OKLab.from(srgb: whole)
    let lightness = min(max(w.0 + 0.03, 0.69), 0.80)
    let boost = 1 + 0.8 * max(0, 0.70 - w.0)     // darker art: more colour, as Now Playing does
    return slices.map { sl in
        let s = OKLab.from(srgb: sl)
        let a = boost * (0.8 * w.1 + 0.2 * s.1), b = boost * (0.8 * w.2 + 0.2 * s.2)
        let c = OKLab.toSRGB(((lightness - 0.114) / 0.902, a / 0.705, b / 0.812))
        return NSColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: 1)
    }
}

/// OKLab, a colour space where lightness and colour are separate and evenly spaced to the eye.
enum OKLab {
    private static func lin(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
    private static func gam(_ x: Double) -> Double { let v = x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055; return min(max(v, 0), 1) }
    static func from(srgb c: [Double]) -> (Double, Double, Double) {
        let r = lin(c[0]), g = lin(c[1]), b = lin(c[2])
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }
    static func toSRGB(_ o: (Double, Double, Double)) -> [CGFloat] {
        let l = pow(o.0 + 0.3963377774 * o.1 + 0.2158037573 * o.2, 3)
        let m = pow(o.0 - 0.1055613458 * o.1 - 0.0638541728 * o.2, 3)
        let s = pow(o.0 - 0.0894841775 * o.1 - 1.2914855480 * o.2, 3)
        return [4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s].map { CGFloat(gam($0)) }
    }
}

/// A bright, saturated version of the artwork's average colour (white for black & white art).
func waveformColor(for image: NSImage?) -> NSColor {
    guard let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return .white }
    var px = [UInt8](repeating: 0, count: 4)
    guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .white }
    ctx.interpolationQuality = .medium
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))   // averages the whole image
    let avg = NSColor(srgbRed: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255,
                      blue: CGFloat(px[2]) / 255, alpha: 1)
    var h: CGFloat = 0, sat: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    avg.usingColorSpace(.sRGB)?.getHue(&h, saturation: &sat, brightness: &b, alpha: &a)
    if sat < 0.15 { return NSColor(white: 0.92, alpha: 1) }       // greyscale art → soft white
    return NSColor(hue: h, saturation: min(1, max(0.45, sat * 1.3)), brightness: max(0.85, b), alpha: 1)
}

/// An app's icon without the shortcut-arrow badge: on recent macOS some apps (Safari) are only a
/// symlink in /Applications, and asking for the link's icon adds the arrow.
func appIcon(atPath path: String) -> NSImage { AppIcons.shared.icon(atPath: path) }

/// File size like Finder shows it ("104.9 MB"), but "0 KB" rather than "Zero KB".
func sizeText(_ bytes: Int64) -> String {
    let f = ByteCountFormatter()
    f.countStyle = .file
    f.allowsNonnumericFormatting = false
    return f.string(fromByteCount: bytes)
}

/// Control-button colour that matches the progress bar: the artwork's colour, mixed with white.
func ambientControlColor(_ tint: NSColor) -> NSColor {
    let t = tint.usingColorSpace(.sRGB) ?? .white
    return NSColor(srgbRed: t.redComponent * 0.3 + 0.7, green: t.greenComponent * 0.3 + 0.7,
                   blue: t.blueComponent * 0.3 + 0.7, alpha: 1)       // 30% the song's colour, 70% white
}

/// App icons, kept in memory and thrown away whenever apps change: an app installed, updated or
/// removed in /Applications or ~/Applications, or the icon style switched (Light / Dark / Tinted).
/// Whatever shows an icon then draws the current one, and a newly installed app's icon appears
/// without restarting Island.
final class AppIcons: NSObject {
    static let shared = AppIcons()
    static let changed = Notification.Name("local.island.appIconsChanged")
    private var byPath: [String: NSImage] = [:]
    private var stream: FSEventStreamRef?
    private var pending: DispatchWorkItem?

    /// The icon of the app at `path` (an alias or symlink is followed, so no arrow badge).
    func icon(atPath path: String) -> NSImage {
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        if let i = byPath[real] { return i }
        let i = NSWorkspace.shared.icon(forFile: real)
        byPath[real] = i
        return i
    }

    /// The icon of an installed app, nil while it isn't installed.
    func icon(bundleID: String) -> NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map { icon(atPath: $0.path) }
    }

    func start() {
        let fm = FileManager.default
        let folders = ["/Applications", fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path]
            .filter { fm.fileExists(atPath: $0) }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<AppIcons>.fromOpaque(info).takeUnretainedValue().somethingChanged()
        }, &ctx, folders as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0,
           FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            FSEventStreamStart(stream)
        }
        // Icon style (System Settings → Appearance → Icon & widget style) and Light/Dark mode.
        UserDefaults.standard.addObserver(self, forKeyPath: "AppleIconAppearanceTheme", options: [.new], context: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(somethingChanged),
                                                            name: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil)
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?,
                               context: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async { self.somethingChanged() }
    }

    /// An install or update touches many files at once: wait until it has been quiet for 2 s.
    @objc func somethingChanged() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refresh() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    func refresh() {
        byPath.removeAll()
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
}

/// The music players Island shows. Spotify, Apple Music and Tunes (the web music app in
/// ~/Claude Projects/Tunes: YouTube Music and Spotify on the web) are asked with AppleScript;
/// YouTube Music playing in Brave is reported by the "Island for YouTube Music" extension (BraveLink).
enum MusicPlayers {
    static let scripted: [(app: String, bundle: String)] = [("Spotify", "com.spotify.client"),
                                                              ("Music", "com.apple.Music"),
                                                              ("Tunes", "local.tunes")]
    static let youTubeMusic = "YouTube Music"
    static let brave = "com.brave.Browser"
    static let bundles = scripted.map(\.bundle)
    static func bundle(_ app: String) -> String {
        if app == youTubeMusic { return brave }
        if let b = scripted.first(where: { $0.app == app })?.bundle { return b }
        return AutoPlayer.shared.bundle(for: app) ?? "com.apple.Music"
    }
}

/// The app (bundle ID) responsible for a process: for a WebKit helper, the app whose web page it
/// plays (Safari, Tunes…). macOS's own answer (libsystem), looked up at run time.
enum ResponsibleApp {
    private typealias F = @convention(c) (pid_t) -> pid_t
    private static let fn: F? = dlsym(dlopen(nil, RTLD_NOW), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: F.self) }
    static func bundle(of pid: pid_t) -> String? {
        guard pid > 0, let fn else { return nil }
        let owner = fn(pid)
        return owner > 0 ? NSRunningApplication(processIdentifier: owner)?.bundleIdentifier : nil
    }
}

/// YouTube Music playing in Brave, as the "Island for YouTube Music" extension (brave-extension/)
/// reports it through island-brave-host (brave-host.swift), which Brave starts for that extension
/// only. Island's buttons go back the same way and press YouTube Music's own buttons. Only the song
/// shown on the island passes; nothing is kept or sent anywhere else.
final class BraveLink {
    static let shared = BraveLink()
    private struct State {
        var playing: Bool
        var loading: Bool
        var title, artist, artwork: String
        var position, duration: Double
        var at: Date
        func positionNow(_ now: Date) -> Double { position + (playing && !loading ? now.timeIntervalSince(at) : 0) }
    }
    private let lock = NSLock()
    private var current: State?
    /// Called on the main queue when the song or play/pause changes, or the position jumps (a seek).
    var onChange: (() -> Void)?

    private var goneClear: DispatchWorkItem?

    /// The tab's sound, measured by the extension: readings of [silent 0/1, 6 range dB] (older: 5), ~90 a second
    /// in batches. Goes to the bars while they use the tab (main queue).
    var levelSink: (([[Float]]) -> Void)?
    private var levelsAt = Date.distantPast
    /// Readings came in the last second (the tab plays and the extension can measure it).
    var levelsFresh: Bool { Date().timeIntervalSince(levelsAt) < 1 }
    /// The tab sent readings in the last 10 minutes (not cleared on pause): when a song starts again its
    /// readings follow within a moment, so the bars wait for them instead of listening to all of Brave.
    private var levelsEverAt = Date.distantPast
    /// Test hook "tabreadings:off": ignore the tab's readings, as if the extension stopped measuring.
    var dropReadings = false
    var tabMeasures: Bool { Date().timeIntervalSince(levelsEverAt) < 600 }

    private func levels(_ d: [String: Any]) {
        guard !dropReadings, let rows = d["r"] as? [[NSNumber]] else { return }
        levelsAt = Date(); levelsEverAt = levelsAt
        levelSink?(rows.map { $0.map(\.floatValue) })
    }

    private init() {
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("local.island.ytmusic.state"), object: nil, queue: .main) { [weak self] n in
            guard let json = n.userInfo?["json"] as? String,
                  let d = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] else { return }
            self?.update(d)
        }
        // Brave quitting ends it at once.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            if (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == MusicPlayers.brave {
                self?.update(["state": "stopped"])
            }
        }
    }

    private func update(_ d: [String: Any]) {
        if d["type"] as? String == "levels" { levels(d); return }
        goneClear?.cancel(); goneClear = nil
        // The link closed: Brave puts the extension to sleep while a paused tab sits in the background,
        // and wakes it with the tab's next report (at least once a minute). Keep the song meanwhile;
        // only if nothing comes for 90 s is it gone. A closed tab or Brave quitting clears it at once.
        if d["type"] as? String == "gone" {
            let work = DispatchWorkItem { [weak self] in self?.update(["state": "stopped"]) }
            goneClear = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 90, execute: work)
            return
        }
        let state = d["state"] as? String ?? "stopped"
        let title = d["title"] as? String ?? ""
        let now = Date()
        let new: State? = state == "stopped" || title.isEmpty ? nil :
            State(playing: state == "playing" || state == "loading", loading: state == "loading", title: title, artist: d["artist"] as? String ?? "",
                  artwork: d["artwork"] as? String ?? "",
                  position: (d["position"] as? NSNumber)?.doubleValue ?? 0,
                  duration: (d["duration"] as? NSNumber)?.doubleValue ?? 0, at: now)
        if new?.playing != true { levelsAt = .distantPast }     // not playing: no more readings come
        lock.lock(); let old = current; current = new; lock.unlock()
        var changed = (old == nil) != (new == nil)
        if let o = old, let n = new {
            changed = o.playing != n.playing || o.loading != n.loading || o.title != n.title || o.artist != n.artist || o.artwork != n.artwork
                || abs(n.position - o.positionNow(now)) > 2
        }
        if changed { onChange?() }
    }

    /// YouTube Music is playing in Brave (its sound is then the music, not "other sound").
    var isPlaying: Bool { lock.lock(); defer { lock.unlock() }; return current?.playing == true }

    func nowPlaying() -> NowPlaying? {
        lock.lock(); defer { lock.unlock() }
        guard let s = current else { return nil }
        return NowPlaying(app: MusicPlayers.youTubeMusic, title: s.title, artist: s.artist, isPlaying: s.playing,
                          loading: s.loading, position: s.position, duration: s.duration, fetchedAt: s.at, artworkURL: s.artwork)
    }

    /// Island's AppleScript-style verbs, turned into the extension's commands.
    func send(_ verb: String) {
        var info: [String: Any]
        switch verb {
        case "playpause", "play", "pause": info = ["cmd": verb]
        case "next track": info = ["cmd": "next"]
        case "previous track": info = ["cmd": "previous"]
        case "focus": info = ["cmd": "focus"]
        case _ where verb.hasPrefix("set player position to "):
            guard let v = Double(verb.dropFirst("set player position to ".count)) else { return }
            info = ["cmd": "seek", "value": v]
        default: return
        }
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("local.island.ytmusic.command"), object: nil, userInfo: info, deliverImmediately: true)
    }
}

/// Any other music app, found by itself: macOS's Now Playing (what Control Center shows) names the
/// player and says whether it plays audio or video. Only audio counts, so a video in Safari or
/// QuickTime never becomes "the music"; it stays other sound, which pauses the music as before.
/// Spotify, Apple Music, Tunes and YouTube Music in Brave keep their own readers; this adds the rest
/// (Cog, VLC playing a song, Podcasts, Vox…). Since macOS 15.4 only Apple's own programs may read Now
/// Playing, so a small library (nowplaying-helper.swift) runs inside Apple's perl and talks to Island
/// over a pipe. If a macOS update stops that, only this goes; everything else works as before.
final class AutoPlayer {
    static let shared = AutoPlayer()
    private struct State {
        var bundle, name, title, artist, album, artID: String
        var duration, elapsed, rate: Double
        var at: Date
        var playing: Bool { rate > 0 }
        func positionNow(_ now: Date) -> Double { min(duration > 0 ? duration : .infinity, elapsed + (playing ? now.timeIntervalSince(at) * rate : 0)) }
    }
    private let lock = NSLock()
    private var current: State?
    private var art: NSImage?
    /// Now Playing names this player right now, so commands reach it (not while a video has taken over).
    private var addressable = false
    /// Called on the main queue when the song, play/pause or picture changes, or the position jumps.
    var onChange: (() -> Void)?
    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var failures: [Date] = []
    private(set) var status = "off"                 // for ./test.sh status
    private let queue = DispatchQueue(label: "island.autoplayer")
    /// Settings → Music → Other music apps (on unless turned off).
    /// Settings: Other music apps, and Show music (no music shown: nothing to find it for).
    private var wanted: Bool {
        let d = UserDefaults.standard
        let on = { (k: String) in d.object(forKey: k) as? Bool ?? true }
        return on("findMusicApps") && (on("showMusic") || on("pauseOnDisconnect") || on("pauseForOtherAudio"))
    }
    private let pidLock = NSLock()
    private var runningPID: pid_t?
    /// The helper's process id while it runs (Settings shows its CPU and memory).
    var helperPID: pid_t? { pidLock.lock(); defer { pidLock.unlock() }; return runningPID }
    private var lastLineAt = Date()
    private var hangCheck: DispatchSourceTimer?

    /// Browsers are never "the music": one process plays videos and songs alike, so taking its sound
    /// as music would stop a video from pausing the music. (YouTube Music in Brave has its own reader.)
    private static let browsers = ["com.apple.Safari", "com.apple.WebKit", "com.brave.Browser", "com.google.Chrome",
                                   "org.mozilla.firefox", "company.thebrowser", "com.microsoft.edgemac", "com.operasoftware",
                                   "com.vivaldi.Vivaldi", "com.kagi.kagimacOS", "app.zen-browser", "org.chromium",
                                   "com.openai.atlas", "ai.perplexity.comet", "com.duckduckgo"]
    static func isBrowser(_ bundle: String) -> Bool { browsers.contains { bundle.hasPrefix($0) } }

    /// Settings switch: off stops the reader at once and Island goes back to its own players only.
    func setEnabled(_ on: Bool) {
        queue.async {
            if on && self.wanted { self.failures = []; if self.process == nil { self.launch() } }
            else { self.shutDown(); self.status = "off (Settings)"; self.set(nil, addressable: false) }
        }
    }

    private func shutDown() {
        let p = process
        process = nil
        pidLock.lock(); runningPID = nil; pidLock.unlock()
        try? input?.close(); input = nil                 // the helper ends when its input closes
        if let p, p.isRunning { p.terminate() }
    }

    /// Starts the reader (once). It runs as long as Island does and costs next to nothing while idle.
    func start() {
        queue.async {
            guard self.wanted else { self.status = "off (Settings)"; return }
            if self.process == nil { self.launch() }
            // While a song plays the helper reports at least every ~5 s. Nothing for 20 s: it hung.
            // Then it's stopped (and started again), and the song it reported leaves the island.
            if self.hangCheck == nil {
                let t = DispatchSource.makeTimerSource(queue: self.queue)
                t.schedule(deadline: .now() + 10, repeating: 10)
                t.setEventHandler {                       // AutoPlayer lives as long as Island
                    guard let p = self.process, p.isRunning else { return }
                    self.lock.lock(); let playing = self.current?.playing == true; self.lock.unlock()
                    if playing, Date().timeIntervalSince(self.lastLineAt) > 20 { self.status = "hung"; p.terminate() }
                }
                t.resume()
                self.hangCheck = t
            }
        }
        guard quitWatch == nil else { return }
        // The music app quitting takes it off the island at once.
        quitWatch = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: nil) { [weak self] n in
            guard let self, let id = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier,
                  id == self.musicBundle else { return }
            self.queue.async { self.set(nil, addressable: false) }
        }
    }
    private var quitWatch: NSObjectProtocol?

    private func launch() {
        guard let lib = Bundle.main.url(forResource: "libisland-nowplaying", withExtension: "dylib") else { status = "no helper"; return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = ["-e", "use DynaLoader; my $l = DynaLoader::dl_load_file($ARGV[0], 0) or die DynaLoader::dl_error(); "
                       + "DynaLoader::dl_install_xsub(\"main::island_np\", DynaLoader::dl_find_symbol($l, \"island_np_stream\")); island_np();",
                       lib.path]
        let out = Pipe(), inp = Pipe()
        p.standardOutput = out; p.standardInput = inp; p.standardError = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            self?.queue.async { self?.received(d) }
        }
        p.terminationHandler = { [weak self] _ in
            out.fileHandleForReading.readabilityHandler = nil
            self?.queue.async { self?.ended() }
        }
        do { try p.run() } catch { status = "failed"; return }
        process = p; input = inp.fileHandleForWriting; status = "on"; lastLineAt = Date()
        pidLock.lock(); runningPID = p.processIdentifier; pidLock.unlock()
        // Commands never wait on the helper: if it stopped reading, a command is dropped instead.
        let fd = inp.fileHandleForWriting.fileDescriptor
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        _ = fcntl(fd, F_SETNOSIGPIPE, 1)         // a helper that died never takes Island down with it
    }

    /// The reader stopped: start it again, unless it keeps failing (5 times in a minute: then it rests).
    private func ended() {
        process = nil; input = nil; buffer.removeAll()
        pidLock.lock(); runningPID = nil; pidLock.unlock()
        guard wanted else { set(nil, addressable: false); return }      // turned off in Settings: stays off
        failures = failures.filter { Date().timeIntervalSince($0) < 60 } + [Date()]
        set(nil, addressable: false)
        guard failures.count < 5 else { status = "stopped (kept failing)"; return }
        status = "restarting"
        queue.asyncAfter(deadline: .now() + 2) { if self.process == nil { self.launch() } }
    }

    private func received(_ d: Data) {
        let _u = Usage.begin("findMusicApps"); defer { Usage.end(_u) }
        guard !d.isEmpty else { return }
        lastLineAt = Date()
        buffer.append(d)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<nl)
            buffer.removeSubrange(buffer.startIndex...nl)
            if let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] { handle(obj) }
        }
        if buffer.count > 8_000_000 { buffer.removeAll() }           // a broken line: never let it grow
    }

    private func handle(_ d: [String: Any]) {
        let bundle = d["bundle"] as? String ?? ""
        if bundle.isEmpty { set(nil, addressable: false); return }     // nothing in Now Playing
        let type = d["type"] as? String ?? ""
        // Players Island reads its own way, Island itself, and YouTube Music while the extension reports it.
        let known = MusicPlayers.bundles.contains(bundle) || bundle.hasPrefix("local.island") || Self.isBrowser(bundle)
        guard type == "audio", !known else {
            // A video or a known player took Now Playing. A paused music app goes (nothing left of it to
            // show). One still playing stays as it was, but commands can't reach it until it's back.
            lock.lock(); let wasPlaying = current?.playing == true; addressable = false; lock.unlock()
            if !wasPlaying { set(nil, addressable: false) }
            return
        }
        let s = State(bundle: bundle, name: (d["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? bundle,
                      title: d["title"] as? String ?? "", artist: d["artist"] as? String ?? "",
                      album: d["album"] as? String ?? "", artID: d["art"] as? String ?? "",
                      duration: (d["duration"] as? NSNumber)?.doubleValue ?? 0,
                      elapsed: (d["elapsed"] as? NSNumber)?.doubleValue ?? 0,
                      rate: (d["rate"] as? NSNumber)?.doubleValue ?? 0, at: Date())
        // The picture comes only when it changes; a different picture id without one means none.
        lock.lock()
        if let b64 = d["artData"] as? String, let data = Data(base64Encoded: b64) { art = NSImage(data: data) }
        else if s.artID != current?.artID || s.bundle != current?.bundle { art = nil }
        lock.unlock()
        set(s, addressable: true)
    }

    private func set(_ new: State?, addressable a: Bool) {
        lock.lock()
        let old = current
        current = new; addressable = a
        if new == nil { art = nil }
        lock.unlock()
        var changed = (old == nil) != (new == nil)
        if let o = old, let n = new {
            changed = o.bundle != n.bundle || o.playing != n.playing || o.title != n.title || o.artist != n.artist
                || o.artID != n.artID || abs(n.elapsed - o.positionNow(n.at)) > 2
        }
        if changed { DispatchQueue.main.async { self.onChange?() } }
    }

    /// The player's bundle id, for its icon and to open it; nil if `app` isn't the one found.
    func bundle(for app: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return current?.name == app ? current?.bundle : nil
    }
    /// The bundle of the music app found, while there is one (its sound is then the music, not other sound).
    var musicBundle: String? { lock.lock(); defer { lock.unlock() }; return current?.bundle }
    func isAuto(_ app: String) -> Bool { bundle(for: app) != nil }
    var artwork: NSImage? { lock.lock(); defer { lock.unlock() }; return art }
    var album: String { lock.lock(); defer { lock.unlock() }; return current?.album ?? "" }

    func nowPlaying() -> NowPlaying? {
        lock.lock(); defer { lock.unlock() }
        guard let s = current else { return nil }
        return NowPlaying(app: s.name, title: s.title, artist: s.artist, isPlaying: s.playing,
                          position: s.elapsed, duration: s.duration, fetchedAt: s.at, artworkURL: "auto:" + s.artID)
    }

    /// Island's AppleScript-style verbs, sent to the player through Now Playing (only while it's the one there).
    func send(_ verb: String) {
        lock.lock(); let ok = addressable && current != nil; lock.unlock()
        guard ok else { return }
        var cmd: String
        switch verb {
        case "playpause": cmd = "toggle"
        case "play", "pause": cmd = verb
        case "next track": cmd = "next"
        case "previous track": cmd = "previous"
        case _ where verb.hasPrefix("set player position to "):
            guard let v = Double(verb.dropFirst("set player position to ".count)) else { return }
            cmd = "seek \(v)"
        default: return
        }
        queue.async {
            guard let fd = self.input?.fileDescriptor else { return }
            let bytes = Array((cmd + "\n").utf8)
            _ = bytes.withUnsafeBufferPointer { write(fd, $0.baseAddress, $0.count) }   // non-blocking: never waits
        }
    }

    var statusText: String {
        lock.lock(); defer { lock.unlock() }
        return "auto=\(status)|\(current.map { "\($0.bundle)|\($0.playing ? "playing" : "paused")|art=\(art != nil)" } ?? "-")|addr=\(addressable)"
    }
}

/// The music app's icon for the player row.
func playerIcon(_ app: String) -> NSImage {
    AppIcons.shared.icon(bundleID: MusicPlayers.bundle(app))
        ?? NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)!
}

// MARK: - Long names in the wings

/// Room for words in an alert's wings (the 104 pt wing less its edge, icon and gap).
let wingLabelRoom: CGFloat = 66      // left of the camera, after the icon (13 pt regular)
let wingValueRoom: CGFloat = 90      // right of the camera (13 pt medium)

func wingTextWidth(_ s: String, medium: Bool) -> CGFloat {
    let size = NSFont.menuBarFont(ofSize: 0).pointSize
    // The right side draws digits all one width (wingValueFont), so it's measured that way too.
    let font = medium ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium) : NSFont.systemFont(ofSize: size)
    return (s as NSString).size(withAttributes: [.font: font]).width
}

/// A drive, network or screen name that's too long for the wings: only junk that's never part of
/// the real name is taken out (underscores, a Wi-Fi band like "5GHz", a code tacked on with "-" or "_"
/// like "A1B2" or "8472", anything in brackets), then it ends in "…" if it still doesn't fit.
/// It never guesses or drops real words: "TP-Link_5GHz_A1B2" → "TP-Link", "ATT-WIFI-8472" → "ATT-WIFI",
/// "LG UltraFine (2)" → "LG UltraFine". A name that fits is never changed.
func shortName(_ raw: String, room: CGFloat, medium: Bool = false) -> String {
    if wingTextWidth(raw, medium: medium) <= room { return raw }
    // A name that's only numbers ("0001-0002-0003-0004", "2024_12_02"): the numbers are the name, so
    // nothing in it is junk. It stays exactly as it is (and scrolls when long).
    if !raw.contains(where: \.isLetter) { return raw }
    var s = raw
    for (pattern, with) in [(#"\s+[\(\[\{][^\)\]\}]*[\)\]\}]"#, ""),                 // " (2)", " [old]" (not "[LG] …")
                            (#"(?i)[-_\s]+(5\s?GHz|2\.4\s?GHz|5G|2\.4G)(?=$|[-_\s])"#, ""),   // the Wi-Fi band
                            (#"[-_]+(?=[0-9A-Fa-f]*\d)[0-9A-Fa-f]{4,}$"#, ""),       // a code: "_A1B2", "-8472"
                            ("_", " "), (#"\s+"#, " ")] {
        s = s.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
    }
    s = s.trimmingCharacters(in: CharacterSet(charactersIn: " -_"))
    return s.isEmpty ? raw : s            // still too long: the wing ends it in "…"
}

/// Makers as they write their own name, for "brand + what it is" labels ("LaCie SSD", "LG Display").
let knownBrands: [String: String] = [
    "samsung": "Samsung", "sandisk": "SanDisk", "wd": "WD", "seagate": "Seagate", "lacie": "LaCie", "crucial": "Crucial",
    "kingston": "Kingston", "lexar": "Lexar", "transcend": "Transcend", "toshiba": "Toshiba", "pny": "PNY", "sony": "Sony",
    "adata": "ADATA", "sabrent": "Sabrent", "orico": "ORICO", "ugreen": "UGREEN", "netac": "Netac", "teamgroup": "TeamGroup",
    "lg": "LG", "dell": "Dell", "benq": "BenQ", "asus": "ASUS", "acer": "Acer", "hp": "HP", "aoc": "AOC", "msi": "MSI",
    "philips": "Philips", "viewsonic": "ViewSonic", "lenovo": "Lenovo", "eizo": "EIZO", "gigabyte": "Gigabyte",
    "apple": "Apple", "xiaomi": "Xiaomi", "sharp": "Sharp", "vizio": "Vizio", "hisense": "Hisense", "tcl": "TCL",
    "panasonic": "Panasonic", "huawei": "Huawei", "canon": "Canon", "nikon": "Nikon", "fujifilm": "Fujifilm", "gopro": "GoPro",
    "dji": "DJI"]

/// The maker written in a name, only when a word is exactly a known maker ("SanDisk Extreme Pro" → "SanDisk").
func brandIn(_ name: String) -> String? {
    let lower = name.lowercased()
    if lower.contains("western digital") { return "WD" }
    for w in lower.split(whereSeparator: { " _-[]()".contains($0) }) { if let b = knownBrands[String(w)] { return b } }
    return nil
}

/// Whether a name is still the one the maker gave it, so the maker's name and what it is can stand in
/// for it: it has the maker's name or the model in it ("Samsung 7 Series (55)", "[LG] webOS TV OLED55C2",
/// "My Passport" on a "My Passport 25E2"). A name you chose ("Thunderstormers", "Pavan's Living Room")
/// is never replaced by a brand.
func isFactoryName(_ name: String, brand: String, model: String?) -> Bool {
    if brandIn(name) == brand { return true }
    let n = name.lowercased()
    guard let m = model?.trimmingCharacters(in: .whitespaces).lowercased(), m.count >= 3 else { return false }
    if n.contains(m) || m.contains(n) { return true }
    return m.split(whereSeparator: { " _-".contains($0) })
        .contains { $0.count >= 3 && $0.contains(where: \.isNumber) && n.contains($0) }
}

/// A drive's or screen's name for the left wing: as you named it when it fits; else its maker and what
/// it is, read from the device ("LG Display", "LaCie SSD", "Samsung SSD", "TCL TV"), which scrolls when
/// it's wider than the wing; with no known maker, your name (scrolling when long).
func deviceLabel(name: String, brand: String?, kind: String) -> String {
    if wingTextWidth(name, medium: false) <= wingLabelRoom { return name }
    if let brand { return "\(brand) \(kind)" }
    return shortName(name, room: wingLabelRoom)
}

/// Short everyday app names, so they fit beside the icon ("Brave Browser" → "Brave").
func shortAppName(_ n: String) -> String {
    var n = n
    for (long, short) in [("Google Chrome", "Chrome"), ("Microsoft Edge", "Edge"), ("Brave Browser", "Brave"),
                          ("QuickTime Player", "QuickTime"), ("Firefox Developer Edition", "Firefox"),
                          ("System Settings", "Settings"), ("Visual Studio Code", "VS Code")] where n == long {
        n = short
    }
    if n == "iPhone Mirroring" { n = "iPhone" }
    if n.hasPrefix("Microsoft ") { n = String(n.dropFirst(10)) }     // Microsoft Word → Word
    if n.hasSuffix(" Browser") { n = String(n.dropLast(8)) }
    // Any other long name: drop edition words, then keep the first words that fit (~13 letters).
    for tail in [" Creator Studio", " Launcher", " Tool", " Helper", " Desktop"] where n.hasSuffix(tail) && n.count > 13 {
        n = String(n.dropLast(tail.count))
    }
    if n.count > 13 {
        var kept = ""
        for w in n.split(separator: " ") {
            let next = kept.isEmpty ? String(w) : kept + " " + w
            if next.count > 13 && !kept.isEmpty { break }
            kept = next
        }
        n = kept
    }
    return n
}

/// An app's own colour, taken from its icon: the most common vivid hue (ignores transparent
/// corners, greys and the icon's background), brightened to read well on the black island.
func appColor(for icon: NSImage?) -> NSColor {
    guard let icon, let cg = icon.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return .white }
    let n = 32
    var px = [UInt8](repeating: 0, count: n * n * 4)
    guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .white }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
    var buckets = [(weight: CGFloat, r: CGFloat, g: CGFloat, b: CGFloat)](repeating: (0, 0, 0, 0), count: 12)
    for i in stride(from: 0, to: px.count, by: 4) where px[i + 3] > 200 {
        let r = CGFloat(px[i]) / 255, g = CGFloat(px[i + 1]) / 255, b = CGFloat(px[i + 2]) / 255
        var h: CGFloat = 0, sat: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        NSColor(srgbRed: r, green: g, blue: b, alpha: 1).getHue(&h, saturation: &sat, brightness: &v, alpha: &a)
        guard sat > 0.35, v > 0.3 else { continue }
        let k = min(11, Int(h * 12))
        let w = sat * v
        buckets[k].weight += w; buckets[k].r += r * w; buckets[k].g += g * w; buckets[k].b += b * w
    }
    guard let best = buckets.max(by: { $0.weight < $1.weight }), best.weight > 3 else {
        return NSColor(white: 0.92, alpha: 1)                    // grey/white icon → soft white
    }
    let c = NSColor(srgbRed: best.r / best.weight, green: best.g / best.weight, blue: best.b / best.weight, alpha: 1)
    var h: CGFloat = 0, sat: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
    c.getHue(&h, saturation: &sat, brightness: &v, alpha: &a)
    return NSColor(hue: h, saturation: min(0.85, max(0.5, sat)), brightness: max(0.9, v), alpha: 1)
}

// MARK: - What a copy is (colours, links, secrets)

enum ClipSense {
    // Colour codes ---------------------------------------------------------------------------

    /// "#FF6A00", "#f60", "#FF6A0080", "rgb(255, 106, 0)", "rgba(…)", "hsl(25, 100%, 50%)", "hsla(…)".
    static func color(_ raw: String) -> NSColor? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count <= 40 else { return nil }
        if let m = match(#"^#([0-9a-fA-F]{3,4}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$"#, t) {
            var hex = m[1]
            if hex.count <= 4 { hex = hex.map { "\($0)\($0)" }.joined() }
            guard let v = UInt64(hex, radix: 16) else { return nil }
            let n = hex.count == 8
            let r = CGFloat((v >> (n ? 24 : 16)) & 0xff) / 255, g = CGFloat((v >> (n ? 16 : 8)) & 0xff) / 255
            let b = CGFloat((v >> (n ? 8 : 0)) & 0xff) / 255, a = n ? CGFloat(v & 0xff) / 255 : 1
            return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
        }
        let sep = #"\s*[,\s]\s*"#, alpha = #"(?:\s*[,/]\s*([\d.]+%?))?"#
        if let m = match(#"^rgba?\(\s*(\d{1,3})"# + sep + #"(\d{1,3})"# + sep + #"(\d{1,3})"# + alpha + #"\s*\)$"#, t.lowercased()),
           let r = Double(m[1]), let g = Double(m[2]), let b = Double(m[3]), r <= 255, g <= 255, b <= 255 {
            return NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: alphaValue(m[4]))
        }
        if let m = match(#"^hsla?\(\s*([\d.]+)(?:deg)?"# + sep + #"([\d.]+)%"# + sep + #"([\d.]+)%"# + alpha + #"\s*\)$"#, t.lowercased()),
           let h = Double(m[1]), let sat = Double(m[2]), let l = Double(m[3]), sat <= 100, l <= 100 {
            let (r, g, b) = hslToRGB(h.truncatingRemainder(dividingBy: 360) / 360, sat / 100, l / 100)
            return NSColor(srgbRed: r, green: g, blue: b, alpha: alphaValue(m[4]))
        }
        return nil
    }

    private static func alphaValue(_ s: String) -> CGFloat {
        guard !s.isEmpty else { return 1 }
        if s.hasSuffix("%") { return CGFloat(min(100, Double(s.dropLast()) ?? 100) / 100) }
        return CGFloat(min(1, Double(s) ?? 1))
    }

    private static func hslToRGB(_ h: Double, _ s: Double, _ l: Double) -> (CGFloat, CGFloat, CGFloat) {
        guard s > 0 else { return (l, l, l) }
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s, p = 2 * l - q
        func f(_ t0: Double) -> Double {
            var t = t0; if t < 0 { t += 1 }; if t > 1 { t -= 1 }
            if t < 1.0 / 6 { return p + (q - p) * 6 * t }
            if t < 0.5 { return q }
            if t < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - t) * 6 }
            return p
        }
        return (f(h + 1.0 / 3), f(h), f(h - 1.0 / 3))
    }

    /// A small rounded square of the colour, with a faint rim so black or very dark colours still show.
    static func swatch(_ c: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 22, height: 22), flipped: false) { r in
            let path = NSBezierPath(roundedRect: r.insetBy(dx: 1.5, dy: 1.5), xRadius: 5, yRadius: 5)
            c.setFill(); path.fill()
            NSColor.white.withAlphaComponent(0.35).setStroke(); path.lineWidth = 1; path.stroke()
            return true
        }
    }

    // Links ----------------------------------------------------------------------------------

    /// The link without tracking junk (utm_…, fbclid, YouTube/Spotify "si", X "s"/"t"…),
    /// or nil if there was nothing to take out. Everything else in the link stays exactly as it was.
    static func cleanLink(_ raw: String) -> String? {
        let _u = Usage.begin("clipCleanLinks"); defer { Usage.end(_u) }
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var c = URLComponents(string: t), let items = c.percentEncodedQueryItems, !items.isEmpty,
              let host = c.host?.lowercased() else { return nil }
        func on(_ sites: [String]) -> Bool { sites.contains { host == $0 || host.hasSuffix("." + $0) } }
        let always: Set<String> = ["fbclid", "gclid", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "twclid",
                                   "ttclid", "igshid", "igsh", "mc_cid", "mc_eid", "_hsenc", "_hsmi", "mkt_tok",
                                   "li_fat_id", "ref_src", "ref_url", "srsltid", "_gl", "oly_anon_id", "oly_enc_id",
                                   "vero_id", "wickedid", "rb_clickid", "s_cid", "trk", "trkcampaign"]
        func tracking(_ name: String) -> Bool {
            let n = name.lowercased()
            if n.hasPrefix("utm_") || always.contains(n) { return true }
            if n == "si", on(["youtube.com", "youtu.be", "spotify.com", "spotify.link"]) { return true }
            if n == "feature", on(["youtube.com", "youtu.be"]) { return true }      // "?feature=shared"
            if n == "s" || n == "t", on(["x.com", "twitter.com"]) { return true }
            if n == "context", on(["spotify.com"]) { return true }
            return false
        }
        let kept = items.filter { !tracking($0.name) }
        guard kept.count < items.count else { return nil }
        c.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        return c.string
    }

    // Secrets --------------------------------------------------------------------------------

    enum Secret { case code, card, iban }

    /// One-time codes ("482913", "482 913"), card numbers (Luhn-checked) and IBANs (checksum-checked).
    static func secret(_ raw: String) -> (Secret, String?)? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count <= 42 else { return nil }
        if match(#"^\d{6,8}$|^\d{3}[ -]\d{3}$"#, t) != nil { return (.code, nil) }
        let digits = t.filter(\.isNumber)
        if t.allSatisfy({ $0.isNumber || $0 == " " || $0 == "-" }), (13...19).contains(digits.count), luhn(digits) {
            return (.card, "Card •••• " + digits.suffix(4))
        }
        let compact = t.replacingOccurrences(of: " ", with: "").uppercased()
        if match(#"^[A-Z]{2}\d{2}[A-Z0-9]{11,30}$"#, compact) != nil, ibanValid(compact) {
            return (.iban, "IBAN " + compact.prefix(2) + " •••• " + compact.suffix(4))
        }
        return nil
    }

    private static func luhn(_ d: String) -> Bool {
        var sum = 0
        for (i, ch) in d.reversed().enumerated() {
            guard var v = ch.wholeNumberValue else { return false }
            if i % 2 == 1 { v *= 2; if v > 9 { v -= 9 } }
            sum += v
        }
        return sum % 10 == 0
    }

    private static func ibanValid(_ s: String) -> Bool {
        let moved = s.dropFirst(4) + s.prefix(4)
        var rem = 0
        for ch in moved {
            guard let v = ch.isNumber ? ch.wholeNumberValue : (ch.isLetter ? Int(ch.asciiValue ?? 0) - 55 : nil) else { return false }
            for d in String(v) { guard let n = d.wholeNumberValue else { return false }; rem = (rem * 10 + n) % 97 }
        }
        return rem == 1
    }

    // ----------------------------------------------------------------------------------------

    private static func match(_ pattern: String, _ s: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
    }

    /// What a row carries when it's dragged out: the text, the link, the files, or the picture
    /// (a saved screenshot drags as its file).
    static func dragWriters(_ c: ClipItem) -> [NSPasteboardWriting] {
        switch c.kind {
        case .text:
            return [c.text as NSString]
        case .link:
            let link = c.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let item = NSPasteboardItem()
            item.setString(link, forType: .string)
            item.setString(link, forType: .URL)
            return [item]
        case .files:
            return c.text.split(separator: "\n").map { URL(fileURLWithPath: String($0)) as NSURL }
        case .image:
            if let f = c.file { return [f as NSURL] }
            guard let d = c.data else { return [] }
            let item = NSPasteboardItem()
            item.setData(d, forType: c.dataType ?? .png)
            return [item]
        }
    }

    /// The badge for copies from your iPhone: a white phone outline on a dark rounded square,
    /// shaped like the app icons the other badges show.
    static let iPhoneBadge: NSImage = NSImage(size: NSSize(width: 48, height: 48), flipped: false) { r in
        let bg = NSBezierPath(roundedRect: r.insetBy(dx: 2, dy: 2), xRadius: 11, yRadius: 11)
        NSColor(white: 0.24, alpha: 1).setFill(); bg.fill()
        let phone = NSBezierPath(roundedRect: NSRect(x: 16, y: 9, width: 16, height: 30), xRadius: 4, yRadius: 4)
        NSColor.white.setStroke(); phone.lineWidth = 2.6; phone.stroke()
        NSColor.white.setFill()
        NSBezierPath(roundedRect: NSRect(x: 21.5, y: 33, width: 5, height: 2), xRadius: 1, yRadius: 1).fill()  // its island
        return true
    }
}

// MARK: - Screenshots saved as files

/// macOS saves screenshots as files (Desktop by default), so they never reach the clipboard.
/// This watches the screenshot folder and hands each new one over for the clipboard list.
/// macOS tags its screenshot files (kMDItemIsScreenCapture), so only real screenshots count.
final class ScreenshotWatcher {
    var onShot: ((URL) -> Void)?
    private var folder: URL?
    private var source: DispatchSourceFileSystemObject?
    private var seen = Set<String>()

    /// Where screenshots go now (Screenshot app → Options → Save to; Desktop if never changed).
    static func currentFolder() -> URL {
        let path = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location")
        let dir = (path.map { ($0 as NSString).expandingTildeInPath }).map { URL(fileURLWithPath: $0, isDirectory: true) }
        var isDir: ObjCBool = false
        if let dir, FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue { return dir }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
    }

    /// Settings: Screenshots off: the folder isn't watched.
    func stop() { source?.cancel(); source = nil; folder = nil }

    /// Starts watching (or moves to a new folder if the setting changed). Cheap to call again.
    func refresh() {
        let dir = Self.currentFolder()
        guard dir != folder else { return }
        source?.cancel(); source = nil
        folder = dir
        seen = Set(files(in: dir).map(\.path))        // what's there already isn't new
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        src.setEventHandler { [weak self] in self?.scheduleScans() }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    private func files(in dir: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil,
                                                      options: [.skipsHiddenFiles])) ?? []
    }

    private var scanRun = 0

    /// macOS writes a screenshot's file first and tags it as a screenshot a moment later (sometimes
    /// seconds later). So a new picture that isn't tagged yet is looked at again for ~8 s.
    private func scheduleScans() {
        scanRun += 1
        let run = scanRun
        for delay in [0.3, 0.8, 1.5, 2.5, 4.0, 6.0, 8.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.scanRun == run || delay <= 0.3 else { return }
                self.scan()
            }
        }
    }

    private func scan() {
        let _u = Usage.begin("clipScreenshots"); defer { Usage.end(_u) }
        guard let dir = folder else { return }
        let now = files(in: dir)
        for url in now where !seen.contains(url.path) {
            guard ["png", "jpg", "jpeg", "heic", "tiff", "tif"].contains(url.pathExtension.lowercased()),
                  Self.isScreenshot(url) else { continue }
            seen.insert(url.path)
            onShot?(url)
        }
        // Forget removed files; untagged new ones stay out of `seen`, so a late tag is still noticed.
        let paths = Set(now.map(\.path))
        seen = seen.filter { paths.contains($0) }
    }

    static func isScreenshot(_ url: URL) -> Bool {
        getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) > 0
    }
}

// MARK: - Clipboard history (in memory only)

/// Notices new copies by checking the clipboard's change counter twice a second (no permissions,
/// nearly free). Skips what password managers and apps mark as secret or temporary.
final class ClipboardWatcher {
    private let pb = NSPasteboard.general
    private var lastCount = NSPasteboard.general.changeCount   // what was copied before launch is not history
    /// Marked by password managers (1Password, Bitwarden, Keychain…) and apps for short-lived data.
    private let skip: Set<String> = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
                                     "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword",
                                     "de.petermaurer.TransientPasteboardType", "Pasteboard generator type"]
    /// Marks a copy that came from your iPhone or iPad (Universal Clipboard).
    static let remoteType = "com.apple.is-remote-clipboard"
    /// iPhone copies arrive here (read in the background: the data comes over the air, which can take a moment).
    var onRemote: ((ClipItem) -> Void)?
    private let remoteQueue = DispatchQueue(label: "island.clipboard.remote", qos: .userInitiated)
    private let maxImageBytes = 10_000_000
    /// The history item that's on the clipboard right now (nil once something else is copied).
    private var currentID: UUID?
    private let maxTextBytes = 2_000_000          // bigger copies (logs, whole files) aren't kept

    func poll() -> ClipItem? {
        let count = pb.changeCount
        guard count != lastCount else { return nil }
        lastCount = count
        currentID = nil
        if (pb.types ?? []).contains(NSPasteboard.PasteboardType(Self.remoteType)) {
            remoteQueue.async { [weak self] in
                guard let self, let item = self.read() else { return }
                DispatchQueue.main.async {
                    guard self.pb.changeCount == count else { return }   // something newer was copied meanwhile
                    self.currentID = item.id
                    self.onRemote?(item)
                }
            }
            return nil
        }
        guard let item = read() else { return nil }
        currentID = item.id
        return item
    }

    /// Empties the clipboard if it still holds this item (nothing copied since). True if it did.
    @discardableResult
    func clearIfCurrent(_ c: ClipItem) -> Bool {
        guard c.id == currentID, pb.changeCount == lastCount else { return false }
        pb.clearContents()
        lastCount = pb.changeCount
        currentID = nil
        return true
    }

    private func read() -> ClipItem? {
        let types = Set((pb.types ?? []).map(\.rawValue))
        guard types.isDisjoint(with: skip) else { return nil }
        let now = Date()
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            let icon = NSWorkspace.shared.icon(forFile: urls[0].path)   // looked up once, not on every redraw
            return ClipItem(kind: .files, text: urls.map(\.path).joined(separator: "\n"), image: icon, date: now)
        }
        let hasImage = types.contains(NSPasteboard.PasteboardType.png.rawValue) || types.contains(NSPasteboard.PasteboardType.tiff.rawValue)
        if let text = pb.string(forType: .string), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard text.utf8.count <= maxTextBytes else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let isLink = !trimmed.contains(where: \.isWhitespace) &&
                (trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://"))
            // A browser's "Copy Image" puts the picture plus its web address: that's an image copy.
            if isLink, hasImage, let img = readImage(now) { return img }
            let rtf = pb.data(forType: .rtf).flatMap { $0.count <= maxTextBytes ? $0 : nil }
            return ClipItem(kind: isLink ? .link : .text, text: text, image: nil, rtf: rtf, date: now)
        }
        return readImage(now)
    }

    private func readImage(_ now: Date) -> ClipItem? {
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            guard let data = pb.data(forType: type) else { continue }
            guard data.count <= maxImageBytes, let thumb = Self.thumbnail(data) else { return nil }
            return ClipItem(kind: .image, text: "", image: thumb, data: data, dataType: type, date: now)
        }
        return nil
    }

    func forgetCurrent() { currentID = nil }

    /// The list item that's on the clipboard right now (nil if something newer hasn't been read yet).
    var current: UUID? { pb.changeCount == lastCount ? currentID : nil }

    /// Swaps what's on the clipboard for a cleaned version of the same link (no new history item).
    func replaceText(_ text: String, for c: ClipItem) {
        guard c.id == currentID, pb.changeCount == lastCount else { return }
        pb.clearContents()
        pb.setString(text, forType: .string)
        lastCount = pb.changeCount
    }

    /// The same thing was copied again and an existing item (a pinned one) stands for it.
    func markCurrent(_ c: ClipItem) { if pb.changeCount == lastCount { currentID = c.id } }

    /// A 44 px preview made straight from the file data (ImageIO), without decoding the full picture.
    static func thumbnail(_ data: Data) -> NSImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 44,
                  kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: 22, height: 22 * CGFloat(cg.height) / CGFloat(max(1, cg.width))))
    }

    /// Puts an item back on the clipboard. Its own change isn't recorded again as a new copy.
    func write(_ c: ClipItem, plain: Bool = false) {
        pb.clearContents()
        switch c.kind {
        case .text, .link: pb.setString(c.text, forType: .string)
        case .files:
            if plain { pb.setString(c.text, forType: .string) }      // plain: the paths as text
            else { pb.writeObjects(c.text.split(separator: "\n").map { URL(fileURLWithPath: String($0)) as NSURL }) }
        case .image: if let d = c.data, let t = c.dataType { pb.setData(d, forType: t) }
        }
        if !plain, let rtf = c.rtf, c.kind != .image, c.kind != .files { pb.setData(rtf, forType: .rtf) }
        lastCount = pb.changeCount
        currentID = c.id
    }
}

// MARK: - Now playing (Spotify / Apple Music via AppleScript)

final class MediaWatcher {
    /// Downloads Spotify artwork without keeping anything on disk (no cache, no cookies): the
    /// picture showing is held in memory only, so nothing records what you've played.
    private static let artSession = URLSession(configuration: .ephemeral)
    /// The player last seen playing, and every player playing at the last look (used on `queue` only).
    /// Remembered across restarts (an update or rebuild), so a paused YouTube Music or Tunes stays the
    /// player shown instead of a paused Spotify that happens to be open.
    private var lastActive: String? = UserDefaults.standard.string(forKey: "lastPlayer") {
        didSet { if lastActive != oldValue { UserDefaults.standard.set(lastActive, forKey: "lastPlayer") } }
    }
    private var wasPlaying: Set<String> = []
    private let queue = DispatchQueue(label: "island.media")
    private var scripts: [String: NSAppleScript] = [:]
    private var lastArtKey = ""
    /// Spotify artwork arrives separately (downloaded in the background), on the main queue.
    var onArtwork: ((NSImage?) -> Void)?
    /// You started one player while another was playing: (the one you started, the others still playing).
    /// Called on the main queue; Island pauses the others, like iPhone, and names the one it paused.
    var onSwitched: ((String, [String]) -> Void)?
    private var polledOnce = false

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
        // "is running" first: a `tell` to a player that quit a moment ago would open it again.
        let src = """
        if application "\(app)" is not running then return "stopped"
        tell application "\(app)"
            set s to player state as string
            if s is "stopped" then return "stopped"
            set t to current track
            set art to ""
            \(app != "Music" ? "set art to artwork url of t" : "")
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
    var wantsArtwork = true      // Settings: Show music off: the song is read for pausing, its cover isn't
    func poll(_ done: @escaping (NowPlaying?, NSImage??) -> Void) {
        queue.async {
            let _u = Usage.begin("showMusic"); defer { Usage.end(_u) }
            var found: [NowPlaying] = []
            for (app, bundle) in MusicPlayers.scripted where self.isRunning(bundle) {
                if let p = self.query(app: app) { found.append(p) }
            }
            if let p = BraveLink.shared.nowPlaying() { found.append(p) }
            if let p = AutoPlayer.shared.nowPlaying() { found.append(p) }
            // Which player the island follows: one you just started (pressed play) first, then the one
            // already followed while it plays, then any playing one; with nothing playing, the one you
            // used last stays (a paused Tunes doesn't fall back to Spotify just because Spotify is open).
            let playing = found.filter(\.isPlaying)
            let current = playing.first(where: { !self.wasPlaying.contains($0.app) })
                ?? playing.first(where: { $0.app == self.lastActive }) ?? playing.first
                ?? found.first(where: { $0.app == self.lastActive }) ?? found.first
            if let c = current, c.isPlaying { self.lastActive = c.app }
            // A player that just started while others play (not at Island's own start: nothing "just" started then).
            if self.polledOnce, let c = current, c.isPlaying, !self.wasPlaying.contains(c.app) {
                let others = playing.map(\.app).filter { $0 != c.app }
                if !others.isEmpty { DispatchQueue.main.async { self.onSwitched?(c.app, others) } }
            }
            self.polledOnce = true
            self.wasPlaying = Set(playing.map(\.app))

            // Artwork only when the track changes. nil = unchanged, .some(nil) = clear.
            var art: NSImage?? = nil
            // The picture's address counts too: a web player can name the song a moment before its picture.
            let key = current.map { "\($0.app)|\($0.title)|\($0.artist)|\($0.app == "Music" ? "" : $0.artworkURL)" } ?? ""
            if !self.wantsArtwork { self.lastArtKey = "" }      // music not shown: no covers (asked again once it is)
            else if key != self.lastArtKey {
                self.lastArtKey = key
                if let c = current, AutoPlayer.shared.isAuto(c.app) {
                    // Its own picture from Now Playing, or Apple's iTunes search when it gives none.
                    if let img = AutoPlayer.shared.artwork { art = .some(img) }
                    else {
                        art = .some(nil)
                        Self.lookUpCover(artist: c.artist, album: AutoPlayer.shared.album, title: c.title) { img in
                            self.queue.async {
                                guard self.lastArtKey == key, let img else { return }
                                DispatchQueue.main.async { self.onArtwork?(img) }
                            }
                        }
                    }
                } else if let c = current {
                    if c.app == "Music",
                       let data = self.run("if application \"Music\" is running then tell application \"Music\" to return raw data of artwork 1 of current track")?.data {
                        art = .some(NSImage(data: data))
                    } else if c.app == "Music" {
                        // Music has no cover to give: a song streamed from Apple Music that isn't in your
                        // library, or one whose cover hasn't loaded yet. Ask Apple's iTunes search instead.
                        let album = self.run("if application \"Music\" is running then tell application \"Music\" to return album of current track")?.stringValue ?? ""
                        Self.lookUpCover(artist: c.artist, album: album, title: c.title) { img in
                            self.queue.async {
                                guard self.lastArtKey == key else { return }          // song changed meanwhile
                                if img == nil {                                      // try again in a minute, not on every update
                                    self.queue.asyncAfter(deadline: .now() + 60) { if self.lastArtKey == key { self.lastArtKey = "" } }
                                }
                                DispatchQueue.main.async { self.onArtwork?(img) }
                            }
                        }
                    } else if c.app != "Music", let url = URL(string: c.artworkURL), ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
                        // Download in the background so play/pause commands never wait on the network.
                        var req = URLRequest(url: url)
                        req.timeoutInterval = 10
                        Self.artSession.dataTask(with: req) { data, _, _ in
                            let img = data.flatMap { NSImage(data: $0) }
                            self.queue.async {
                                guard self.lastArtKey == key else { return }          // song changed meanwhile
                                if img == nil { self.lastArtKey = "" }               // retry on the next update
                                DispatchQueue.main.async { self.onArtwork?(img) }
                            }
                        }.resume()
                    } else {
                        art = .some(nil)
                    }
                } else { art = .some(nil) }
            }
            DispatchQueue.main.async { done(current, art) }
        }
    }

    /// The album's cover from Apple's public iTunes search (no account, nothing kept): the result
    /// whose artist and album match the song's, as a 600 px picture. nil if none matches.
    static func lookUpCover(artist: String, album: String, title: String, _ done: @escaping (NSImage?) -> Void) {
        func same(_ a: String, _ b: String) -> Bool {
            let f = { (s: String) in s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .replacingOccurrences(of: #"\s*[\(\[].*?[\)\]]"#, with: "", options: .regularExpression)   // "(Deluxe)", "[Live]"
                .trimmingCharacters(in: .whitespaces) }
            return !a.isEmpty && f(a) == f(b)
        }
        let byAlbum = !album.isEmpty
        var parts = URLComponents(string: "https://itunes.apple.com/search")!
        parts.queryItems = [URLQueryItem(name: "term", value: "\(artist) \(byAlbum ? album : title)"),
                            URLQueryItem(name: "entity", value: byAlbum ? "album" : "song"),
                            URLQueryItem(name: "limit", value: "10"),
                            URLQueryItem(name: "country", value: Locale.current.region?.identifier ?? "US")]
        guard let url = parts.url else { done(nil); return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        artSession.dataTask(with: req) { data, _, _ in
            let results = (data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any])?["results"] as? [[String: Any]] ?? []
            let hit = results.first { r in
                same(r["artistName"] as? String ?? "", artist)
                    && (byAlbum ? same(r["collectionName"] as? String ?? "", album) : same(r["trackName"] as? String ?? "", title))
            }
            guard let small = hit?["artworkUrl100"] as? String,
                  let big = URL(string: small.replacingOccurrences(of: "100x100bb", with: "600x600bb")) else { done(nil); return }
            var r2 = URLRequest(url: big)
            r2.timeoutInterval = 10
            artSession.dataTask(with: r2) { d, _, _ in done(d.flatMap { NSImage(data: $0) }) }.resume()
        }.resume()
    }

    /// The player's own volume (0–100), or nil if it can't be read. Runs on the player queue.
    func playerVolume(app: String, _ done: @escaping (Int?) -> Void) {
        if app == MusicPlayers.youTubeMusic || AutoPlayer.shared.isAuto(app) { DispatchQueue.main.async { done(nil) }; return }
        queue.async {
            let v = self.run("if application \"\(app)\" is running then tell application \"\(app)\" to return sound volume")?.int32Value
            DispatchQueue.main.async { done(v.map(Int.init)) }
        }
    }

    func command(_ verb: String, app: String) {
        if app == MusicPlayers.youTubeMusic { BraveLink.shared.send(verb); return }
        if AutoPlayer.shared.isAuto(app) { AutoPlayer.shared.send(verb); return }
        queue.async { _ = self.run("tell application \"\(app)\" to \(verb)") }
    }
}

// MARK: - Keyboard backlight (macOS's own CoreBrightness, the one Control Center's slider uses)

/// Reads and sets the built-in keyboard's backlight. CoreBrightness is a private framework, so
/// everything is looked up at run time; if a macOS update changes it, the keys just do nothing.
/// All of it runs on its own queue: a slow brightness service never holds up Island or your keys.
final class KeyboardBacklight {
    private typealias GetF = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias GetB = @convention(c) (AnyObject, Selector, UInt64) -> Bool
    private typealias SetF = @convention(c) (AnyObject, Selector, Float, Int32, Bool, UInt64) -> Bool
    private let queue = DispatchQueue(label: "island.backlight", qos: .userInitiated)
    private var client: NSObject?
    private var id: UInt64 = 0
    private var get: (GetF, Selector)?
    private var dimmedQ: (GetB, Selector)?
    private var suppressedQ: (GetB, Selector)?
    private var set: (SetF, Selector)?
    private var target: (level: Double, at: Date)?    // the level just set: macOS reads the old one for a moment
    private var waitingSteps: Double?                 // presses while waiting for the light to wake: added up
    /// The level last seen lit (while dimmed or kept off macOS reads 0). Kept across restarts.
    private var lastLit: Double {
        get { UserDefaults.standard.object(forKey: "keyboardLightLevel") as? Double ?? 0.5 }
        set { UserDefaults.standard.set(newValue, forKey: "keyboardLightLevel") }
    }

    /// Looks up the brightness service in the background; `ready(true)` on the main queue if it's there.
    func prepare(_ ready: @escaping (Bool) -> Void) {
        queue.async {
            self.setUp()
            let ok = self.client != nil && self.get != nil && self.set != nil
            DispatchQueue.main.async { ready(ok) }
        }
    }

    private func setUp() {
        guard dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW) != nil,
              let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type,
              cls.instancesRespond(to: NSSelectorFromString("copyKeyboardBacklightIDs")) else { return }
        let c = cls.init()
        guard let ids = c.perform(NSSelectorFromString("copyKeyboardBacklightIDs"))?.takeRetainedValue() as? [NSNumber],
              let first = ids.first else { return }
        func imp<T>(_ name: String, _ t: T.Type) -> (T, Selector)? {
            let sel = NSSelectorFromString(name)
            guard let m = class_getInstanceMethod(cls, sel) else { return nil }
            return (unsafeBitCast(method_getImplementation(m), to: t), sel)
        }
        client = c; id = first.uint64Value
        get = imp("brightnessForKeyboard:", GetF.self)
        set = imp("setBrightness:fadeSpeed:commit:forKeyboard:", SetF.self)
        dimmedQ = imp("isBacklightDimmedOnKeyboard:", GetB.self)
        suppressedQ = imp("isBacklightSuppressedOnKeyboard:", GetB.self)
        if reading > 0.001 { lastLit = reading }    // lit now: remember it
    }

    private var reading: Double {
        guard let c = client, let (f, sel) = get else { return 0 }
        return Double(f(c, sel, id))
    }
    private func ask(_ q: (GetB, Selector)?) -> Bool {
        guard let c = client, let (f, sel) = q else { return false }
        return f(c, sel, id)
    }

    /// Moves it by `step` from the level you set (snapped to that step, like macOS's own keys) and
    /// hands back the new level on the main queue.
    /// - Pressed again within 1.5 s: from the level Island just set (macOS still reads the old one).
    /// - Dimmed after idle it reads 0 until the key you pressed wakes it: wait up to 0.4 s for that,
    ///   adding up any presses meanwhile.
    /// - Kept off by a bright room (no wake helps): the level last seen lit, straight away.
    func change(by step: Double, done: @escaping (Double) -> Void) {
        queue.async { self.changeOnQueue(by: step, done: done) }
    }

    private func changeOnQueue(by step: Double, done: @escaping (Double) -> Void) {
        guard let c = client, let (f, sel) = set else { return }
        let size = abs(step)
        func apply(from level: Double, steps: Double) {
            let new = min(1, max(0, ((level + steps) / size).rounded() * size))
            _ = f(c, sel, Float(new), 0, true, id)
            lastLit = new                      // 0 too: from off, the next press starts at 0
            target = (new, Date())
            DispatchQueue.main.async { done(new) }
        }
        if waitingSteps != nil { waitingSteps! += step; return }
        if let t = target, Date().timeIntervalSince(t.at) < 1.5 { apply(from: t.level, steps: step); return }
        let v = reading
        if v > 0.001 { lastLit = v; apply(from: v, steps: step); return }
        if ask(suppressedQ) { apply(from: lastLit, steps: step); return }    // bright room
        if !ask(dimmedQ) { apply(from: 0, steps: step); return }             // really off
        waitingSteps = step
        var tries = 0
        func attempt() {
            let v = reading
            tries += 1
            if v > 0.001 || tries > 8 || !ask(dimmedQ) {
                let steps = waitingSteps ?? step
                waitingSteps = nil
                if v > 0.001 { lastLit = v }
                apply(from: v > 0.001 ? v : lastLit, steps: steps)
                return
            }
            queue.asyncAfter(deadline: .now() + 0.05) { attempt() }
        }
        queue.asyncAfter(deadline: .now() + 0.05) { attempt() }
    }
}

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

// MARK: - AirPlay TVs' makers (as they announce themselves on the network)

/// Who made an AirPlay TV, from what it announces on the network (Bonjour _airplay._tcp:
/// manufacturer=TCL, model=55QM67K), so its label doesn't depend on the name you gave it.
/// Browsing starts the first time an AirPlay screen connects; macOS asks once for Local Network access.
final class AirPlayMakers {
    struct Maker { var brand: String; var kind: String; var model: String }
    private(set) var known: [String: Maker] = [:]       // AirPlay name → maker
    private var browser: NWBrowser?
    private var waiting: [(name: String, done: (Maker?) -> Void)] = []

    /// The maker of the AirPlay device with this name: at once if known, else as soon as it's heard
    /// (nil after 2 s: no access, or it doesn't say).
    func lookup(_ name: String, done: @escaping (Maker?) -> Void) {
        if let m = known[name] { done(m); return }
        start()
        waiting.append((name, done))
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.answer(name, giveUp: true) }
    }

    private func answer(_ name: String, giveUp: Bool) {
        let m = known[name]
        guard m != nil || giveUp else { return }
        let ready = waiting.filter { $0.name == name }
        waiting.removeAll { $0.name == name }
        ready.forEach { $0.done(m) }
        // Nothing left to look up: stop listening to the network a moment later (it would otherwise
        // listen for good, and macOS logs every device that comes and goes).
        if waiting.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, self.waiting.isEmpty else { return }
                self.browser?.cancel(); self.browser = nil
            }
        }
    }

    private func start() {
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: "_airplay._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in self?.heard(results) }
        b.stateUpdateHandler = { [weak self] state in                // failed: look again next time
            if case .failed = state { self?.browser?.cancel(); self?.browser = nil }
        }
        b.start(queue: .main)
        browser = b
    }

    private func heard(_ results: Set<NWBrowser.Result>) {
        for r in results {
            guard case let .service(name, _, _, _) = r.endpoint, case let .bonjour(txt) = r.metadata else { continue }
            let model = txt.dictionary["model"] ?? ""
            var brand = txt.dictionary["manufacturer"].map(Self.clean)
            var kind = "TV"
            if model.hasPrefix("AppleTV") { brand = "Apple" }
            else if model.hasPrefix("Mac") || model.hasPrefix("iMac") { brand = "Apple"; kind = "Mac" }
            guard let brand, !brand.isEmpty else { continue }
            known[name] = Maker(brand: brand, kind: kind, model: model)
            answer(name, giveUp: false)
        }
    }

    /// "LG Electronics" → "LG", "Samsung Electronics Co., Ltd." → "Samsung"; a maker not on the list as it writes itself.
    static func clean(_ raw: String) -> String {
        var m = raw.trimmingCharacters(in: .whitespaces)
        if let b = knownBrands[m.lowercased()] ?? brandIn(m) { return b }
        for tail in [" Co., Ltd.", " Co.,Ltd.", " Ltd.", " Inc.", " Inc", " Corporation", " Corp.", " Electronics"] where m.hasSuffix(tail) {
            m = String(m.dropLast(tail.count))
        }
        return m
    }
}

// MARK: - Drives (plugged in, ejected; disk images and network shares are left out)

final class DriveWatcher {
    var onMount: ((String, Int64?, String, String?) -> Void)?   // label, free bytes, symbol (an SD card or a drive), mount path
    var onGone: ((String, Bool) -> Void)?              // label, ejected first (safe) or pulled out
    private var names: [String: String] = [:]          // mount path → label, for drives only
    private var symbols: [String: String] = [:]        // mount path → its icon
    /// The drives plugged in now: mount path, label and icon (for the almost-full check).
    var mounted: [(path: String, label: String, symbol: String)] {
        names.map { ($0.key, $0.value, symbols[$0.key] ?? "externaldrive.fill") }
    }
    private var ejecting: [String: Date] = [:]          // mount path → when an eject started

    func start() {
        for url in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        where Self.isDrive(url) {
            let id = Self.identity(url)
            names[url.path] = id.label; symbols[url.path] = id.symbol
        }
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let url = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL, Self.isDrive(url) else { return }
            let id = Self.identity(url)
            self.names[url.path] = id.label; self.symbols[url.path] = id.symbol
            self.onMount?(id.label, nil, id.symbol, url.path)        // its free space: measured by onMount
        }
        nc.addObserver(forName: NSWorkspace.willUnmountNotification, object: nil, queue: .main) { [weak self] n in
            if let url = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL { self?.ejecting[url.path] = Date() }
        }
        nc.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let url = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            // An eject counts only if it started just now: one that failed (a file was open) and a
            // pull-out later must still say "Not Ejected". Disk images leave no mark behind either.
            let ejectedAt = self.ejecting.removeValue(forKey: url.path)
            self.symbols[url.path] = nil
            guard let name = self.names.removeValue(forKey: url.path) else { return }
            self.onGone?(name, ejectedAt.map { Date().timeIntervalSince($0) < 30 } ?? false)
        }
    }

    private static func name(_ url: URL) -> String {
        (try? url.resourceValues(forKeys: [.volumeLocalizedNameKey]))?.volumeLocalizedName ?? url.lastPathComponent
    }

    /// The drive's label for the wings and its icon. A long name becomes the maker and what it is,
    /// read from the drive itself ("Samsung" + an SSD), never guessed from the name's other words.
    static func identity(_ url: URL) -> (label: String, symbol: String) {
        let name = Self.name(url)
        var vendor: String?, model: String?, kind = "Drive", symbol = "externaldrive.fill"
        if let session = DASessionCreate(kCFAllocatorDefault),
           let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL),
           let d = DADiskCopyDescription(disk) as? [CFString: Any] {
            if d[kDADiskDescriptionDeviceProtocolKey] as? String == "Secure Digital" {
                kind = "SD Card"; symbol = "sdcard.fill"        // the card's maker isn't known, only the slot's
            } else {
                model = d[kDADiskDescriptionDeviceModelKey] as? String
                vendor = (d[kDADiskDescriptionDeviceVendorKey] as? String)
                    .flatMap { knownBrands[$0.trimmingCharacters(in: .whitespaces).lowercased()] }
                    ?? model.flatMap(brandIn)
                if isSolidState(disk) { kind = "SSD" }
            }
        }
        // The maker's name only while the drive still has the name it came with; one you renamed stays
        // yours (even if it has another maker's name in it: "Apple Photos" on a Samsung drive).
        if let v = vendor {
            return (deviceLabel(name: name, brand: isFactoryName(name, brand: v, model: model) ? v : nil, kind: kind), symbol)
        }
        return (deviceLabel(name: name, brand: brandIn(name), kind: kind), symbol)
    }

    private static func isSolidState(_ disk: DADisk) -> Bool {
        let media = DADiskCopyIOMedia(disk)
        guard media != 0 else { return false }
        defer { IOObjectRelease(media) }
        let c = IORegistryEntrySearchCFProperty(media, kIOServicePlane, "Device Characteristics" as CFString, kCFAllocatorDefault,
                                                IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? [String: Any]
        return c?["Medium Type"] as? String == "Solid State"
    }

    /// A USB/Thunderbolt drive or SD card: on this Mac, browsable, not the Mac's own disk, and not a disk image.
    /// The built-in SD card slot counts as "internal" to macOS, so a card in it is let in by its protocol.
    static func isDrive(_ url: URL) -> Bool {
        guard let v = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsInternalKey, .volumeIsBrowsableKey,
                                                         .volumeIsRootFileSystemKey]),
              v.volumeIsLocal == true, v.volumeIsBrowsable == true, v.volumeIsRootFileSystem != true else { return false }
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL),
              let d = DADiskCopyDescription(disk) as? [CFString: Any] else { return v.volumeIsInternal == false }
        let model = (d[kDADiskDescriptionDeviceModelKey] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let proto = d[kDADiskDescriptionDeviceProtocolKey] as? String ?? ""
        if model == "Disk Image" || proto == "Virtual Interface" { return false }
        return v.volumeIsInternal == false || proto == "Secure Digital"
    }
}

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

// MARK: - Downloads (watches ~/Downloads; macOS asks once for access to the folder)

final class DownloadWatcher: @unchecked Sendable {   // used on the main queue only
    var onChange: ((DownloadInfo?) -> Void)?
    var onFinished: ((String) -> Void)?

    private let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
    private var source: DispatchSourceFileSystemObject?
    private var poll: Timer?
    private var inProgress: [String: URL] = [:]      // in-progress file name → URL
    private static let suffixes = [".crdownload", ".download", ".part"]
    /// Finished files in the folder (to notice one that arrives already finished).
    private var known: Set<String> = []

    /// Download progress other apps publish for Finder's progress bar on a downloading file.
    /// Chrome/Brave/Edge report their % this way only (not on the file itself).
    private var published: [Progress] = []
    private var progressToken: Any?

    /// Settings: Downloads off: the folder isn't watched.
    func stop() {
        guard source != nil || progressToken != nil else { return }
        source?.cancel(); source = nil
        if let t = progressToken { Progress.removeSubscriber(t); progressToken = nil }
        poll?.invalidate(); poll = nil
        published = []; inProgress = [:]
        onChange?(nil)
    }

    func start() {
        guard source == nil, progressToken == nil else { return }
        progressToken = Progress.addSubscriber(forFileURL: folder) { [weak self] p in
            DispatchQueue.main.async { self?.published.append(p) }
            return { [weak self] in DispatchQueue.main.async { self?.published.removeAll { $0 === p } } }
        }
        known = Set(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !Self.isPartial($0) })
        let fd = open(folder.path, O_EVTONLY)
        if fd >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename],
                                                                queue: .main)
            src.setEventHandler { [weak self] in self?.scan() }
            src.setCancelHandler { close(fd) }
            src.resume()
            source = src
        }
        scan()
    }

    /// Final file name for an in-progress one ("Movie.mp4.crdownload" → "Movie.mp4").
    private func finalName(_ name: String) -> String {
        for s in Self.suffixes where name.hasSuffix(s) { return String(name.dropLast(s.count)) }
        return name
    }

    private static func isPartial(_ name: String) -> Bool { suffixes.contains { name.hasSuffix($0) } }

    /// Downloaded from the internet within the last 2 minutes: macOS's quarantine mark (which every
    /// browser and download app sets) carries when. A file you copy or move into Downloads keeps its
    /// old mark or has none, so it isn't taken for a download.
    static func justDownloaded(_ url: URL) -> Bool {
        var buf = [CChar](repeating: 0, count: 512)
        let n = getxattr(url.path, "com.apple.quarantine", &buf, buf.count - 1, 0, 0)
        guard n > 0 else { return false }
        let fields = String(cString: buf).split(separator: ";", omittingEmptySubsequences: false)
        guard fields.count > 1, let t = UInt64(fields[1], radix: 16) else { return false }
        let age = Date().timeIntervalSince1970 - Double(t)
        return age >= -5 && age < 120
    }

    /// Some apps (the Claude app's browser, download managers) download somewhere else and move the
    /// file into Downloads only when it's done: no in-progress file, so no ring, but still "Saved".
    private func arrivedFinished(_ names: [String], finishedNow: Set<String>, inProgressNow: [String: URL]) {
        let fresh = names.filter { !Self.isPartial($0) && !$0.hasPrefix(".") && !known.contains($0) }
        known = Set(names.filter { !Self.isPartial($0) })
        // Still being downloaded under its in-progress name (Safari can put the file in place a moment
        // before removing its .download): the ring's own finish says "Saved", not this.
        let underway = Set(inProgressNow.keys.map { realNames[$0] ?? finalName($0) })
        for name in fresh where !finishedNow.contains(name) && !underway.contains(name) {
            if Self.justDownloaded(folder.appendingPathComponent(name)) { onFinished?(name) }
            else {
                // The mark can land a moment after the file: look once more.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    guard let self, let url = Optional(self.folder.appendingPathComponent(name)),
                          FileManager.default.fileExists(atPath: url.path), Self.justDownloaded(url) else { return }
                    self.onFinished?(name)
                }
            }
        }
    }

    private func scan() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var finishedNow = Set<String>()                  // told by the in-progress path below
        var now: [String: URL] = [:]
        for n in names where Self.suffixes.contains(where: { n.hasSuffix($0) }) {
            now[n] = folder.appendingPathComponent(n)
        }
        // Finished = an in-progress file vanished and its final file is there. Chromium browsers
        // download to "Unconfirmed 12345.crdownload" and rename to the real name only at the end,
        // so for those use the name the file says it came from.
        for (old, url) in inProgress where now[old] == nil {
            var done = finalName(old)
            if old.hasPrefix("Unconfirmed "), let real = realNames[old] { done = real }
            if names.contains(done) { onFinished?(done); finishedNow.insert(done) }
            else if old.hasPrefix("Unconfirmed "), let newest = Self.newestFile(in: folder, names: names) {
                onFinished?(newest); finishedNow.insert(newest)        // renamed to something else (e.g. "x (1).dat")
            }
            _ = url
        }
        // A finished file that an in-progress one becomes later (Chrome renames at the very end) is in
        // `known` by then only if it arrived on its own: those that came from a ring were told above.
        arrivedFinished(names, finishedNow: finishedNow, inProgressNow: now)
        realNames = realNames.filter { now[$0.key] != nil }
        inProgress = now
        appCache = appCache.filter { now[$0.key] != nil }
        if now.isEmpty {
            poll?.invalidate(); poll = nil
            onChange?(nil)
        } else {
            if poll == nil {
                let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.update() }
                RunLoop.main.add(t, forMode: .common)
                poll = t
            }
            update()
        }
    }

    /// When a download last changed (Safari updates the Info.plist inside its bundle).
    private func lastChange(_ url: URL) -> Date {
        func modified(_ u: URL) -> Date {
            (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        }
        guard url.pathExtension == "download" else { return modified(url) }
        // Safari: newest change of the bundle or anything inside it (newer Safari versions don't
        // always keep an Info.plist there).
        let inside = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        return ([url] + inside).map(modified).max() ?? .distantPast
    }

    /// Which app is downloading a file: Safari and Firefox use their own file types; Chromium
    /// browsers tag the file with their name (quarantine) — else the one Chromium browser running,
    /// else the app holding the file open. Worked out once per file.
    private var appCache: [String: (NSImage, NSColor)] = [:]
    /// "Unconfirmed 12345.crdownload" → "100Mb.dat" (from where the file was downloaded).
    private var realNames: [String: String] = [:]

    /// The real name of a Chromium download still called "Unconfirmed …", from the file's
    /// "where from" record (the address it was downloaded from).
    private func realName(_ url: URL) -> String? {
        if let n = realNames[url.lastPathComponent] { return n }
        let attr = "com.apple.metadata:kMDItemWhereFroms"
        let size = getxattr(url.path, attr, nil, 0, 0, 0)
        guard size > 0 else { return nil }
        var data = Data(count: size)
        let got = data.withUnsafeMutableBytes { getxattr(url.path, attr, $0.baseAddress, size, 0, 0) }
        guard got > 0, let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String],
              let first = list.first, let u = URL(string: first) else { return nil }
        let name = u.lastPathComponent
        guard !name.isEmpty, name != "/" else { return nil }
        realNames[url.lastPathComponent] = name
        return name
    }

    /// The most recently changed finished file (changed in the last 10 s), if any.
    private static func newestFile(in folder: URL, names: [String]) -> String? {
        let finished = names.filter { n in !suffixes.contains(where: { n.hasSuffix($0) }) && !n.hasPrefix(".") }
        let dated = finished.compactMap { n -> (String, Date)? in
            let d = (try? folder.appendingPathComponent(n).resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
            return d.map { (n, $0) }
        }
        guard let best = dated.max(by: { $0.1 < $1.1 }), Date().timeIntervalSince(best.1) < 10 else { return nil }
        return best.0
    }
    private var lookingUp: Set<String> = []
    private func downloadingApp(_ url: URL) -> (NSImage, NSColor)? {
        if let c = appCache[url.lastPathComponent] { return c }
        var path: String?
        let ws = NSWorkspace.shared
        switch url.pathExtension {
        case "download": path = ws.urlForApplication(withBundleIdentifier: "com.apple.Safari")?.path
        case "part":     path = ws.urlForApplication(withBundleIdentifier: "org.mozilla.firefox")?.path
        default:
            var buf = [CChar](repeating: 0, count: 256)
            let n = getxattr(url.path, "com.apple.quarantine", &buf, buf.count - 1, 0, 0)
            if n > 0 {
                let agent = String(cString: buf).split(separator: ";", omittingEmptySubsequences: false)
                let tag = agent.count > 2 ? String(agent[2]) : ""
                if !tag.isEmpty, let app = NSWorkspace.shared.runningApplications.first(where: {
                    let n = $0.localizedName ?? ""
                    return n == tag || n.hasSuffix(" " + tag) || n.hasPrefix(tag + " ")   // "Chrome" → Google Chrome, "Brave" → Brave Browser
                }) { path = app.bundleURL?.path }
            }
            if path == nil {
                let chromium = ["com.google.Chrome", "com.brave.Browser", "com.microsoft.edgemac",
                                "company.thebrowser.Browser", "com.vivaldi.Vivaldi", "com.operasoftware.Opera"]
                let running = NSWorkspace.shared.runningApplications.filter { chromium.contains($0.bundleIdentifier ?? "") }
                if running.count == 1 { path = running[0].bundleURL?.path }
                else if !running.isEmpty, !lookingUp.contains(url.lastPathComponent) {
                    // Several Chromium browsers open: ask which one holds the file, off the main
                    // thread (lsof takes a moment); the ring is plain blue until the answer comes.
                    let key = url.lastPathComponent
                    lookingUp.insert(key)
                    DispatchQueue.global(qos: .utility).async {
                        let pid = Self.pidHolding(url)
                        DispatchQueue.main.async {
                            self.lookingUp.remove(key)
                            guard let pid, self.inProgress[key] != nil else { return }
                            let p = NSRunningApplication(processIdentifier: pid)?.bundleURL?.path ?? ""
                            let app = p.range(of: ".app/").map { String(p[..<$0.lowerBound]) + ".app" } ?? p
                            guard !app.isEmpty else { return }
                            let icon = appIcon(atPath: app)
                            self.appCache[key] = (icon, appColor(for: icon))
                            self.update()
                        }
                    }
                }
            }
        }
        guard let path, !path.isEmpty else { return nil }
        let icon = appIcon(atPath: path)
        let result = (icon, appColor(for: icon))
        appCache[url.lastPathComponent] = result
        return result
    }

    /// The process that has a file open (asks lsof once per download).
    private static func pidHolding(_ url: URL) -> pid_t? {
        guard let data = runTool("/usr/sbin/lsof", ["-t", url.path], limit: 5, usage: "showDownloads") else { return nil }
        let out = String(data: data, encoding: .utf8) ?? ""
        return out.split(separator: "\n").first.flatMap { pid_t($0) }
    }

    private func update() {
        let _u = Usage.begin("showDownloads"); defer { Usage.end(_u) }
        // Paused or abandoned downloads (Safari keeps .download files to resume later; a crashed
        // browser can leave a .crdownload) stop changing — hide anything idle for 30 s.
        let active = inProgress.values.map { ($0, lastChange($0)) }
            .filter { Date().timeIntervalSince($0.1) < 30 }
        // Show the download that most recently changed.
        guard let (url, _) = active.max(by: { $0.1 < $1.1 }) else { onChange?(nil); return }
        var name = finalName(url.lastPathComponent)
        if name.hasPrefix("Unconfirmed ") { name = realName(url) ?? "Downloading…" }
        var (fraction, bytes, total) = progress(of: url)
        // Round to what's visible (0.1 MB, 1%), so the island only redraws when the text or ring changes.
        bytes = bytes / 100_000 * 100_000
        fraction = fraction.map { ($0 * 100).rounded(.down) / 100 }
        let app = downloadingApp(url)
        onChange?(DownloadInfo(name: name, fraction: fraction, bytes: bytes, count: active.count,
                               appIcon: app?.0, appTint: app?.1, total: total))
    }

    /// Browsers publish progress on the file for Finder's progress bar; read the same value.
    private func progress(of url: URL) -> (Double?, Int64, Int64?) {
        if url.pathExtension == "download" {                     // Safari: a bundle
            let inner = ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey])) ?? [])
                .compactMap { (try? $0.resourceValues(forKeys: [.fileSizeKey]))?.fileSize }.map(Int64.init).max() ?? 0
            if let (f, total) = publishedProgress(near: inner) { return (f, inner, total) }
            let info = NSDictionary(contentsOf: url.appendingPathComponent("Info.plist"))
            var so = (info?["DownloadEntryProgressBytesSoFar"] as? NSNumber)?.int64Value ?? 0
            let total = (info?["DownloadEntryProgressTotalToLoad"] as? NSNumber)?.int64Value ?? 0
            if total > 0 { return (Double(so) / Double(total), so, total) }
            // No Info.plist: the data file inside shows the size; Finder's progress tag the fraction.
            let inside = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            so = inside.compactMap { (try? $0.resourceValues(forKeys: [.fileSizeKey]))?.fileSize }.map(Int64.init).max() ?? 0
            var buf = [CChar](repeating: 0, count: 64)
            let n = getxattr(url.path, "com.apple.progress.fractionCompleted", &buf, buf.count - 1, 0, 0)
            if n > 0, let f = Double(String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)), f > 0 {   // 0 = not reported yet
                return (min(f, 1), so, nil)          // % only; a total estimated from it can be far off
            }
            return (nil, so, nil)
        }
        let bytes = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
        var buf = [CChar](repeating: 0, count: 64)
        let n = getxattr(url.path, "com.apple.progress.fractionCompleted", &buf, buf.count - 1, 0, 0)
        if n > 0, let f = Double(String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)), f > 0 {   // 0 = not reported yet
            return (min(f, 1), bytes, publishedProgress(near: bytes)?.1)
        }
        if let (f, total) = publishedProgress(near: bytes) { return (f, bytes, total) }
        return (nil, bytes, nil)
    }

    /// The progress a browser publishes for Finder (Chromium always, Safari too). It doesn't say
    /// which file it's for, so take the one whose byte count is closest to this file's size.
    private func publishedProgress(near bytes: Int64) -> (Double, Int64)? {
        let candidates = published.filter { !$0.isFinished && $0.totalUnitCount > 0 }
        guard let best = candidates.min(by: { abs($0.completedUnitCount - bytes) < abs($1.completedUnitCount - bytes) }),
              candidates.count == 1 || abs(best.completedUnitCount - bytes) < 8_000_000 else { return nil }
        let f = Double(best.completedUnitCount) / Double(best.totalUnitCount)
        return f > 0 ? (min(f, 1), best.totalUnitCount) : nil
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

// MARK: - Window that accepts clicks without stealing focus (never takes the keyboard)

final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Receives the end of a clipboard row's drag (SwiftUI's hosting view is a drag source of its own).
final class ClipDragSource: NSObject, NSDraggingSource {
    var onEnded: ((NSPoint, NSDragOperation) -> Void)?
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onEnded?(screenPoint, operation)
    }
}

final class IslandHostingView<V: View>: NSHostingView<V> {
    /// A clipboard row's drag ended: where (screen point) and what the app did with it ([] = refused).
    var onDragEnded: ((NSPoint, NSDragOperation) -> Void)? {
        get { dragSource.onEnded } set { dragSource.onEnded = newValue }
    }
    private let dragSource = ClipDragSource()

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// A right-click on the island does nothing (Clear History is 🗑 beside 📋; settings are ⚙︎ beside Siri).
    override func rightMouseDown(with event: NSEvent) {}

    /// Starts a drag of these items with this picture under the pointer.
    func startDrag(_ writers: [NSPasteboardWriting], image: NSImage) -> Bool {
        guard let event = NSApp.currentEvent,
              [.leftMouseDown, .leftMouseDragged].contains(event.type), !writers.isEmpty else { return false }
        let at = convert(event.locationInWindow, from: nil)
        let items = writers.enumerated().map { i, w -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: w)
            let size = image.size
            let origin = NSPoint(x: at.x - size.width / 2 + CGFloat(i) * 3, y: at.y - size.height / 2 - CGFloat(i) * 3)
            item.setDraggingFrame(NSRect(origin: origin, size: size), contents: image)
            return item
        }
        let session = beginDraggingSession(with: items, event: event, source: dragSource)
        session.animatesToStartingPositionsOnCancelOrFail = true
        return true
    }
}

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

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = IslandModel()
    private var panel: IslandPanel!
    private var host: IslandHostingView<IslandView>!
    private let media = MediaWatcher()
    private let downloads = DownloadWatcher()
    private let audioTap = AudioLevelTap()
    private var silentSince: Date?
    private var lastTapRestart = Date.distantPast
    private var lastLevels: [Float] = []
    private var lastLevelsAt = Date()
    private let clipWatcher = ClipboardWatcher()
    private let shotWatcher = ScreenshotWatcher()

    private var screen: NSScreen?
    private var notchCenterX: CGFloat = 0
    private let canvas = CGSize(width: 640, height: 420)   // transparent window the island draws in

    private var lastBattery: BatteryInfo?
    private var lastOutput: String?
    private var lastOutputBluetooth = false
    private var lastOutputID = AudioObjectID(0)
    private var userPickedOutputAt = Date.distantPast
    /// Pause music when headphones disconnect, like iPhone (a setting in the settings window).
    /// Settings: the ▶ beside an alert shows what it looks like (sample values; your own where Island
    /// knows them). Shown even when that alert is switched off, so you can decide.
    private func previewAlert(_ key: String) {
        let pct = model.battery?.percent ?? 62
        let n: Notice
        switch key {
        case "alertPower": n = Notice(symbol: "bolt.fill", tint: .green, title: "Charging", subtitle: "", trailing: "\(pct)%", trailingTint: .green)
        case "chargerWatts":     // your charger's watts while one is plugged in, else an example
            let d = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any]
            let w = (d?[kIOPSPowerAdapterWattsKey] as? Int).flatMap { $0 > 0 ? $0 : nil } ?? 96
            n = Notice(symbol: "bolt.fill", tint: .green, title: "Charging", subtitle: "", trailing: "\(pct)% · \(w) W", trailingTint: .green)
        case "alertLowBattery":
            n = Notice(symbol: "battery.25percent", tint: .red, title: "Battery", subtitle: "",
                       trailing: "\(lowBatteryLevels.first ?? 20)%", trailingTint: .red)
        case "alertHeadphones": n = Notice(symbol: "headphones", tint: islandWhite, title: "Connected", subtitle: "Headphones", trailing: "80%", trailingTint: .green)
        case "alertScreens": n = Notice(symbol: "ipad.landscape", tint: islandWhite, title: "iPad", subtitle: "", trailing: "Extended")
        case "alertDrives": n = Notice(symbol: "externaldrive.fill", tint: islandWhite, title: "T7", subtitle: "", trailing: "412 GB Free", trailingTint: .gray)
        case "alertStorage":
            let gb = UserDefaults.standard.object(forKey: "storageLimit") as? Double ?? 10
            n = Notice(symbol: "internaldrive.fill", tint: .orange, title: "Storage", subtitle: "",
                       trailing: "\(String(format: "%g", gb * 0.84)) GB Free", trailingTint: .orange)
        case "alertNetwork":
            n = Notice(symbol: "wifi", tint: .green, title: "Online", subtitle: "",
                       trailing: shortName(Self.wifiName() ?? "Wi-Fi", room: wingValueRoom, medium: true), trailingTint: islandWhite)
        case "alertHot": n = Notice(symbol: "thermometer.high", tint: .orange, title: "Throttling", subtitle: "", trailing: "Overheating", trailingTint: .orange)
        case "alertApps":
            let icon = appIcon(atPath: "/Applications/Safari.app")
            n = Notice(symbol: "checkmark.circle.fill", tint: .green, title: "Installed", subtitle: "", trailing: "Safari",
                       trailingTint: Color(nsColor: appColor(for: icon)), trailingIcon: icon)
        case "alertAccessibility":
            n = Notice(symbol: "hand.raised.fill", tint: .orange, title: "Accessibility", subtitle: "", trailing: "Off", trailingTint: .orange, scrollsLong: true)
        case "alertUpdate":
            n = Notice(symbol: "arrow.down.circle.fill", tint: .blue, title: "Island", subtitle: "", trailing: "Update", trailingTint: .blue,
                       opensApp: "https://github.com/\(ProblemReport.repo)")      // a click opens Island's page, like the real one
        case "alertClaude":
            let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop").map { appIcon(atPath: $0.path) }
            n = Notice(symbol: "asterisk", tint: islandWhite, title: "Claude", subtitle: "", trailing: "Done", leadingIcon: icon, isAppAlert: true)
        default: return
        }
        show(n, for: 3)
    }

    /// Settings: Reset… — every setting back to how Island started. Clipboard copies are kept.
    private func resetSettings() {
        let d = UserDefaults.standard
        let keys = ["showMusic", "liveBars", "songRing", "keyboardLightKeys", "hideFromSharing", "hideWhenMirrored", "alertsOnLockScreen"]
            + Array(SettingsWindow.flagKeys) + Array(SettingsWindow.choices.keys)
        keys.forEach { d.removeObject(forKey: $0) }
        model.showMusic = true; model.songRing = true; model.showDevices = true
        refreshMusic(); updateAudioTap(); hideWindowsFromCapture(); updateClipboardKey(); showTasks(); updateMirrorHide()
        forgetOldClips(); refreshDevices(force: true); watchPasteKey()   // every switch back on
        AutoPlayer.shared.setEnabled(true); updateBackgroundWork()
        if settingsWindow.isOpen { usageMeter.start() }                  // Measure costs is back on
    }

    /// Settings: Alerts → Low battery levels ("20,10,5" unless changed).
    private var lowBatteryLevels: [Int] {
        let l = (UserDefaults.standard.string(forKey: "lowBatteryLevels") ?? "20,10,5").split(separator: ",").compactMap { Int($0) }
        return l.isEmpty ? [20, 10, 5] : l
    }
    /// A switch in the settings window (all on unless turned off there): see SettingsWindow.flagRows.
    private func allows(_ key: String) -> Bool {
        func on(_ k: String) -> Bool { UserDefaults.standard.object(forKey: k) as? Bool ?? true }
        return on(key) && (!key.hasPrefix("alert") || on("alertsAll"))      // All alerts off: every alert
    }
    // MARK: Extras (each behind its own Settings switch)

    /// Settings: Lighter bars on battery: in Low Power Mode, or on battery under 20%.
    private var lightSkip = false
    private var lightBars: Bool {
        guard allows("lighterBars") else { return false }
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return true }
        if let b = lastBattery, !b.onAC, b.percent < 20 { return true }
        return false
    }

    /// Settings: Charger power: "62% · 68 W", the watts macOS reports the moment it's plugged in
    /// (what the charger and the Mac agreed on); just "62%" when off or not known.
    private func chargingValue(_ percent: Int) -> String {
        guard allows("chargerWatts"),
              let d = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any],
              let w = d[kIOPSPowerAdapterWattsKey] as? Int, w > 0 else { return "\(percent)%" }
        return "\(percent)% · \(w) W"
    }

    /// Settings: Accessibility off. Looked at every 10 s (a quick question to macOS): when Island
    /// loses the permission, it says so once, in orange; a click opens the page to switch it back on.
    /// When it comes back, the key watchers start again.
    static let accessibilitySettings = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    private var axWasTrusted: Bool?
    private func checkAccessibility() {
        let now = AXIsProcessTrusted()
        defer { axWasTrusted = now }
        guard let was = axWasTrusted, was != now else {
            // Started without it (and not a fresh install asking right now): say so once.
            if axWasTrusted == nil, !now, allows("alertAccessibility") { DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
                guard let self, !AXIsProcessTrusted(), self.allows("alertAccessibility") else { return }
                self.showAccessibilityOff() } }
            return
        }
        if !now { if allows("alertAccessibility") { showAccessibilityOff() } }
        else { restartKeyWatchers() }
    }
    private func showAccessibilityOff() {
        showWhenFree(Notice(symbol: "hand.raised.fill", tint: .orange, title: "Accessibility", subtitle: "",
                            trailing: "Off", trailingTint: .orange, opensApp: Self.accessibilitySettings, urgent: true,
                            scrollsLong: true), for: 6)
    }

    /// The ⌥V shortcut, the keyboard light keys and the ⌘V watcher, each as its setting says.
    private func restartKeyWatchers() {
        if hotKeyStatus != noErr { updateClipboardKey() }
        guard AXIsProcessTrusted() else { return }
        if keyboardLightKeys, backlightReady {
            if let t = backlightTap { if !CGEvent.tapIsEnabled(tap: t) { CGEvent.tapEnable(tap: t, enable: true) } }
            else { watchBacklightKeys() }
        }
        if allows("clipPastedAlert"), pasteKeyMonitor == nil { watchPasteKey() }
    }

    /// Settings: Self-check. Every 6 hours and after waking: the shortcut, key watchers, background
    /// watchers and the music listener are put back if any stopped. Only restores what the settings
    /// already say; changes nothing else.
    private var lastSelfCheck = Date()
    private func selfCheck(force: Bool = false) {
        guard allows("selfCheck"), force || Date().timeIntervalSince(lastSelfCheck) > 6 * 3600 else { return }
        lastSelfCheck = Date()
        restartKeyWatchers()
        updateBackgroundWork()
        updateAudioTap()
    }

    /// Settings: Island updates, Auto update, and General > Updates > Check Now. Once a day (or at once for
    /// Check Now) GitHub is asked how many commits Island's page has beyond the one this copy was built
    /// from (only that commit's id is sent). Only a change to the app's own code counts as an update.
    private func checkForUpdate(manual: Bool = false) {
        let d = UserDefaults.standard
        let auto = d.bool(forKey: "autoUpdate")
        guard manual || auto || allows("alertUpdate") else { return }
        if !manual { guard Date().timeIntervalSince1970 - d.double(forKey: "updateCheckedAt") > 24 * 3600 else { return } }
        func say(_ word: String, _ symbol: String, _ tint: Color, opens: String? = nil) {
            DispatchQueue.main.async { [weak self] in
                self?.show(Notice(symbol: symbol, tint: tint, title: "Island", subtitle: "", trailing: word, trailingTint: tint,
                                  opensApp: opens), for: 3)
            }
        }
        let build = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "").replacingOccurrences(of: "-changes", with: "")
        guard build.count >= 7, build.allSatisfy(\.isHexDigit),
              let url = URL(string: "https://api.github.com/repos/\(ProblemReport.repo)/compare/\(build)...main") else {
            if manual { say("Can't Check", "exclamationmark.circle.fill", .gray) }
            return
        }
        d.set(Date().timeIntervalSince1970, forKey: "updateCheckedAt")
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue("Island", forHTTPHeaderField: "User-Agent")
        URLSession(configuration: .ephemeral).dataTask(with: req) { [weak self] data, response, _ in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard let json = data.flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any],
                  let ahead = json["ahead_by"] as? Int else {
                // A build GitHub doesn't have (404: built from code not pushed yet) is newer than GitHub's.
                if code == 404 || code == 422 { if manual { say("Up to Date", "checkmark.circle.fill", .green) }; return }
                // Offline, or GitHub busy / limiting: asked again in an hour, not a day later.
                d.set(Date().timeIntervalSince1970 - 23 * 3600, forKey: "updateCheckedAt")
                if manual { say("Can't Check", "exclamationmark.circle.fill", .gray) }
                return
            }
            // Only a change to the app's own code is an update: a README or test-script commit isn't.
            let changed = (json["files"] as? [[String: Any]] ?? []).compactMap { $0["filename"] as? String }
            let appFiles: Set<String> = ["main.swift", "nowplaying-helper.swift", "brave-host.swift", "Info.plist"]
            guard ahead > 0, changed.contains(where: appFiles.contains) else {
                if manual { say("Up to Date", "checkmark.circle.fill", .green) }
                return
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if d.bool(forKey: "autoUpdate"), self.startUpdate() { return }
                guard manual || self.allows("alertUpdate") else { return }
                let n = Notice(symbol: "arrow.down.circle.fill", tint: .blue, title: "Island", subtitle: "",
                               trailing: "Update", trailingTint: .blue, opensApp: "https://github.com/\(ProblemReport.repo)")
                if manual { self.show(n, for: 5) } else { self.showWhenFree(n, for: 5) }
            }
        }.resume()
    }

    /// Settings: Auto update. update.sh from the folder Island was built from (a git clone or a ZIP from
    /// GitHub) gets the newer code and runs build.sh, which installs it and restarts Island. It runs as its
    /// own short launchd job, because build.sh stops Island, which would stop anything Island started.
    /// False: it can't start, so the alert shows instead.
    private var updateStartedAt = Date.distantPast
    private func startUpdate() -> Bool {
        // One at a time: starting again would stop a build that's under way (and could leave it half installed).
        if Date().timeIntervalSince(updateStartedAt) < 600 { return true }
        let folder = Bundle.main.infoDictionary?["IslandProjectFolder"] as? String ?? ""
        let build = (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "").replacingOccurrences(of: "-changes", with: "")
        let fm = FileManager.default
        guard !folder.isEmpty, fm.isExecutableFile(atPath: folder + "/build.sh"), fm.fileExists(atPath: folder + "/update.sh") else { return false }
        let log = NSHomeDirectory() + "/Library/Application Support/Island.noindex/update.log"
        try? fm.removeItem(atPath: log)
        let label = "local.island.update"
        // A copy outside the folder: a ZIP update replaces the folder while the script runs.
        let tmp = fm.temporaryDirectory
        let scriptURL = tmp.appendingPathComponent("island-update.sh"), plistURL = tmp.appendingPathComponent("\(label).plist")
        let plist: [String: Any] = ["Label": label, "RunAtLoad": true,
                                    "ProgramArguments": ["/bin/zsh", scriptURL.path, folder, ProblemReport.repo, build, log, label]]
        do {
            try? fm.removeItem(at: scriptURL)
            try fm.copyItem(atPath: folder + "/update.sh", toPath: scriptURL.path)
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: plistURL)
        } catch { return false }
        func launchctl(_ args: [String]) -> Int32 {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/launchctl"); p.arguments = args
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            do { try p.run() } catch { return -1 }
            p.waitUntilExit(); return p.terminationStatus
        }
        let domain = "gui/\(getuid())"
        _ = launchctl(["bootout", "\(domain)/\(label)"])
        guard launchctl(["bootstrap", domain, plistURL.path]) == 0 else { return false }
        updateStartedAt = Date()
        show(Notice(symbol: "arrow.triangle.2.circlepath", tint: .blue, title: "Island", subtitle: "", trailing: "Updating", trailingTint: .blue), for: 3)
        watchUpdate(log: log, tries: 0)
        return true
    }

    /// While an update runs: if it fails, say so (click opens Island's page). If it works, build.sh
    /// restarts Island and this stops with it.
    private func watchUpdate(log: String, tries: Int) {
        guard tries < 120 else { return }                                    // 10 minutes
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self else { return }
            let text = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
            if text.contains("status=fail") {
                self.updateStartedAt = .distantPast
                self.show(Notice(symbol: "exclamationmark.circle.fill", tint: .orange, title: "Island", subtitle: "", trailing: "Update Failed",
                                 trailingTint: .orange, opensApp: "https://github.com/\(ProblemReport.repo)"), for: 5)
            } else if !text.contains("status=ok") { self.watchUpdate(log: log, tries: tries + 1) }
        }
    }

    /// Settings: Copy text from pictures. macOS's own text recognition (Vision), on this Mac;
    /// the words go on the clipboard (and into the list) as text.
    private func copyText(from c: ClipItem) {
        guard let data = c.data ?? c.image?.tiffRepresentation else {      // the picture can't be read: say so
            show(Notice(symbol: "text.viewfinder", tint: islandWhite, title: "Text", subtitle: "",
                        trailing: "None Found", trailingTint: .gray), for: 2); return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            try? VNImageRequestHandler(data: data).perform([request])
            let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
            DispatchQueue.main.async {
                guard let self else { return }
                if text.isEmpty {
                    self.show(Notice(symbol: "text.viewfinder", tint: islandWhite, title: "Text", subtitle: "",
                                     trailing: "None Found", trailingTint: .gray), for: 2)
                    return
                }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                self.show(Notice(symbol: "text.viewfinder", tint: islandWhite, title: "Text", subtitle: "",
                                 trailing: "Copied", trailingTint: .green), for: 2)
            }
        }
    }

    /// Watchers that run only while their setting is on: switched off, they stop listening and
    /// reading altogether (not just hide what they find). Called at launch and on every change.
    private func updateBackgroundWork() {
        if allows("showDownloads") { downloads.start() } else { downloads.stop() }
        if allows("showCopies") { copies.start(); backups.start() } else {
            let was = backups.isRunning
            copies.stop(); backups.stop()
            if was || !backupMountsKnown {      // once: Storage alerts still leave the backup disk out
                backupMountsKnown = true
                backups.refreshBackupMounts {}
            }
        }
        if allows("clipScreenshots") { shotWatcher.refresh() } else { shotWatcher.stop() }
        // New apps back on: what's in Applications now is the starting point, so an app that arrived
        // while it was off isn't news, and the next install is.
        if allows("alertApps"), appsStale {
            appsStale = false; knownApps = Self.installedApps(); pendingApps = []; removedApps = [:]
        }
        // Network back on (not at launch: the first update does that): learn where things stand now,
        // quietly, so the next change is told.
        let netOn = allows("alertNetwork")
        defer { netWasOn = netOn }
        if netOn, netWasOn == false, Date() > fakeNetUntil {
            let path = netMonitor.currentPath
            netOnline = path.status == .satisfied
            netHotspot = netOnline == true && path.isExpensive
                && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
        }
    }
    private var backupMountsKnown = false
    private var netWasOn: Bool?

    private var pauseOnDisconnect: Bool { UserDefaults.standard.object(forKey: "pauseOnDisconnect") as? Bool ?? true }
    private var pauseForOtherAudio: Bool { UserDefaults.standard.object(forKey: "pauseForOtherAudio") as? Bool ?? true }
    /// When each other app's sound started, and which starts were already handled.
    private var otherAudioSince: [AudioObjectID: Date] = [:]
    private var otherAudioHandled: Set<AudioObjectID> = []
    private var loudnessProbes: [AudioObjectID: LoudnessProbe] = [:]
    private var probeFailed: Set<AudioObjectID> = []
    /// Apps Island paused the music for; they're still measured while the music is off.
    private var pausedFor: Set<AudioObjectID> = []
    /// When the music was paused for each app (Live Music Bars off: watched for 60 s after that).
    private var pausedAt: [AudioObjectID: Date] = [:]
    /// Live Music Bars off: apps already checked for this play session (checks are kept short).
    private var probeDone: Set<AudioObjectID> = []
    /// False until the first check after launch: sounds already playing then are not "new".
    private var otherAudioPrimed = false
    private var musicWasPlaying = false
    /// Apps that had sound open when you started the music (a video paused on a site, a browser…):
    /// Island never pauses the music for them, even when their sound starts later. By app, with
    /// when each last had sound open; dropped after 5 minutes without any (tab or app closed).
    private var keptApps: [String: Date] = [:]
    private var resumeQuietSince: Date?
    private var restTick = 0
    private var playerMuted = false
    private var lastEndCheck = Date.distantPast
    private var otherAudioTick = 0
    private var lastSources: [OtherAudio.Source]?
    /// Live bars listen to the music app's audio; off = idle animation and no audio listening.
    private var liveBars: Bool { UserDefaults.standard.object(forKey: "liveBars") as? Bool ?? true }
    private var leftSince: Date?
    private var hoverSince: Date?
    /// How long the pointer must rest on the island before it reacts (so passing over it doesn't
    /// wake it). Set in the settings window (Peek after).
    private var hoverDelay: TimeInterval { UserDefaults.standard.object(forKey: "hoverDelay") as? Double ?? 1.0 }
    private var powerSource: CFRunLoopSource?
    private var clipsWatch: AnyCancellable?          // keeps Settings' Clear History in step with the list
    private var closeWatch: AnyCancellable?          // the island closing (from anywhere) stops the ring's steps


    func applicationDidFinishLaunching(_ notification: Notification) {
        // Extras added later start off; turned on in Settings. (Every other switch starts on.)
        UserDefaults.standard.register(defaults: ["lighterBars": false, "chargerWatts": false, "alertUpdate": false, "autoUpdate": false,
                                                  "clipCopyText": false, "selfCheck": false])
        Motion.follow()
        clipsWatch = model.$clips.map(\.isEmpty).removeDuplicates().sink { [weak self] empty in
            self?.settingsWindow.clipsChanged(empty: empty)
        }
        closeWatch = model.$expanded.removeDuplicates().sink { [weak self] open in
            if !open { self?.stopRingTurn() }
        }
        NotificationCenter.default.addObserver(forName: Motion.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.model.reduceMotion != Motion.reduced else { return }
            self.model.reduceMotion = Motion.reduced
        }
        // Nothing left behind: test and debug outputs from a previous run go (only the app and its two
        // commands live in Island.noindex). Test hooks write them again when asked.
        if !UserDefaults.standard.bool(forKey: "debugLogs") {
            let dir = NSHomeDirectory() + "/Library/Application Support/Island.noindex/"
            for f in ["status.txt", "glide.txt", "levels.txt", "raw.txt", "case.log", "watchdog.log", "hover.log", "ring.log", "pause.log"] {
                try? FileManager.default.removeItem(atPath: dir + f)
            }
        }
        Watchdog.start()
        // Crashed or froze last time: say so once, a little after starting; a click opens the report.
        ProblemReport.checkLastRun { [weak self] in
            self?.showWhenFree(Notice(symbol: "exclamationmark.triangle.fill", tint: .orange, title: "Restarted",
                                      subtitle: "", trailing: "Report", trailingTint: .orange, opensApp: "report"), for: 8)
        }
        try? FileManager.default.removeItem(at: Self.dragFolder)     // a dragged picture left from last time
        let actions = IslandActions(
            playPause: { [weak self] in self?.mediaCommand("playpause") },
            chooseOutput: { [weak self] in self?.showOutputMenu() },
            next: { [weak self] in self?.mediaCommand("next track") },
            previous: { [weak self] in self?.mediaCommand("previous track") },
            expand: { [weak self] in self?.expand() },
            toggleClipboard: { [weak self] in
                self?.model.now = Date(); self?.model.clipPointerY = nil; self?.model.clipScrollY = 0; self?.model.showingClipboard.toggle()
            },
            clearClips: { [weak self] in self?.clearClipsButton() },
            openSiri: { [weak self] in self?.openSiri() },
            openSettings: { [weak self] in self?.openSettings() },
            copyClip: { [weak self] c in self?.copyClip(c, plain: NSEvent.modifierFlags.contains(.option)) },
            deleteClip: { [weak self] c in self?.deleteClip(c) },
            openClipboard: { [weak self] in self?.openClipboard() },
            pinClip: { [weak self] c in self?.togglePin(c) },
            openClip: { [weak self] c in self?.openClip(c) },
            copyText: { [weak self] c in self?.copyText(from: c) },
            dragClip: { [weak self] c in self?.startDrag(c) },
            undoPause: { [weak self] in self?.undoPause() },
            openPlayer: { [weak self] in self?.openPlayer() },
            seek: { [weak self] f in self?.seek(to: f) },
            openApp: { [weak self] id in self?.openApp(id) })

        panel = IslandPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Never in screen shares, recordings or screenshots (Zoom, Meet, Teams, FaceTime, QuickTime,
        // ⇧⌘3…): others see the plain notch area. Test hook "capture:on" shows it until a restart.
        panel.sharingType = hideFromSharing ? .none : .readOnly
        // Its menus too (the output device menu): each menu window is hidden the moment it opens.
        for name in [NSMenu.didBeginTrackingNotification, NSWindow.didChangeOcclusionStateNotification,
                     NSWindow.didUpdateNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                self?.hideWindowsFromCapture(note.object as? NSWindow)    // a menu: every window
            }
        }
        // Above the menu bar: macOS draws its menu-bar tint at a high level, so lower levels look brown.
        // Highest level: macOS 27 draws its menu-bar tint above even screen-saver-level windows.
        // The window is transparent and click-through except where the island is drawn.
        panel.level = islandLevel
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.isMovable = false

        host = IslandHostingView(rootView: IslandView(m: model, actions: actions))
        host.onDragEnded = { [weak self] p, op in self?.dragEnded(at: p, operation: op) }
        panel.contentView = host

        placeOnNotchScreen()
        NotificationCenter.default.addObserver(self, selector: #selector(placeOnNotchScreen),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        // Other screens (iPad, monitor, TV): every display change, mirrored ones included.
        CGDisplayRegisterReconfigurationCallback({ _, flags, ctx in
            guard !flags.contains(.beginConfigurationFlag), let ctx else { return }
            let me = Unmanaged<AppDelegate>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.async { me.screensChanged() }
        }, Unmanaged.passUnretained(self).toOpaque())
        updateScreenLinks(announce: false)

        // Pointer tracking (cheap polling of the pointer position; needs no permissions).
        let pointer = Timer(timeInterval: 0.06, target: self, selector: #selector(trackPointer), userInfo: nil, repeats: true)
        RunLoop.main.add(pointer, forMode: .common)

        // Clock + timer + music, once a second.
        let tick = Timer(timeInterval: 1, target: self, selector: #selector(everySecond), userInfo: nil, repeats: true)
        let audioTick = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.checkOtherAudio(now: Date())
            self?.updateResting()
            self?.checkClipboard()          // twice a second, so "Copied" follows ⌘C quickly
        }
        audioTick.tolerance = 0.1
        RunLoop.main.add(audioTick, forMode: .common)
        RunLoop.main.add(tick, forMode: .common)

        startBatteryWatch()
        startDownloadWatch()
        startCustomActivities()
        startLowPowerWatch()
        startThermalWatch()
        startDiskWatch()
        startAppInstallWatch()
        startSystemWatch()
        startHeadphoneWatch()
        startInputDeviceWatch()
        audioTap.onLevels = { [weak self] levels in self?.levelsArrived(levels) }
        // Muted or at 0 (or back): the bars rest or wake at once, told by macOS rather than asked.
        OutputSilence.shared.onChange = { [weak self] silent in
            self?.macSilent = silent
            WaveformDriver.shared.setSilent(silent)
        }
        OutputSilence.shared.onFormat = { [weak self] in
            if self?.audioTap.isRunning == true { self?.audioTap.updateDelay() }
        }
        updateOutputInfo()
        startMusicWatch()
        usageMeter.helperPID = { AutoPlayer.shared.helperPID }
        usageMeter.isOn = { [weak self] k in self?.featureOn(k) ?? false }
        registerClipboardKey()
        shotWatcher.onShot = { [weak self] url in self?.addScreenshot(url) }
        clipWatcher.onRemote = { [weak self] item in self?.addRemoteCopy(item) }
        if allows("clipPastedAlert") { watchPasteKey() }   // Settings: Pasted alert off: ⌘V isn't watched at all
        backlight.prepare { [weak self] ok in self?.backlightReady = ok; if ok { self?.watchBacklightKeys() } }
        if allows("clipScreenshots") { shotWatcher.refresh() }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.audioTap.isRunning else { return }
            self.audioTap.stop()
            self.updateAudioTap()                // same rules as always: not while locked / away
            self.lastLevelsAt = Date()
        }

        // Hide while the screen saver runs or the Mac is locked (the island sits above those layers).
        let dnc = DistributedNotificationCenter.default()
        // …and while you're away (screen saver, locked, display asleep) stop all listening too, so
        // macOS's recording dot goes off; everything starts again when you're back.
        for (name, flag, on) in [("com.apple.screensaver.didstart", 0, true), ("com.apple.screensaver.didstop", 0, false),
                                 ("com.apple.screenIsLocked", 1, true), ("com.apple.screenIsUnlocked", 1, false)] {
            dnc.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                if flag == 1, on { self?.lockedAt = Date() }
                self?.setAway(flag, on)
            }
        }
        let wsnc = NSWorkspace.shared.notificationCenter
        wsnc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.setAway(2, true) }
        wsnc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.setAway(2, false) }
        // Going to sleep (the lid closing, the Apple menu): the open island closes first, in case the
        // screens-asleep notice comes late or not at all.
        wsnc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.closeForAway() }
        // Woken up: back on the notch, even if the screens changed while asleep without telling us.
        wsnc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { self?.selfCheck(force: true) }   // Settings: Self-check
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.placeOnNotchScreen() }
        }

        // Test hook: `./test.sh <state>` (see test.sh).
        dnc.addObserver(forName: Notification.Name("local.island.test"), object: nil, queue: .main) { [weak self] n in
            self?.runTest(n.object as? String ?? "")
        }
    }

    // MARK: Placement

    /// Test hook "drawnnotch:on": act as a Mac without a notch, drawn 300 pt left of the real one so
    /// it can be seen. Off = follow the Mac.
    private var testDrawnNotch = false

    @objc private func placeOnNotchScreen() {
        if !testDrawnNotch, let s = NSScreen.screens.first(where: { $0.auxiliaryTopLeftArea != nil }),
           let left = s.auxiliaryTopLeftArea, let right = s.auxiliaryTopRightArea {
            screen = s
            model.drawnNotch = false
            model.notchWidth = right.minX - left.maxX
            model.notchHeight = s.safeAreaInsets.top
            notchCenterX = s.frame.minX + (left.maxX + right.minX) / 2
        } else if let s = NSScreen.screens.first {
            // No notch (an older MacBook, an iMac, a Mac mini or a MacBook with its lid closed): draw one
            // on the screen with the menu bar, as tall as the menu bar and as wide as a MacBook's notch.
            screen = s
            model.drawnNotch = true
            model.notchWidth = 185
            model.notchHeight = testDrawnNotch ? 24      // a no-notch Mac's menu bar
                : max(NSStatusBar.system.thickness, min(s.frame.maxY - s.visibleFrame.maxY, 40))
            notchCenterX = s.frame.midX - (testDrawnNotch ? 300 : 0)
        } else {
            screen = nil
            panel.orderOut(nil)          // no screen at all
            return
        }
        panel.setFrame(NSRect(x: notchCenterX - canvas.width / 2, y: (screen?.frame.maxY ?? 0) - canvas.height,
                              width: canvas.width, height: canvas.height), display: true)
        panel.orderFrontRegardless()
    }

    // MARK: Other screens

    private var screenNames: [CGDirectDisplayID: String] = [:]   // remembered while a screen shows in NSScreen
    private var links: [ScreenLink] = []
    private var lastScreenAlert = "none"          // for ./test.sh screens
    private var screenCheck: DispatchWorkItem?

    /// macOS goes through a few in-between states while connecting or switching: look once it settles.
    private func screensChanged() {
        screenCheck?.cancel()
        // Placed again too, once settled: macOS can send its screen-change notice before the screens
        // have their final size and place (closing the lid, docks, waking up).
        let work = DispatchWorkItem { [weak self] in self?.placeOnNotchScreen(); self?.updateScreenLinks(announce: true) }
        screenCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    /// Reads which other screens are connected and how; a short alert in the wings (only there) when one connects,
    /// switches between mirroring and extending, or goes.
    private func updateScreenLinks(announce: Bool) {
        let _u = Usage.begin("alertsAll"); defer { Usage.end(_u) }
        for s in NSScreen.screens {
            if let id = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value {
                screenNames[id] = s.localizedName
            }
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16); var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return }
        let before = links
        let externals = ids.prefix(Int(count)).filter { CGDisplayIsBuiltin($0) == 0 }
        links = externals.map { id in
            // A screen mirrored from the start never shows in NSScreen, so macOS hasn't said its name:
            // if it's the only one, it's the screen that was there before.
            let name = screenNames[id] ?? (externals.count == 1 && before.count == 1 ? nil : "Display")
            var l = Self.screenLink(name: name, mirroring: CGDisplayIsInMirrorSet(id) != 0)
            if name == nil, let was = before.first { l.name = was.name; l.symbol = was.symbol; l.brand = was.brand }
            if l.symbol == "display" { l.brand = Self.edidBrand(CGDisplayVendorNumber(id)) ?? l.brand }
            // An AirPlay TV's maker only while it has its factory name; a TV you renamed keeps your name.
            if l.symbol == "airplayvideo", let m = airplayMakers.known[l.name] { Self.apply(m, to: &l) }
            return l
        }
        updateMirrorHide()
        guard announce else { return }
        // Matched by name: macOS gives a screen a new number each time it comes back (and Sidecar
        // when switching mode), so numbers would make a reconnect look like a disconnect.
        // Gone first, then new or switched, so the alert left showing is the latest news.
        var unmatched = links
        for l in before {
            if let i = unmatched.firstIndex(where: { $0.name == l.name }) {
                let n = unmatched.remove(at: i)
                if n.mirroring != l.mirroring { announceScreen(n) }        // switched mode
            } else {
                announceScreenGone(l)
                lastScreenAlert = "\(l.name) Disconnected at \(Date())"
            }
        }
        // Connected. An AirPlay TV says who made it on the network; wait for that (at most 2 s) so a long
        // factory name can show as "LG TV". Announced only if it's still connected then, as it is then
        // (unplugged or switched meanwhile: no stale "Extended").
        for l in unmatched {
            guard l.symbol == "airplayvideo", airplayMakers.known[l.name] == nil else { announceScreen(l); continue }
            airplayMakers.lookup(l.name) { [weak self] m in
                guard let self, let i = self.links.firstIndex(where: { $0.name == l.name }) else { return }
                if let m { Self.apply(m, to: &self.links[i]) }
                self.announceScreen(self.links[i])
            }
        }
    }

    private let airplayMakers = AirPlayMakers()

    /// An AirPlay TV's maker, as the TV announces it: it stands in for a long factory name; a TV you
    /// renamed keeps your name, even one with another maker's name in it ("Sony Room" on a TCL TV).
    static func apply(_ m: AirPlayMakers.Maker, to l: inout ScreenLink) {
        if isFactoryName(l.name, brand: m.brand, model: m.model) { l.brand = m.brand; l.kind = m.kind } else { l.brand = nil }
    }

    /// "LG Display", "Sony TV" when the screen's own name is too long; "iPad" as it is.
    static func screenLabel(_ l: ScreenLink) -> String {
        l.symbol == "ipad.landscape" ? l.name
            : deviceLabel(name: l.name, brand: l.brand, kind: l.kind ?? (l.symbol == "airplayvideo" ? "TV" : "Display"))
    }

    /// A monitor's maker from the three-letter code in its EDID ("GSM" → LG, "DEL" → Dell).
    static func edidBrand(_ v: UInt32) -> String? {
        guard v != 0, v != 0xFFFF_FFFF else { return nil }
        let code = String([(v >> 10) & 0x1f, (v >> 5) & 0x1f, v & 0x1f].map { Character(UnicodeScalar(UInt8($0 + 64))) })
        return ["GSM": "LG", "LGD": "LG", "DEL": "Dell", "SAM": "Samsung", "SEC": "Samsung", "APP": "Apple", "BNQ": "BenQ",
                "AUS": "ASUS", "ACR": "Acer", "HWP": "HP", "HPN": "HP", "AOC": "AOC", "MSI": "MSI", "PHL": "Philips",
                "VSC": "ViewSonic", "LEN": "Lenovo", "ENC": "EIZO", "SNY": "Sony", "GBT": "Gigabyte", "XMI": "Xiaomi",
                "SHP": "Sharp", "VIZ": "Vizio", "HEC": "Hisense", "MEI": "Panasonic", "HWV": "Huawei"][code]
    }

    private func announceScreenGone(_ l: ScreenLink) {
        guard allows("alertScreens") else { return }
        showWhenFree(Notice(symbol: l.symbol, tint: islandWhite, title: Self.screenLabel(l), subtitle: "",
                    trailing: "Disconnected", trailingTint: .gray, scrollsLong: true), for: 3)
    }

    private func announceScreen(_ l: ScreenLink) {
        guard allows("alertScreens") else { return }
        showWhenFree(Notice(symbol: l.symbol, tint: islandWhite, title: Self.screenLabel(l), subtitle: "",
                            trailing: l.mode, scrollsLong: true), for: 3)
        lastScreenAlert = "\(l.name) \(l.mode) at \(Date())"
    }

    /// "Sidecar Display (AirPlay)" → iPad; "Living Room (AirPlay)" → Living Room, a TV; else the
    /// monitor's own name ("Display" if macOS hasn't said it yet, e.g. mirrored from the start).
    static func screenLink(name raw: String?, mirroring: Bool) -> ScreenLink {
        let raw = raw ?? "Display"
        if raw.localizedCaseInsensitiveContains("Sidecar") {
            return ScreenLink(name: "iPad", symbol: "ipad.landscape", mirroring: mirroring)
        }
        if raw.hasSuffix(" (AirPlay)") {
            let name = String(raw.dropLast(10))
            return ScreenLink(name: name, symbol: "airplayvideo", mirroring: mirroring, brand: brandIn(name))
        }
        return ScreenLink(name: raw, symbol: "display", mirroring: mirroring, brand: brandIn(raw))
    }

    /// Screen rectangle the island occupies in a given state.
    private func islandRect(_ state: IslandState) -> NSRect {
        guard let s = screen else { return .zero }
        let size = model.size(for: state)
        let r = NSRect(x: notchCenterX - size.width / 2, y: s.frame.maxY - size.height,
                       width: size.width, height: size.height)
        return r
    }

    // MARK: Pointer: lift on hover, collapse when leaving

    private var draggedClip: ClipItem?      // the row being dragged: "Dropped" shows the app it came from

    /// Above everything, menu bar and full-screen apps included.
    private let islandLevel = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))

    /// Starts dragging a row. The picture under the pointer is the row's text (or picture) only.
    private func startDrag(_ c: ClipItem) {
        draggedClip = c
        // macOS draws the drag picture at its dragging level, far below the island's: just under it
        // for the drag (still above the menu bar and menus), so the picture is in front of the island.
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.draggingWindow)) - 1)
        let picture = ClipRow(item: c, now: model.now, hover: false, dragging: true)
            .foregroundColor(.white)
            .padding(.horizontal, 4)                  // same room on both sides
            .frame(maxWidth: 260)
            .fixedSize()
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.black.opacity(0.85)))
        let image: NSImage? = MainActor.assumeIsolated {      // always called on the main thread
            let renderer = ImageRenderer(content: picture)
            renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
            return renderer.nsImage
        }
        guard let image, host.startDrag(dragWriters(c), image: image) else {
            panel.level = islandLevel; model.clipDragging = false; draggedClip = nil; return
        }
    }

    /// A copied picture has no file, and apps like Claude, Slack or a web upload box only take
    /// dropped files: so it also goes as a PNG file in Island's private temp folder, deleted again
    /// two minutes after the drop (and at launch). Apps that take pictures still get the picture.
    private func dragWriters(_ c: ClipItem) -> [NSPasteboardWriting] {
        guard c.kind == .image, c.file == nil, let d = c.data else { return ClipSense.dragWriters(c) }
        let fm = FileManager.default
        try? fm.removeItem(at: Self.dragFolder)
        dragFileRound += 1
        let png = c.dataType == .png ? d : Self.png(d)
        let url = Self.dragFolder.appendingPathComponent("Image.png")
        guard let png, (try? fm.createDirectory(at: Self.dragFolder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])) != nil,
              (try? png.write(to: url)) != nil
        else { return ClipSense.dragWriters(c) }
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        item.setData(d, forType: c.dataType ?? .png)
        return [item]
    }

    static let dragFolder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Island Drag")
    private var dragFileRound = 0

    /// The dragged picture's file goes once the receiving app has had time to read it.
    private func removeDragFile() {
        let round = dragFileRound
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in
            guard let self, self.dragFileRound == round else { return }    // a newer drag uses it now
            try? FileManager.default.removeItem(at: Self.dragFolder)
        }
    }

    /// macOS says the drag is over: where it was let go and whether the app took it.
    private func dragEnded(at p: NSPoint, operation: NSDragOperation) {
        panel.level = islandLevel
        let dragged = draggedClip; draggedClip = nil      // an image row's data isn't kept past the drag
        removeDragFile()
        model.clipDragging = false
        model.clipDragEndedAt = Date()      // the click that ended it isn't a click on a row
        if islandRect(model.state).insetBy(dx: -6, dy: -6).contains(p) { return }   // put back: nothing happened
        model.expanded = false; leftSince = nil
        // Only when the app accepted it (dropping on a window's background, or anything an app
        // refuses, says nothing).
        guard !operation.isEmpty, let app = Self.app(at: p) else { return }
        show(Self.moved("Dropped", dragged, to: app), for: 1.5)
    }

    /// The app whose window is under a screen point (frontmost first): where a drop lands.
    static func app(at p: NSPoint) -> NSRunningApplication? {
        guard let screenH = NSScreen.screens.first?.frame.height,
              let wins = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        let q = CGPoint(x: p.x, y: screenH - p.y)              // window bounds are top-left based
        let me = ProcessInfo.processInfo.processIdentifier
        for w in wins {
            // Only ordinary app windows (layer 0): the Dock, menu bar and other overlays sit above
            // everything in invisible full-screen windows and would always "win".
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0).contains(q),
                  let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy != .prohibited
            else { continue }
            return app
        }
        // Nothing but the desktop there: Finder puts it on the Desktop.
        return NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
    }

    static func icon(of app: NSRunningApplication) -> NSImage? {
        app.bundleURL.map { appIcon(atPath: $0.path) } ?? app.icon
    }

    /// Lights the clipboard row under the pointer (its time turns into pin / open / ✕).
    private func followClipPointer(_ p: NSPoint, inside: Bool) {
        var y: CGFloat? = nil
        if inside {
            var q = host.convert(panel.convertPoint(fromScreen: p), from: nil)
            if !host.isFlipped { q.y = host.bounds.height - q.y }       // SwiftUI frames are top-left
            let f = model.clipListFrame
            if f.contains(q) { y = q.y - f.minY }
        }
        if model.clipPointerY != y { model.clipPointerY = y }
    }

    @objc private func trackPointer() {
        guard let screen else { return }
        // Hidden (mirrored, screen saver, locked): clicks at the notch go to the menu bar, not to an
        // island nobody can see.
        if screenAway {
            if !panel.ignoresMouseEvents { panel.ignoresMouseEvents = true }
            hoverSince = nil
            return
        }
        if mirrorPeek, model.state != .clipboard { mirrorPeek = false; updateMirrorHide() }   // ⌥V's list closed
        let p = NSEvent.mouseLocation
        // Far below the closed island with nothing pending (no hover, not lifted, not open): nothing can
        // change, so skip working out the island's state and size (~17 times a second, most of the time).
        // 150 pt: the closed island is never taller than the menu bar plus a little.
        if p.y < screen.frame.maxY - 150, hoverSince == nil, leftSince == nil, !model.isOpen, !model.isLifted,
           panel.ignoresMouseEvents, !hoverNeedsLeave {
            if keyOpenUntil != .distantPast { keyOpenUntil = .distantPast }
            if clipKeysOn { stopClipKeys() }
            if let m = outsideClickMonitor { NSEvent.removeMonitor(m); outsideClickMonitor = nil }
            return
        }
        let state = model.state

        let inside = !model.drawnHidden && islandRect(state).insetBy(dx: -6, dy: -6).contains(p)
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
        followClipPointer(p, inside: inside && state == .clipboard)
        // While open, a click anywhere else closes it at once (only watched while it's open;
        // the click still goes to whatever you clicked).
        let open = state == .expanded || state == .clipboard
        if !open, keyOpenUntil != .distantPast { keyOpenUntil = .distantPast }   // ⌥V's time ends with that opening
        if state != .clipboard, clipKeysOn { stopClipKeys() }                    // …and so does typing in its list
        if open, outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
                self?.clickedOutside()
            }
        } else if !open, let m = outsideClickMonitor {
            NSEvent.removeMonitor(m); outsideClickMonitor = nil
        }

        switch state {
        case .expanded, .clipboard:
            if inside { leftSince = nil }
            else if leftSince == nil { leftSince = Date() }
            else if !outputMenuOpen, !SongProgressView.dragging, Date() > holdOpenUntil, Date() > keyOpenUntil,
                    NSEvent.pressedMouseButtons & 1 == 0,       // dragging a row out: stays until it's dropped
                    closeDelay >= 0, Date().timeIntervalSince(leftSince!) > closeDelay {
                model.expanded = false; leftSince = nil
            }
        case .idle, .compact:
            // React only after the pointer has rested here a moment; leaving reacts at once.
            if inside, hoverNeedsLeave {
                // just closed by a click inside it: wait for the pointer to leave first
            } else if inside {
                if hoverSince == nil { hoverSince = Date(); debugHoverLog("enter") }
                if !model.lifted, !model.videoFullScreen,
                   Date().timeIntervalSince(hoverSince!) >= hoverDelay { model.lifted = true }
            } else {
                hoverNeedsLeave = false
                if hoverSince != nil { debugHoverLog("leave") }
                hoverSince = nil
                if model.lifted { model.lifted = false }
            }
        default:
            hoverSince = nil
            if model.lifted { model.lifted = false }
        }
    }

    private var outsideClickMonitor: Any?
    /// A click inside the island closed it (Settings, Siri, a clipboard row…): the pointer is still
    /// resting on it, which would widen it again a second later. Resting counts again once it has left.
    private var hoverNeedsLeave = false
    /// Settings → General → Close the open island: seconds after the pointer leaves it (0.5 unless
    /// changed); -1: only a click outside closes it.
    private var closeDelay: Double { UserDefaults.standard.object(forKey: "closeDelay") as? Double ?? 0.5 }
    private func closeAfterClick() {
        stopClipKeys()          // before Island's own ⌘V goes to the app in front
        model.expanded = false; leftSince = nil
        hoverNeedsLeave = true; hoverSince = nil
    }

    private func clickedOutside() {
        guard [.expanded, .clipboard].contains(model.state), !outputMenuOpen, !SongProgressView.dragging, Date() > holdOpenUntil,
              !islandRect(model.state).insetBy(dx: -6, dy: -6).contains(NSEvent.mouseLocation) else { return }
        model.expanded = false; leftSince = nil
    }

    /// Reads the connected devices' batteries for the open island (on opening, every 15 s while open, and 1, 4 and 10 s after the sound output changes).
    /// Mac uptime of the last read (not the clock: setting the clock back would stop the reads).
    private var devicesReadAt: TimeInterval = -.infinity
    /// Numbers each read, so only the newest is shown. A plug-in or unplug updates the ring at once and
    /// counts as newer than any read already under way (which would put the old charging state back).
    private var devicesRead = 0, devicesShown = 0
    private var lastDocked: [String] = []               // which AirPods sit in their case, as last seen
    /// Whether each AirPods case was charging at the last look (nil: not seen yet, so nothing happens at
    /// launch or when a case first shows up already on its charger).
    private var caseWasCharging: [String: Bool] = [:]
    private var casePluggedAt = Date.distantPast

    /// The case going on its charger, and (island open) an AirPod going into its case or out.
    private var partsChecks = 0, partsTime: TimeInterval = 0     // for `./test.sh status`
    private func checkAirPodParts() {
        let _u = Usage.begin("showDevices"); defer { Usage.end(_u) }
        let started = CFAbsoluteTimeGetCurrent()
        defer { partsChecks += 1; partsTime += CFAbsoluteTimeGetCurrent() - started }
        let parts = airPodParts()
        checkCaseCharging(parts)
        if model.expanded {
            let docked = dockedAirPods(parts)
            if docked != lastDocked { lastDocked = docked; refreshDevices(force: true) }
        }
    }
    /// A line in Island.noindex/case.log (the last 50): when a case went on its charger and what the ring did.
    /// A line in Island.noindex/pause.log (the last 50): why "Pause for other sound" armed or paused.
    private func pauseLog(_ line: String) {
        guard UserDefaults.standard.bool(forKey: "debugLogs") else { return }   // only for testing: nothing kept otherwise
        let url = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Island.noindex/pause.log")
        let old = (try? String(contentsOf: url, encoding: .utf8))?.split(separator: "\n").suffix(49).joined(separator: "\n") ?? ""
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss.S"
        try? (old + (old.isEmpty ? "" : "\n") + f.string(from: Date()) + " " + line).write(to: url, atomically: true, encoding: .utf8)
    }
    private func caseLog(_ line: String) {
        guard UserDefaults.standard.bool(forKey: "debugLogs") else { return }   // only for testing: nothing kept otherwise
        let url = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Island.noindex/case.log")
        let old = (try? String(contentsOf: url, encoding: .utf8))?.split(separator: "\n").suffix(49).joined(separator: "\n") ?? ""
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
        try? (old + (old.isEmpty ? "" : "\n") + f.string(from: Date()) + " " + line).write(to: url, atomically: true, encoding: .utf8)
    }

    /// Each second: an AirPods case put on its charger while the island is open turns the ring to the
    /// case (level and bolt) for 3 s, then back to the AirPods; while closed, the next opening starts
    /// on it. Taken off its charger: the bolt goes at once. Nothing in the closed island itself.
    private func checkCaseCharging(_ parts: [String: [String: (percent: Int, inCase: Bool)]]) {
        var seen: [String: Bool] = [:]
        for (name, p) in parts {
            guard let c = p["Case"] else { continue }
            seen[name] = c.inCase
            if c.inCase, caseWasCharging[name] == false { caseChargingAlert(name: name, percent: c.percent) }
            if !c.inCase, caseWasCharging[name] == true { caseUnplugged(name: name, percent: c.percent) }
        }
        caseWasCharging = seen
    }

    /// Off its charger: the ring's case stops showing the bolt at once (not at the next full read).
    private func caseUnplugged(name: String, percent: Int) {
        caseLog("unplugged \(name) \(percent)% expanded=\(model.expanded)")
        if Date().timeIntervalSince(casePluggedAt) < 60 { casePluggedAt = .distantPast }   // no longer charging: nothing to show
        guard let i = model.devices.firstIndex(where: { $0.name == name }) else { return }
        var d = model.devices[i]
        d.caseLevel = percent; d.caseCharging = false
        devicesShown = devicesRead                     // a read already under way knows less: it's dropped
        model.devices[i] = d
    }

    /// On its charger: the ring's case gets the bolt at once, and shows for 3 s (now, or on the next opening).
    private func caseChargingAlert(name: String, percent: Int) {
        casePluggedAt = Date()                                   // closed now: shown when it next opens (within a minute)
        caseLog("plugged \(name) \(percent)% expanded=\(model.expanded) ring=\(model.devices.first?.name ?? "-")")
        if let i = model.devices.firstIndex(where: { $0.name == name }) {      // the ring's case, charging, at once
            var d = model.devices[i]
            d.caseLevel = percent; d.caseCharging = true
            if d.caseSymbol == nil { d.caseSymbol = caseSymbol(d.symbol) }
            devicesShown = devicesRead                 // a read already under way knows less: it's dropped
            model.devices[i] = d
        }
        guard model.expanded else { return }
        casePluggedAt = .distantPast                             // shown now, not again on the next opening
        guard model.devices.first?.name == name else { return }   // the ring shows another device
        showCaseFor3s()
    }
    /// The ring's steps after opening (or the case for 3 s): one timer, stopped when the island closes,
    /// so nothing keeps running while it's closed.
    private var ringTimer: Timer?
    private func stopRingTurn() {
        ringTimer?.invalidate()
        ringTimer = nil
    }
    private func startRingTimer(every seconds: TimeInterval, repeats: Bool, _ tick: @escaping (Timer) -> Void) {
        let t = Timer(timeInterval: seconds, repeats: repeats, block: tick)
        RunLoop.main.add(t, forMode: .common)          // keeps stepping while a menu is open
        ringTimer = t
    }

    /// The case right now for 3 s, then the AirPods (a case put on its charger while the island is open).
    private func showCaseFor3s() {
        stopRingTurn()
        model.ringName = nil                                     // back on the AirPods, then their case
        model.showingCase = true
        startRingTimer(every: 3, repeats: false) { [weak self] _ in
            self?.model.showingCase = false
            self?.ringTimer = nil
        }
    }

    /// Once per opening, 3 s apart: the first device (AirPods), its case, and then, if any device or
    /// case is under 50%, every other connected device (and its case), then back to the first.
    /// Decided 3 s in, when the read made on opening has arrived.
    private func startCaseTurn() {
        stopRingTurn()
        model.ringName = nil
        model.showingCase = false
        var steps: [(name: String, onCase: Bool)]? = nil
        var next = 0
        startRingTimer(every: 3, repeats: true) { [weak self] _ in
            guard let self, self.model.expanded else { self?.stopRingTurn(); return }
            if steps == nil {
                guard let first = self.model.devices.first else { self.stopRingTurn(); return }
                let all = self.model.devices
                var s: [(name: String, onCase: Bool)] = first.caseLevel != nil ? [(first.name, true)] : []
                if all.contains(where: { $0.percent < 50 || ($0.caseLevel ?? 100) < 50 }) {
                    for d in all.dropFirst() {
                        s.append((d.name, false))
                        if d.caseLevel != nil { s.append((d.name, true)) }
                    }
                }
                guard !s.isEmpty else { self.stopRingTurn(); return }
                s.append((first.name, false))
                steps = s
            }
            guard let steps, next < steps.count else { self.stopRingTurn(); return }
            let step = steps[next]
            let last = next == steps.count - 1
            next += 1
            if last { self.stopRingTurn() }
            // A device gone since (turned off): skip it, the ring stays where it is.
            guard last || self.model.devices.contains(where: { $0.name == step.name }) else { return }
            self.model.ringName = last ? nil : step.name
            self.model.showingCase = step.onCase
        }
    }
    private func dockedAirPods(_ parts: [String: [String: (percent: Int, inCase: Bool)]] = airPodParts()) -> [String] {
        parts.flatMap { name, parts in parts.map { "\(name) \($0.key) \($0.value.inCase)" } }.sorted()
    }
    private var fakeDevicesUntil = Date.distantPast    // ./test.sh devices:… holds off the real ones for 30 s
    private func refreshDevices(force: Bool = false) {
        guard Date() > fakeDevicesUntil, model.showDevices else { return }
        let uptime = ProcessInfo.processInfo.systemUptime
        guard force || uptime - devicesReadAt > 5 else { return }   // opened again just now: keep it
        devicesReadAt = uptime
        devicesRead += 1
        let read = devicesRead
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let _u = Usage.begin("showDevices"); defer { Usage.end(_u) }
            let d = connectedDeviceBatteries()
            DispatchQueue.main.async {
                // Several reads can overlap (opening, an output change, an AirPod moving): an older one
                // that finishes last mustn't put back what a newer one already replaced.
                guard let self, read > self.devicesShown else { return }
                self.devicesShown = read
                if self.model.devices != d { self.model.devices = d }
            }
        }
    }

    private func expand() {
        leftSince = nil          // a stale "pointer left at…" from the last open would close it at once
        lastDocked = dockedAirPods()                     // opening reads the ring anyway
        refreshDevices()
        // The ring: the AirPods for 3 s, their case for 3 s, then the AirPods again (once per opening).
        if !model.expanded {
            // The case went on its charger in the last minute while the island was closed: start on it.
            if Date().timeIntervalSince(casePluggedAt) < 60, model.devices.first?.caseLevel != nil {
                casePluggedAt = .distantPast                     // only the first opening after plugging in
                showCaseFor3s()
            }
            else { startCaseTurn() }
        }
        model.lifted = false
        model.notice = nil
        model.expanded = true
        refreshMusic()
    }

    // MARK: Clipboard history

    /// Called twice a second: picks up anything newly copied (a cheap counter check otherwise).
    private func checkClipboard() {
        let _u = Usage.begin("clipboard"); defer { Usage.end(_u) }
        guard var item = clipWatcher.poll() else { return }
        if let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier,
           Self.passwordApps.contains(where: { id.hasPrefix($0) }) {
            clipWatcher.forgetCurrent()          // copied in a password app: never kept, never shown
            return
        }
        if let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier != Bundle.main.bundleIdentifier {
            item.source = app.localizedName
            // From the real bundle (a shortcut like /Applications/Safari.app would add an arrow badge).
            item.sourceIcon = app.bundleURL.map { appIcon(atPath: $0.path) } ?? app.icon
            item.sourcePath = app.bundleURL?.path
        }
        addCopied(item)
    }

    /// A copy from your iPhone/iPad (Universal Clipboard), with an iPhone badge.
    private func addRemoteCopy(_ copy: ClipItem) {
        var item = copy
        item.source = "iPhone"
        item.sourceIcon = ClipSense.iPhoneBadge
        addCopied(item)
    }

    /// Remembers a new copy: colour swatch, cleaned link, short life for codes/cards/IBANs, then the list and "Copied".
    private func addCopied(_ copy: ClipItem) {
        var item = copy
        var title = "Copied"
        if item.kind == .text {
            item.color = ClipSense.color(item.text)
            if let (_, mask) = ClipSense.secret(item.text) {
                item.mask = mask                                              // cards/IBANs shown hidden
                item.expires = Date().addingTimeInterval(Self.secretLifetime) // gone within a minute
            }
        }
        if item.kind == .link, allows("clipCleanLinks"), let clean = ClipSense.cleanLink(item.text) {   // Settings: Clean links
            item.text = clean
            item.rtf = nil                                  // its formatted copy still has the trackers
            clipWatcher.replaceText(clean, for: item)       // ⌘V pastes the clean link too
            title = "Clean Link"            // fits the wing ("Link Cleaned" didn't)
        }
        func same(_ a: ClipItem) -> Bool {
            guard a.kind == item.kind else { return false }
            return item.kind == .image ? a.data == item.data : a.text == item.text
        }
        // Copying a pinned item again leaves it where it's pinned; otherwise the same thing copied
        // again moves to the top instead of showing twice.
        if let pinned = model.clips.first(where: { $0.pinned && same($0) }) {
            clipWatcher.markCurrent(pinned)
        } else {
            var list = model.clips.filter { $0.pinned || !same($0) }
            list.insert(item, at: model.clips.filter(\.pinned).count)
            model.clips = model.arrange(list)
        }
        // Brief "Copied" in the wings, with what was copied (secret copies never get here).
        // Never over an alert (Paused with its undo, Resume, Low Battery…) or a full-screen video.
        if !model.expanded, !model.videoFullScreen, model.liveNotice == nil || model.liveNotice?.opensClipboard == true {
            show(Notice(symbol: "doc.on.clipboard", tint: islandWhite, title: title, subtitle: "",
                        trailing: Self.copiedPreview(item), trailingTint: .gray,
                        // a colour shows its swatch; anything else the icon of the app it came from
                        trailingIcon: item.color.map(ClipSense.swatch) ?? item.sourceIcon, opensClipboard: true), for: 2)
        }
    }

    static let shotLifetime: TimeInterval = 290     // checked every 10 s: always gone within 5 minutes
    static let secretLifetime: TimeInterval = 55    // codes, cards, IBANs: gone within about a minute
    static let shotLimit = 4

    /// A screenshot saved as a file joins the clipboard list and goes on the clipboard (the file
    /// stays where macOS saved it). Click pastes the picture; ↗ shows the file in Finder.
    /// The picture as PNG (from JPEG, HEIC, TIFF…).
    static func png(_ raw: Data) -> Data? {
        guard let src = CGImageSourceCreateWithData(raw as CFData, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let out = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, img, nil)
        return CGImageDestinationFinalize(dst) ? out as Data : nil
    }

    private func addScreenshot(_ url: URL) {
        guard allows("clipScreenshots") else { return }          // Settings: Screenshots off: left where macOS saved them
        guard let raw = try? Data(contentsOf: url), raw.count <= 25_000_000 else { return }
        // Apps paste PNG most reliably; JPEG/HEIC screenshots are turned into PNG.
        var data = raw
        if url.pathExtension.lowercased() != "png" {
            guard let png = Self.png(raw) else { return }
            data = png
        }
        guard let thumb = ClipboardWatcher.thumbnail(data) else { return }
        var item = ClipItem(kind: .image, text: "", image: thumb, data: data, dataType: .png, date: Date())
        item.file = url
        item.expires = Date().addingTimeInterval(Self.shotLifetime)   // clicking it doesn't extend this
        item.source = "Screenshot"
        item.sourcePath = "/System/Applications/Utilities/Screenshot.app"
        item.sourceIcon = appIcon(atPath: item.sourcePath!)
        // With several screens, ⇧⌘3 saves one picture per screen ("… .png", "… (2).png"): each row
        // says which screen, and the Mac's own screen's picture is the one on top and on the clipboard.
        let shot = Self.shotScreen(data)
        item.shotScreen = shot?.name
        let base = Self.shotBaseName(url)
        let macSibling = model.clips.firstIndex { $0.file.map(Self.shotBaseName) == base && $0.shotScreen == "Mac" }
        let behindMac = shot != nil && shot?.name != "Mac" && macSibling != nil
        let pinned = model.clips.filter(\.pinned).count
        var list = model.clips
        list.insert(item, at: behindMac ? max(pinned, macSibling! + 1) : pinned)
        // At most 4 screenshots: the oldest unpinned ones go (the list is newest first).
        var extra = list.filter { $0.file != nil }.count - Self.shotLimit
        for old in list.reversed() where extra > 0 && old.file != nil && !old.pinned {
            clipWatcher.clearIfCurrent(old)
            list.removeAll { $0.id == old.id }
            extra -= 1
        }
        model.clips = model.arrange(list)
        if behindMac { return }        // the Mac screen's picture from the same moment stays on the clipboard
        // On the clipboard too, so ⌘V pastes it straight away. When its 5 minutes are up it leaves
        // the clipboard as well (if nothing else was copied since).
        clipWatcher.write(item)
        if !model.expanded, !model.videoFullScreen, model.liveNotice == nil || model.liveNotice?.opensClipboard == true {
            show(Notice(symbol: "doc.on.clipboard", tint: islandWhite, title: "Copied", subtitle: "",
                        trailing: "Screenshot", trailingTint: .gray,
                        trailingIcon: item.sourceIcon, opensClipboard: true), for: 2)
        }
    }

    /// Which screen a whole-screen screenshot shows (its pixel size is that screen's), named for the
    /// row: "Mac" for the built-in screen, "iPad" for Sidecar, else the display's name. Nil with one
    /// screen, or for a picture of part of the screen.
    static func shotScreen(_ data: Data) -> (name: String, screen: NSScreen)? {
        guard NSScreen.screens.count > 1, let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        for s in NSScreen.screens {
            let px = s.convertRectToBacking(s.frame).size
            guard Int(px.width.rounded()) == w, Int(px.height.rounded()) == h else { continue }
            let id = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
            if CGDisplayIsBuiltin(id) != 0 { return ("Mac", s) }
            if s.localizedName.localizedCaseInsensitiveContains("Sidecar") { return ("iPad", s) }
            return (s.localizedName, s)
        }
        return nil
    }

    /// "Screenshot … at 19.35.51 (2).png" → "Screenshot … at 19.35.51": the pictures of one ⇧⌘3.
    static func shotBaseName(_ url: URL) -> String {
        let name = url.deletingPathExtension().lastPathComponent
        guard let r = name.range(of: #" \(\d+\)$"#, options: .regularExpression) else { return name }
        return String(name[..<r.lowerBound])
    }

    /// Copies made while one of these is in front are never kept, even if the app doesn't mark them secret.
    static let passwordApps = ["com.apple.Passwords", "com.apple.keychainaccess", "com.1password", "com.agilebits",
                               "com.bitwarden", "com.lastpass", "com.dashlane", "in.sinew.Enpass", "com.keepassium",
                               "org.keepassxc", "com.nordpass", "com.proton.pass", "me.proton.pass"]

    /// A link's site as it fits the wing: search.brave.com → brave.com, news.bbc.co.uk → bbc.co.uk,
    /// and when even that's too long, without the ending (stackoverflow.com → stackoverflow).
    static func siteName(_ host: String) -> String {
        var labels = host.lowercased().split(separator: ".").map(String.init)
        if labels.count >= 2, labels.allSatisfy({ $0.allSatisfy(\.isNumber) }) { return host }   // an IP address
        // country endings with a second part (co.uk, com.au, co.in…) keep three parts
        let keep = labels.count >= 3 && labels.last!.count == 2
            && ["co", "com", "org", "net", "ac", "gov", "edu", "ne", "or"].contains(labels[labels.count - 2]) ? 3 : 2
        if labels.count > keep { labels = Array(labels.suffix(keep)) }
        let full = labels.joined(separator: ".")
        return fitsWing(full) ? full : labels[0]
    }

    /// Whether a clipboard preview fits beside the icon in the island's right wing.
    static func fitsWing(_ text: String) -> Bool {
        (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: wingPreviewSize)]).width <= 68
    }

    /// A few words for the right wing: the text's start, a link's site, a file's name, or "Image".
    static func copiedPreview(_ c: ClipItem) -> String {
        switch c.kind {
        case .image: return "Image"
        case .link: return URL(string: c.text.trimmingCharacters(in: .whitespacesAndNewlines))?.host().map(siteName) ?? "Link"
        case .files:
            let paths = c.text.split(separator: "\n")
            let first = URL(fileURLWithPath: String(paths.first ?? "")).lastPathComponent
            return paths.count > 1 ? "\(paths.count) files" : first
        case .text:
            if let mask = c.mask { return "•••• " + mask.suffix(4) }    // card / IBAN: just the last 4 (fits the wing)
            let words = c.text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            return words.count > 60 ? String(words.prefix(60)) : words     // the wing cuts it with "…"
        }
    }

    /// Opens the island straight on the clipboard list (clicking a "Copied" notice, or ⌥V).
    private func openClipboard() {
        let alert = model.liveNotice.flatMap { $0.opensClipboard ? nil : $0 }   // a real alert stays, as a row
        expand()
        if let alert { model.notice = alert }
        model.now = Date()
        model.showingClipboard = true
    }

    private var hotKey: EventHotKeyRef?
    private var hotKeyStatus: OSStatus = 0

    /// ⌥V anywhere (Carbon hot keys need no permissions). It takes ⌥V from other apps, which
    /// on a US keyboard types "√".
    private func registerClipboardKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, ctx in
            guard let ctx else { return noErr }
            let me = Unmanaged<AppDelegate>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.async { me.toggleClipboardFromKey() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        updateClipboardKey()
    }

    /// Settings: Clipboard → Shortcut (⌥V unless changed; Off: none). Called again when it changes.
    func updateClipboardKey() {
        if let k = hotKey { UnregisterEventHotKey(k); hotKey = nil }
        let mods: Int
        // ⌥⌘V was offered once, but it's Finder's "Move Item Here": it became ⌥⇧V.
        if UserDefaults.standard.string(forKey: "clipShortcut") == "optCmdV" {
            UserDefaults.standard.set("optShiftV", forKey: "clipShortcut")
        }
        switch UserDefaults.standard.string(forKey: "clipShortcut") ?? "optV" {
        case "off": hotKeyStatus = 0; return
        case "ctrlOptV": mods = controlKey | optionKey
        case "optShiftV": mods = optionKey | shiftKey
        case "ctrlCmdV": mods = controlKey | cmdKey
        default: mods = optionKey
        }
        let id = EventHotKeyID(signature: OSType(0x49534C44), id: 2)   // 'ISLD'
        hotKeyStatus = RegisterEventHotKey(UInt32(kVK_ANSI_V), UInt32(mods), id, GetApplicationEventTarget(), 0, &hotKey)
        // macOS refused it (a shortcut the system keeps): said once; 📋 in the island still opens the list.
        if hotKeyStatus != noErr, !toldKeyTaken {
            toldKeyTaken = true
            let name = ["ctrlOptV": "⌃⌥V", "optShiftV": "⌥⇧V", "ctrlCmdV": "⌃⌘V"][UserDefaults.standard.string(forKey: "clipShortcut") ?? ""] ?? "⌥V"
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.hotKeyStatus != noErr else { return }
                self.showWhenFree(Notice(symbol: "keyboard", tint: .orange, title: name, subtitle: "",
                                         trailing: "In Use", trailingTint: .orange), for: 5)
            }
        }
        if hotKeyStatus == noErr { toldKeyTaken = false }
    }
    private var toldKeyTaken = false

    /// ⌥V: opens the list (it stays a few seconds without the pointer on it), or closes it.
    private func toggleClipboardFromKey() {
        // Locked, asleep, screen saver: no list you can't see, and no typing caught for it.
        guard !userAway else { return }
        // Hidden while mirrored: the island shows for the list (on the mirror too), then hides again.
        if awayReasons.contains(3) { mirrorPeek = true; updateMirrorHide() }
        if model.state == .clipboard { stopClipKeys(); model.expanded = false; leftSince = nil; return }
        openClipboard()
        keyOpenUntil = Date().addingTimeInterval(6)
        startClipKeys()
    }

    // MARK: Typing in ⌥V's list

    private var clipKeyTap: CFMachPort?
    private var clipKeysOn = false

    /// While the list ⌥V opened is showing, typing filters it: ↑↓ pick a row, Return pastes it,
    /// Delete removes a letter, Esc clears what's typed (a second Esc closes the list). Keys with
    /// ⌘, ⌃ or ⌥ and keys the list doesn't use go on to the app in front as usual. The tap is off
    /// whenever that list isn't showing, so no other typing is ever seen; nothing is kept or logged.
    /// Password fields hide their keys from everyone. Uses the Accessibility permission (without it
    /// the list just shows, as before).
    private func startClipKeys() {
        guard AXIsProcessTrusted(), allows("clipTypeToFilter") else { return }   // Settings: Type to filter off: the list just shows
        if clipKeyTap == nil {
            let me = Unmanaged.passUnretained(self).toOpaque()
            guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                              eventsOfInterest: CGEventMask(1) << CGEventType.keyDown.rawValue,
                                              callback: { _, type, event, info in
                guard let info else { return Unmanaged.passUnretained(event) }
                let me = Unmanaged<AppDelegate>.fromOpaque(info).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if me.clipKeysOn, let t = me.clipKeyTap { CGEvent.tapEnable(tap: t, enable: true) }
                    return Unmanaged.passUnretained(event)
                }
                return type == .keyDown && me.clipKey(event) ? nil : Unmanaged.passUnretained(event)
            }, userInfo: me) else { return }
            clipKeyTap = tap
            CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        }
        model.clipFilter = ""
        clipKeysOn = true
        if let t = clipKeyTap { CGEvent.tapEnable(tap: t, enable: true) }
    }

    private func stopClipKeys() {
        guard clipKeysOn else { return }
        clipKeysOn = false
        if let t = clipKeyTap { CGEvent.tapEnable(tap: t, enable: false) }
        model.clipFilter = nil
    }

    /// True when the key was for the list (the app in front never gets it).
    private func clipKey(_ event: CGEvent) -> Bool {
        let _u = Usage.begin("clipTypeToFilter"); defer { Usage.end(_u) }
        // clipFilter is nil once the list closes: a list reopened by a click before the tap is switched off takes no keys.
        guard clipKeysOn, model.state == .clipboard, model.clipFilter != nil else { return false }
        let flags = event.flags
        if flags.contains(.maskCommand) || flags.contains(.maskControl) || flags.contains(.maskAlternate) { return false }
        let code = Int(event.getIntegerValueField(.keyboardEventKeycode))
        return typeInClipList(code: code, text: NSEvent(cgEvent: event)?.characters)
    }

    /// One key in ⌥V's list (also the test hooks' way in). False: not a key the list uses.
    private func typeInClipList(code: Int, text: String?) -> Bool {
        let typed = model.clipFilter ?? ""
        switch code {
        case kVK_Escape:
            if typed.isEmpty { stopClipKeys(); model.expanded = false; leftSince = nil }
            else { model.clipFilter = "" }
        case kVK_Delete:
            if !typed.isEmpty { model.clipFilter = String(typed.dropLast()) }
        case kVK_Return, kVK_ANSI_KeypadEnter:
            // The row that's lit: the one under the pointer, else the picked one.
            let shown = model.shownClips
            if let c = shown.first(where: { $0.id == (model.hoverClip ?? model.pickedClip) }) { copyClip(c) }
            else { NSSound.beep() }
            return true
        case kVK_DownArrow:
            if model.clipPick < model.shownClips.count - 1 { model.clipPick += 1 }
        case kVK_UpArrow:
            if model.clipPick > 0 { model.clipPick -= 1 }
        default:
            // An accent key on its own (a dead key: ´ ^ ¨ on many layouts) gives no letter yet. Kept from the app,
            // or the app would put that accent on whatever you type after the list closes.
            if text == "" { return true }
            // Letters, digits, symbols, space; not Tab, ←→, F-keys and the like (those go on to the app).
            guard let t = text, !t.isEmpty,
                  t.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 && !(0xF700...0xF8FF).contains($0.value) })
            else { return false }
            if typed.isEmpty, t == " " { return true }          // a leading space finds nothing new
            if typed.count < 40 { model.clipFilter = typed + t }
        }
        keyOpenUntil = max(keyOpenUntil, Date().addingTimeInterval(6))   // typing keeps the list open
        return true
    }

    private func togglePin(_ c: ClipItem) {
        var list = model.clips
        guard let i = list.firstIndex(where: { $0.id == c.id }) else { return }
        var item = list.remove(at: i)
        item.pinned.toggle()
        if item.pinned {
            guard list.filter(\.pinned).count < model.pinLimit else { NSSound.beep(); return }   // full: stays unpinned
            list.insert(item, at: list.filter(\.pinned).count)                    // last of the pinned
        } else {
            item.date = Date()      // its Forget After time starts now (an old pin would vanish at once)
            if item.expires != nil {      // screenshots get their 5 minutes again, secrets their minute
                item.expires = Date().addingTimeInterval(item.file != nil ? Self.shotLifetime : Self.secretLifetime)
            }
            let firstLoose = list.firstIndex { !$0.pinned && $0.date < item.date } ?? list.count
            list.insert(item, at: firstLoose)                                       // back by its date
        }
        model.clips = model.arrange(list)
        holdOpenUntil = max(holdOpenUntil, Date().addingTimeInterval(0.3))
    }

    /// A link opens in the browser; files are shown selected in Finder.
    private func openClip(_ c: ClipItem) {
        switch c.kind {
        case .link:
            if let url = URL(string: c.text.trimmingCharacters(in: .whitespacesAndNewlines)) { NSWorkspace.shared.open(url) }
        case .files:
            NSWorkspace.shared.activateFileViewerSelecting(c.text.split(separator: "\n").map { URL(fileURLWithPath: String($0)) })
        case .image:
            guard let f = c.file else { return }
            NSWorkspace.shared.activateFileViewerSelecting([f])     // a screenshot: its file in Finder
        default: return
        }
        closeAfterClick()
    }

    /// "Forget copies after" (settings window): 15 min, 1 h or 8 h (default). Pinned items are kept.
    private var clipForget: TimeInterval {
        let v = UserDefaults.standard.double(forKey: "clipForget")
        // Not set, the old "Never" (0) or the old "1 Day": 8 Hours (copies are always forgotten).
        guard v == 0 || v == 86400 else { return v }
        UserDefaults.standard.set(28800.0, forKey: "clipForget")
        return 28800
    }

    private func forgetOldClips() {
        let now = Date(), cutoff = now.addingTimeInterval(-clipForget)
        // Screenshots go after 5 minutes; everything else after the Forget After time. Pins stay.
        let old = model.clips.filter { !$0.pinned && ($0.date < cutoff || ($0.expires.map { $0 < now } ?? false)) }
        guard !old.isEmpty else { return }
        let wasOnClipboard = old.map { clipWatcher.clearIfCurrent($0) }.contains(true)   // a forgotten copy can't be pasted
        model.clips.removeAll { c in old.contains { $0.id == c.id } }
        if wasOnClipboard { putNewestOnClipboard() }
    }

    /// When the item on the clipboard leaves the list (✕, its time is up), the newest one left
    /// goes on the clipboard instead, so ⌘V always pastes the most recent thing in the list.
    private func putNewestOnClipboard() {
        guard let newest = model.clips.first(where: { !$0.pinned }) ?? model.clips.first else { return }
        clipWatcher.write(newest)
    }

    /// Removes one item from the history. If it's still what's on the clipboard (nothing copied
    /// since), ⌘V pastes the newest item left instead (or nothing, if the list is now empty).
    private func deleteClip(_ c: ClipItem) {
        let wasOnClipboard = clipWatcher.clearIfCurrent(c)
        model.clips.removeAll { $0.id == c.id }
        if wasOnClipboard { putNewestOnClipboard() }
        holdOpenUntil = max(holdOpenUntil, Date().addingTimeInterval(0.3))   // the list shrinking mustn't count as the pointer leaving
    }

    /// Clicking a row: puts it on the clipboard, moves it to the top and pastes it into the app
    /// you're typing in. ⌥-click pastes only the plain text (no formatting).
    private func copyClip(_ c: ClipItem, plain: Bool = false) {
        let plain = plain && c.kind != .image     // a picture has no plain-text form
        clipWatcher.write(c, plain: plain)
        if !c.pinned {                        // pinned items keep their place
            var list = model.clips.filter { $0.id != c.id }
            var top = c; top.date = Date()    // same id, so the row doesn't flash as a new one
            list.insert(top, at: list.filter(\.pinned).count)
            model.clips = model.arrange(list)
        }
        closeAfterClick()
        let quiet = model.liveNotice.map { !$0.opensClipboard } ?? false   // an alert is showing: leave it be
        // Island never takes focus, so the app you were typing in is still in front: press ⌘V there.
        // That needs Accessibility permission; without it, it's just copied ("⌘V to Paste").
        if AXIsProcessTrusted() {
            islandPastedAt = Date()        // its ⌘V shouldn't show "Pasted" a second time
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { Self.pressPaste() }
            // The wings say where it went: the app in front (that's the one that gets the ⌘V).
            let target = NSWorkspace.shared.frontmostApplication
            if !quiet { show(Self.moved(plain ? "Plain Text" : "Pasted", c, to: target), for: 1.5) }
        } else {
            if !askedForPaste {      // once per launch: macOS shows its own "allow Accessibility" prompt
                askedForPaste = true
                AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
            }
            if !quiet { show(Notice(symbol: "doc.on.clipboard", tint: islandWhite, title: plain ? "Plain Text" : "Copied",
                        subtitle: "", trailing: "⌘V to paste", trailingTint: .gray, opensClipboard: true), for: 2) }
        }
    }

    private var askedForPaste = false
    private var pasteKeyMonitor: Any?
    private var islandPastedAt = Date.distantPast

    /// ⌘V in any app shows "Pasted · App" too. Uses the Accessibility permission Island already has
    /// for click-to-paste; every key except ⌘V is ignored straight away (nothing is kept or logged).
    /// Password fields hide keys from everyone, so a password paste never shows.
    private func watchPasteKey() {
        guard pasteKeyMonitor == nil else { return }
        pasteKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            let _u = Usage.begin("clipPastedAlert"); defer { Usage.end(_u) }
            guard e.keyCode == UInt16(kVK_ANSI_V), !e.isARepeat else { return }
            let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard mods.contains(.command), !mods.contains(.control) else { return }   // ⌘V, ⇧⌘V, ⌥⇧⌘V
            self?.pastedByKey()
        }
    }

    // MARK: Settings window

    /// What each feature costs on this Mac, for Settings (see Usage).
    let usageMeter = UsageMeter()

    /// Is this feature running right now (so its cost counts towards "what it uses while on")?
    private func featureOn(_ k: String) -> Bool {
        let music = model.showMusic
        switch k {
        case "showMusic": return music
        case "liveBars": return music && liveBars
        case "songRing": return music && model.songRing
        case "findMusicApps": return music && allows("findMusicApps")
        case "clipboard": return true
        case "keyboardLightKeys": return keyboardLightKeys
        default: return allows(k)
        }
    }

    /// The line under a switch in Settings: what it costs now, or what it saves while off. nil: no line.
    private func usageLine(_ k: String) -> String? {
        func pct(_ v: Double) -> String {
            v < 0.01 ? "under 0.01% CPU" : v < 0.1 ? String(format: "%.2f%% CPU", v) : String(format: "%.1f%% CPU", v)
        }
        func mb(_ bytes: Int) -> String { bytes < 1_000_000 ? "under 1 MB" : String(format: "%.0f MB", Double(bytes) / 1e6) }
        guard allows("measureCosts"), usageMeter.running else { return nil }      // not measuring: no lines at all
        if k == "island" {
            guard usageMeter.islandReady else { return "Measuring…" }
            return "\(pct(usageMeter.island).replacingOccurrences(of: " CPU", with: "")) of one core · \(mb(Usage.footprint()))"
        }
        var mem: Int?
        switch k {
        case "findMusicApps": mem = usageMeter.helperMem > 0 ? usageMeter.helperMem : nil
        case "clipboard":
            mem = model.clips.reduce(0) { sum, c in
                let thumb = c.image.map { img -> Int in
                    let r = img.representations.first; return (r?.pixelsWide ?? 0) * (r?.pixelsHigh ?? 0) * 4 } ?? 0
                return sum + (c.data?.count ?? 0) + (c.rtf?.count ?? 0) + c.text.utf8.count + thumb
            }
        default: break
        }
        // Show music off stops the switches under it too, so its saving includes theirs.
        let parts = k == "showMusic" ? ["showMusic", "liveBars", "songRing", "findMusicApps"] : [k]
        guard featureOn(k) else {
            let avgs = parts.compactMap { usageMeter.averages[$0] }
            guard !avgs.isEmpty else { return "Off." }
            let saved = pct(avgs.reduce(0, +))
            // "under 0.01% CPU" already says how much: no "about" before it.
            return "Off · saves \(saved.hasPrefix("under") ? "" : "about ")\(saved) on this Mac (measured while it was on)."
        }
        guard let now = usageMeter.recent[k] ?? (usageMeter.sampled ? 0 : nil) else { return "Measuring on this Mac…" }
        if k == "showMusic" {
            let all = parts.filter(featureOn).compactMap { usageMeter.recent[$0] }.reduce(0, +)
            return "On this Mac: \(pct(now)); \(pct(max(all, now))) with the switches below."
        }
        return "On this Mac: \(pct(now))" + (mem.map { " · \(mb($0)) memory" } ?? "") + "."
    }

    private lazy var settingsWindow = SettingsWindow(
        apply: { [weak self] change in self?.applySetting(change) },
        turnOff: { [weak self] in self?.turnOff() },
        clipCount: { [weak self] in self?.model.clips.count ?? 0 },
        homeScreen: { [weak self] in self?.screen },
        usage: { [weak self] k in self?.usageLine(k) },
        measuring: { [weak self] on in
            guard let self else { return }
            if on && self.allows("measureCosts") { self.usageMeter.start() } else { self.usageMeter.stop() }
        })

    @objc private func openSettings() {
        closeAfterClick()
        settingsWindow.show()
    }

    /// A change from the settings window, as "key=value". Only these keys and values are taken;
    /// anything else is ignored. Saved in Island's defaults and used at once.
    private func applySetting(_ change: String) {
        let parts = change.split(separator: "=", maxSplits: 1).map(String.init)
        guard let key = parts.first else { return }
        let value = parts.count > 1 ? parts[1] : ""
        let d = UserDefaults.standard
        switch (key, value) {
        case ("showMusic", "1"), ("showMusic", "0"):
            d.set(value == "1", forKey: "showMusic")
            model.showMusic = value == "1"
            refreshMusic(); updateAudioTap()
            AutoPlayer.shared.setEnabled(allows("findMusicApps"))   // runs while music shows or a pause feature needs it
        case ("liveBars", "1"), ("liveBars", "0"):
            d.set(value == "1", forKey: "liveBars"); updateAudioTap()
        case ("songRing", "1"), ("songRing", "0"):
            d.set(value == "1", forKey: "songRing"); model.songRing = value == "1"
        case (let k, let v) where ["clipLimit", "clipShortcut", "alertExtra", "lowBatteryLevels", "storageLimit"].contains(k)
                                   && SettingsWindow.choices[k]?.contains(where: { $0.1 == v }) == true:
            if SettingsWindow.numberChoices.contains(k) { d.set(Double(v) ?? 0, forKey: k) } else { d.set(v, forKey: k) }
            switch k {
            case "clipShortcut": updateClipboardKey()
            case "clipLimit":                                                  // fewer: the oldest go now
                let kept = model.arrange(model.clips)
                let gone = model.clips.filter { c in !kept.contains { $0.id == c.id } }
                // One that's gone can't still be pasted with ⌘V: the newest kept one goes on the clipboard.
                let wasOnClipboard = gone.map { clipWatcher.clearIfCurrent($0) }.contains(true)
                model.clips = kept
                if wasOnClipboard { putNewestOnClipboard() }
            default: break
            }
        case ("closeDelay", let v) where Double(v).map { $0 == -1 || SettingsWindow.customRange["closeDelay"]!.contains($0) } == true:
            d.set(Double(v)!, forKey: "closeDelay")
        case ("preview", let k):
            previewAlert(k)
        case ("reset", "1"):
            resetSettings()
        case ("checkUpdate", "1"):
            checkForUpdate(manual: true)
        // (A `where` covers only the pattern just before it: both need one, or every "…=1" stops here.)
        case (let k, "1") where SettingsWindow.flagKeys.contains(k), (let k, "0") where SettingsWindow.flagKeys.contains(k):
            d.set(value == "1", forKey: k)
            updateBackgroundWork()
            if value == "1", k == "selfCheck" { selfCheck(force: true) }
            if value == "1", k == "alertUpdate" || k == "autoUpdate" { UserDefaults.standard.removeObject(forKey: "updateCheckedAt"); checkForUpdate() }
            switch k {
            case "showDevices":
                model.showDevices = value == "1"
                if value == "1" { refreshDevices(force: true) } else { model.devices = [] }
            case "showDownloads": if value == "0" { model.download = nil }    // back with the next change
            case "showCopies": showTasks()
            case "pauseForOtherAudio", "pauseOnDisconnect":
                if k == "pauseForOtherAudio", value == "0" { stopLoudnessProbes() }
                AutoPlayer.shared.setEnabled(allows("findMusicApps")); refreshMusic()   // with Show music off, they read the song alone
            case "findMusicApps": AutoPlayer.shared.setEnabled(value == "1")
            case "measureCosts":
                if value == "1", settingsWindow.isOpen { usageMeter.start() } else if value == "0" { usageMeter.stop() }
            case "clipTypeToFilter": if value == "0" { stopClipKeys() }        // an open ⌥V list stops taking keys
            case "clipPastedAlert":
                if value == "1" { watchPasteKey() }
                else if let m = pasteKeyMonitor { NSEvent.removeMonitor(m); pasteKeyMonitor = nil }
            default: break
            }
        case ("clipForget", "900"), ("clipForget", "3600"), ("clipForget", "28800"):
            d.set(Double(value) ?? 28800, forKey: "clipForget"); forgetOldClips()
        case ("hoverDelay", "0.5"), ("hoverDelay", "1"), ("hoverDelay", "1.5"), ("hoverDelay", "2"):
            d.set(Double(value) ?? 1, forKey: "hoverDelay")
        case ("keyboardLightKeys", "1"), ("keyboardLightKeys", "0"):
            d.set(value == "1", forKey: "keyboardLightKeys")
        case ("hideFromSharing", "1"), ("hideFromSharing", "0"):
            d.set(value == "1", forKey: "hideFromSharing")
            hideWindowsFromCapture()
        case ("alertsOnLockScreen", "1"), ("alertsOnLockScreen", "0"):
            d.set(value == "1", forKey: "alertsOnLockScreen")
        case ("hideWhenMirrored", "1"), ("hideWhenMirrored", "0"):
            d.set(value == "1", forKey: "hideWhenMirrored")
            updateMirrorHide()
        case ("clearClipboard", _):
            clearClips()
        default: return
        }
    }

    /// ⌥ + brightness keys set the keyboard light (Settings can turn that off: the keys then open
    /// Displays settings again, as macOS does).
    private var keyboardLightKeys: Bool { UserDefaults.standard.object(forKey: "keyboardLightKeys") as? Bool ?? true }

    // MARK: Hidden from screen sharing

    /// Settings can turn the hiding off (on by default).
    private var hideFromSharing: Bool { UserDefaults.standard.object(forKey: "hideFromSharing") as? Bool ?? true }
    private var capturable = false      // test hook "capture:on"
    /// Every window Island has (the island, its menus) stays out of screen shares and screenshots.
    /// Only Island's own windows: the notifications come from this app alone, so other apps are
    /// never touched. Cheap when nothing changed (one comparison per window).
    private func hideWindowsFromCapture(_ one: NSWindow? = nil) {
        let want: NSWindow.SharingType = capturable || !hideFromSharing ? .readOnly : .none
        if let w = one { if w.sharingType != want { w.sharingType = want }; return }
        for w in NSApp.windows where w.sharingType != want { w.sharingType = want }
    }

    // MARK: Keyboard backlight

    private let backlight = KeyboardBacklight()
    private var backlightReady = false     // no keyboard light (or not reachable): ⌥ + ☀ stays macOS's
    private var backlightTap: CFMachPort?

    /// ⌥ + the ☀ brightness keys (F1/F2) set the keyboard backlight in 1/32 steps (⌥⇧ is left to macOS: fine screen brightness). This Mac has
    /// no backlight keys of its own. Only those two keys with ⌥ are taken (they'd open Displays
    /// settings otherwise); every other key passes straight through, nothing is kept or logged.
    /// Uses the Accessibility permission Island already has; tries again until it's given.
    private func watchBacklightKeys() {
        guard backlightTap == nil else { return }
        let me = Unmanaged.passUnretained(self).toOpaque()
        let mask = CGEventMask(1) << 14          // NX_SYSDEFINED: media and brightness keys
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<AppDelegate>.fromOpaque(info).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = me.backlightTap { CGEvent.tapEnable(tap: t, enable: true) }
                return Unmanaged.passUnretained(event)
            }
            return me.backlightKey(event) ? nil : Unmanaged.passUnretained(event)
        }, userInfo: me) else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.watchBacklightKeys() }
            return
        }
        backlightTap = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    /// True when the key was ⌥ + a brightness key (Island handles it and macOS never sees it).
    private func backlightKey(_ event: CGEvent) -> Bool {
        let _u = Usage.begin("keyboardLightKeys"); defer { Usage.end(_u) }
        guard let e = NSEvent(cgEvent: event), e.subtype.rawValue == 8 else { return false }
        let code = (e.data1 & 0xFFFF0000) >> 16
        guard code == 2 || code == 3 else { return false }          // NX_KEYTYPE_BRIGHTNESS_UP / _DOWN
        let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // ⌥⇧ + ☀ is macOS's own fine screen-brightness step: left alone.
        guard mods.contains(.option), !mods.contains(.command), !mods.contains(.control), !mods.contains(.shift),
              keyboardLightKeys, backlightReady else { return false }
        if (e.data1 & 0xFF00) >> 8 == 0xA {                          // key down (and its repeats)
            let step = 1.0 / 32
            changeBacklight(by: code == 2 ? step : -step)
        }
        return true                                                  // its key up too
    }

    private func changeBacklight(by step: Double) {
        backlight.change(by: step) { [weak self] level in
            self?.showLevel(Notice(symbol: level > 0 ? "light.max" : "light.min", tint: islandWhite, title: "Keyboard",
                                   subtitle: "", trailing: "\(Int((level * 100).rounded()))%", level: level))
        }
    }

    /// A level notice: the first press slides it in; more presses change the bar in place and keep it
    /// up 1.5 s after the last one. It never covers a warning.
    private func showLevel(_ n: Notice) {
        if model.liveNotice?.urgent == true { return }
        if var cur = model.notice, cur.level != nil, cur.title == n.title {
            cur.level = n.level; cur.trailing = n.trailing; cur.symbol = n.symbol
            model.noticeClosing = false            // pressed again while it was closing: open again
            model.notice = cur
            noticeUntil = Date().addingTimeInterval(1.5)
        } else {
            show(n, for: 1.5)
        }
    }

    private func pastedByKey() {
        guard Date().timeIntervalSince(islandPastedAt) > 0.6 else { return }   // Island's own click-paste: already shown
        guard !(NSPasteboard.general.types ?? []).isEmpty else { return }       // nothing to paste
        guard !model.expanded, !model.videoFullScreen,
              model.liveNotice == nil || model.liveNotice?.opensClipboard == true else { return }   // never over an alert
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
        let item = clipWatcher.current.flatMap { id in model.clips.first { $0.id == id } }
        show(Self.moved("Pasted", item, to: app), for: 1.5)
    }

    /// "Pasted" / "Dropped": the app it came from (its icon, left) → the app it went to (right), the
    /// name white and the size of the title.
    static func moved(_ verb: String, _ c: ClipItem?, to app: NSRunningApplication?) -> Notice {
        let name = app?.localizedName.map(shortAppName)
        // The arrow only when it fits beside the icon (PowerPoint wouldn't): the name matters more.
        let to = name.map { n in ("→ " + n as NSString).size(withAttributes: [.font: wingNSFont]).width <= 86 ? "→ " + n : n }
        return Notice(symbol: "doc.on.clipboard", tint: islandWhite, title: verb, subtitle: "",
                      trailing: to ?? c.map(copiedPreview) ?? "", trailingTint: .gray,
                      trailingIcon: app.flatMap(icon(of:)), leadingIcon: c?.sourceIcon,
                      trailingIsApp: name != nil, opensClipboard: true)
    }

    /// ⌘V to the front app. Its own event source, so a still-held ⌥ (from ⌥-click) isn't added
    /// to it — ⌘⌥V in Finder would move files instead of copying them.
    static func pressPaste() {
        let src = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: down)
            e?.flags = .maskCommand
            e?.post(tap: .cghidEventTap)
        }
    }

    // MARK: Siri

    private func openSiri() {
        closeAfterClick()
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Siri.app"),
                                           configuration: .init())
    }

    // MARK: Every second

    private var ticks = 0

    @objc private func everySecond() {
        ticks += 1
        recheckAway()
        updateFrontFullScreen()
        if ticks % 10 == 0 { forgetOldClips(); if allows("clipScreenshots") { shotWatcher.refresh() } }   // follows a changed screenshot folder
        if ticks % 10 == 5 { checkAccessibility() }                   // Settings: Accessibility off
        if ticks % 600 == 60 { selfCheck(); checkForUpdate() }        // each only as often as it says

        let now = Date()
        // The elapsed time and progress bar tick by themselves (Core Animation), so the island is
        // not redrawn every second; `now` only refreshes occasionally for anything else that reads it.
        if ticks % 30 == 0 { model.now = now }
        // Music normally updates from Spotify/Music's own announcements; poll only as a backup,
        // or every 4 s while the island is open so the progress bar stays exact.
        if (model.expanded && ticks % 4 == 0) || ticks % 30 == 0 { refreshMusic() }
        // The device ring in the open island: read again every 15 s while it stays open, so a mouse or
        // keyboard turned on meanwhile shows up (headphones are caught at once, by the output change).
        if model.expanded, ProcessInfo.processInfo.systemUptime - devicesReadAt >= 15 { refreshDevices() }
        // AirPods and their case, once a second: the case going on or off its charger, and (island open)
        // an AirPod going into its case or out. macOS sends no signal for these, so only looking catches
        // them (under 1 ms a look; the full read runs only when something changed). Four times a second
        // was tried: no quicker to see, since macOS itself is late to know.
        // Only while they can matter: Bluetooth headphones are the sound output, a case was seen at the
        // last look, or the island is open. Otherwise a look every 10 s (a case lid opened nearby).
        if lastOutputBluetooth || !caseWasCharging.isEmpty || model.expanded || ticks % 10 == 0 { checkAirPodParts() }
        // Listener couldn't start (player not making sound yet): retry every 3 s while music plays.
        // AirPods in call mode (an app using their microphone): same output, different delay. macOS
        // signals a change of the output's delay or format (OutputSilence.onFormat); this look every
        // 5 s is the safety net if it doesn't.
        if audioTap.isRunning, ticks % 5 == 0 { audioTap.updateDelay() }
        audioTap.checkSource()                   // YouTube Music in Brave: the tab's readings, or all of Brave
        // Mute/volume: macOS signals every change; a look every 5 s while the bars listen is only a
        // safety net for a device that doesn't (~1.7 ms on AirPods, vs ~4 looks a second before).
        if audioTap.isRunning, ticks % 5 == 0 { OutputSilence.shared.recheck() }
        if !audioTap.isRunning, ticks % 3 == 0, liveBars, model.nowPlaying?.isPlaying == true { updateAudioTap() }

        // A tap that gets no audio at all never calls levelsArrived; watch for that here.
        if audioTap.isRunning, Date().timeIntervalSince(lastLevelsAt) > 6 {
            if silentSince == nil { silentSince = lastLevelsAt }
            if heardMusic { WaveformDriver.shared.setLive(true); WaveformDriver.shared.show([0, 0, 0, 0, 0]) }   // rest
            else { WaveformDriver.shared.setLive(false) }
            restartTapIfStuck(quietFor: Date().timeIntervalSince(silentSince!))
        }
    }

    /// Spotify and Apple Music announce play/pause/track changes; refresh only then.
    private func startMusicWatch() {
        let dnc = DistributedNotificationCenter.default()
        BraveLink.shared.onChange = { [weak self] in self?.refreshMusic() }
        AutoPlayer.shared.onChange = { [weak self] in self?.refreshMusic() }
        AutoPlayer.shared.start()
        for name in ["com.spotify.client.PlaybackStateChanged", "com.apple.Music.playerInfo",
                     "local.tunes.PlaybackStateChanged"] {
            dnc.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                self?.refreshMusic()
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let id = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            if let id, MusicPlayers.bundles.contains(id) { self?.refreshMusic() }
        }
        refreshMusic()
    }

    private var musicRefreshes = 0
    private var fakeMusicUntil = Date.distantPast     // ./test.sh samplemusic holds off the real player for 30 s
    private func refreshMusic() {
        let _u = Usage.begin("showMusic"); defer { Usage.end(_u) }
        musicRefreshes += 1
        // Show music off: the song is still read (no artwork) while a pause feature needs to know it.
        guard model.showMusic || pauseOnDisconnect || pauseForOtherAudio else { model.nowPlaying = nil; return }
        media.wantsArtwork = model.showMusic
        guard Date() > fakeMusicUntil else { return }     // ./test.sh samplemusic is showing
        if media.onSwitched == nil {
            media.onSwitched = { [weak self] started, others in
                guard let self, self.pauseForOtherAudio else { return }
                for app in others { self.media.command("pause", app: app) }
                // Names the player that was paused (the one you started is the one you hear now).
                self.show(self.pausedNotice(others[0]), for: 3)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.refreshMusic() }
            }
        }
        if media.onArtwork == nil {
            media.onArtwork = { [weak self] art in
                guard let self else { return }
                self.model.artwork = art
                self.model.artColor = waveformColor(for: art)
                self.model.barColors = barsColors(for: art)
            }
        }
        media.poll { [weak self] np, art in
            guard let self else { return }
            // Switched off while this was being asked: the answer is dropped, not shown or kept.
            guard self.model.showMusic || self.pauseOnDisconnect || self.pauseForOtherAudio else { self.model.nowPlaying = nil; return }
            if self.model.nowPlaying != np, !Self.sameShown(self.model.nowPlaying, np) { self.model.nowPlaying = np }
            self.updateAudioTap()
            if let art {
                self.model.artwork = art
                self.model.artColor = waveformColor(for: art)
                self.model.barColors = barsColors(for: art)
            }
        }
    }

    /// Same song, same state, and the position is where the running clock already says it is
    /// (within ¾ s): nothing on screen would change, so don't make SwiftUI redraw the island.
    static func sameShown(_ a: NowPlaying?, _ b: NowPlaying?) -> Bool {
        guard let a, let b else { return false }
        var a2 = a; a2.position = b.position; a2.fetchedAt = b.fetchedAt
        return a2 == b && abs(a.livePosition(at: b.fetchedAt) - b.position) < 0.75
    }

    /// Run the level meter only while music is playing in the island.
    private func updateAudioTap() {
        guard model.showMusic, liveBars, !screenAway, let np = model.nowPlaying, np.isPlaying else {
            if audioTap.isRunning { audioTap.stop() }
            WaveformDriver.shared.setLive(false)
            return
        }
        let bundle = MusicPlayers.bundle(np.app)
        if !audioTap.isRunning {                     // fresh start: give it time
            lastLevelsAt = Date(); silentSince = nil; heardMusic = false
            levelCount = 0; macSilent = OutputSilence.shared.isSilent   // first readings already know the Mac is at 0
        }
        WaveformDriver.shared.setSilent(OutputSilence.shared.isSilent)
        if !audioTap.start(bundleID: bundle) { WaveformDriver.shared.setLive(false) }
    }

    /// Live bars once real sound arrives; back to the idle loop if the tap hears only silence
    /// (e.g. audio permission declined).
    /// Test hook "recordlevels": keeps 12 s of real bar levels to build the idle animation from.
    private var recording: [[Float]]?
    /// The listener has heard real sound since it started (so later silence is real silence).
    private var heardMusic = false
    private var levelCount = 0
    private var macSilent = false

    private func levelsArrived(_ levels: [Float]) {
        let _u = Usage.begin("liveBars"); defer { Usage.end(_u) }
        if recording != nil {
            recording!.append(levels)
            if recording!.count >= 360 {                     // 12 s at 30 readings/s
                let text = recording!.map { $0.map { String(format: "%.3f", $0) }.joined(separator: ",") }.joined(separator: "\n")
                try? text.write(to: URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Island.noindex/levels.txt"),
                                atomically: true, encoding: .utf8)
                recording = nil
            }
        }
        // A reading still on its way when the listener was switched off: ignore it, or the bars
        // would flip back to "live" with nothing following and freeze.
        guard liveBars, audioTap.isRunning else { WaveformDriver.shared.setLive(false); return }
        lastLevels = levels
        lastLevelsAt = Date()
        // The listener hears Spotify before the Mac's volume is applied: if the Mac is muted or at
        // 0 you hear nothing, so the bars rest too (OutputSilence follows mute and volume as they change).
        levelCount += 1
        macSilent = OutputSilence.shared.isSilent
        if macSilent { WaveformDriver.shared.setLive(true); WaveformDriver.shared.show([0, 0, 0, 0, 0]); return }
        if levels.contains(where: { $0 > 0.02 }) {
            silentSince = nil
            heardMusic = true
            if !AudioLevelTap.heardSound { UserDefaults.standard.set(true, forKey: "audioHeard") }   // Permissions: remembered across restarts
            AudioLevelTap.heardSound = true
            WaveformDriver.shared.setLive(true)
            // Settings: Lighter bars on battery: every other reading, each glide twice as long.
            let light = lightBars
            WaveformDriver.shared.light = light
            if light { lightSkip.toggle(); if lightSkip { return } }
            WaveformDriver.shared.show(levels)
        } else {
            if silentSince == nil { silentSince = Date() }
            let quietFor = Date().timeIntervalSince(silentSince!)
            // Heard music before: this is real silence (song ended, gap between songs, a quiet
            // part) — the bars settle low and still, like iPhone. Never heard anything (e.g. no
            // permission to listen): after 2 s fall back to the idle animation.
            if heardMusic || quietFor <= 2 { WaveformDriver.shared.setLive(true); WaveformDriver.shared.show(levels) }
            else { WaveformDriver.shared.setLive(false) }
            // Nothing at all since Island started, 15 s into a song playing out loud: the permission may
            // have been taken away, so Permissions stops showing it as On (it's set again at the first sound).
            if !AudioLevelTap.heardSound, quietFor > 15, model.nowPlaying?.isPlaying == true,
               UserDefaults.standard.bool(forKey: "audioHeard") { UserDefaults.standard.removeObject(forKey: "audioHeard") }
            restartTapIfStuck(quietFor: quietFor)
        }
    }

    /// If music is playing but the tap has heard nothing for 6 s (Spotify restarted, Mac woke from
    /// sleep, output changed), reconnect it. At most once every 20 s.
    private func restartTapIfStuck(quietFor: TimeInterval) {
        guard quietFor > 6, Date().timeIntervalSince(lastTapRestart) > 20, liveBars, !screenAway,
              let np = model.nowPlaying, np.isPlaying, model.showMusic else { return }
        lastTapRestart = Date()
        audioTap.stop()
        audioTap.start(bundleID: MusicPlayers.bundle(np.app))
    }

    private var outputMenuOpen = false
    /// Test hook "hold": keep the open island open a few seconds without the pointer on it.
    private var holdOpenUntil = Date.distantPast
    /// ⌥V opened the list: it stays this long without the pointer on it (a click elsewhere still closes it).
    private var keyOpenUntil = Date.distantPast

    /// iPhone-style AirPlay menu: pick where the sound plays.
    private func showOutputMenu() {
        let menu = NSMenu()
        let current = defaultOutputID()
        for dev in outputDevices() {
            let item = NSMenuItem(title: dev.name, action: #selector(pickOutput(_:)), keyEquivalent: "")
            item.target = self
            item.tag = Int(dev.id)
            item.state = dev.id == current ? .on : .off
            item.image = NSImage(systemSymbolName: outputSymbol(name: dev.name, kind: dev.kind),
                                 accessibilityDescription: nil)
            menu.addItem(item)
        }
        outputMenuOpen = true
        outputMenu = menu
        let mouse = host.convert(panel.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        menu.popUp(positioning: nil, at: mouse, in: host)   // returns when the menu closes
        outputMenu = nil
        outputMenuOpen = false
        leftSince = nil
    }
    /// The output menu while it's open (going away closes it, with the island under it).
    private weak var outputMenu: NSMenu?

    @objc private func pickOutput(_ item: NSMenuItem) {
        userPickedOutputAt = Date()          // your own choice: don't auto-pause for it
        setDefaultOutput(AudioObjectID(item.tag))
        updateOutputInfo()
    }

    private func updateOutputInfo() {
        let id = defaultOutputID()
        if let dev = outputDevices().first(where: { $0.id == id }) {
            model.outputName = dev.name
            model.outputKind = dev.kind
        }
    }

    private func mediaCommand(_ verb: String) {
        guard let app = model.nowPlaying?.app else { return }
        media.command(verb, app: app)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.refreshMusic() }
    }

    // MARK: Notices

    /// News nobody is waiting for (a copy or backup done, a drive, the network, a screen, Full In): it never
    /// cuts a warning short. While one shows, the latest such news waits and shows once the warning is gone.
    private var waiting: (notice: Notice, seconds: Double)?
    /// One alert waits its turn. A warning waiting there ("Claude · Waiting", Low Battery) is never
    /// pushed out by plain news that comes after it (a "Done", a copy): that news is dropped instead.
    private func queueBehind(_ n: Notice, for seconds: Double) {
        if waiting?.notice.urgent == true, !n.urgent { return }
        waiting = (n, seconds)
    }

    private func showWhenFree(_ n: Notice, for seconds: Double) {
        if model.liveNotice?.urgent == true { queueBehind(n, for: seconds); return }
        show(n, for: seconds)
    }

    private func show(_ n: Notice, for seconds: Double) {
        var seconds = seconds
        // Settings: Alert time (+2 or +4 s) for alerts, not the quick 1.5 s clipboard notes.
        if seconds >= 3 { seconds += UserDefaults.standard.object(forKey: "alertExtra") as? Double ?? 0 }
        if n.scrollsLong {        // a long name: up until it has scrolled round once, then 1.5 s more
            seconds = max(seconds, ScrollingName.neededTime(n.title, room: model.noticeWing - 9 - 22 - 6, medium: false),
                          ScrollingName.neededTime(n.trailing, room: model.noticeWing - 12, medium: true))
        }
        if !n.urgent, waiting?.notice.id == n.id { waiting = nil }
        // Plain news (Charging, On Battery, Low Power, Connected…) over a warning (Low Battery, Not
        // Ejected, Claude · Waiting…): the warning comes back afterwards for the time it had left,
        // instead of being lost.
        if !n.urgent, let cur = model.liveNotice, cur.urgent, cur.id != n.id {
            let left = noticeUntil.timeIntervalSinceNow
            if left > 0.5 { queueBehind(cur, for: max(left, 2)) }
        }
        // The same alert again while it shows (Charging, then Charging with the watts): its value changes
        // in place and it stays up longer, instead of the island emptying and the alert sliding in again.
        // Only plain news over plain news: a warning (Claude · Waiting) turning into news (Done) still
        // shows as a new alert, for its own time.
        if let cur = model.liveNotice, model.noticeShown, !cur.urgent, !n.urgent, !cur.isAppAlert,
           cur.title == n.title, cur.symbol == n.symbol {
            var same = n; same.id = cur.id
            model.notice = same
            noticeUntil = Date().addingTimeInterval(seconds)
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.hideNotice(cur.id) }
            showOnLockScreen(same, for: seconds)
            return
        }
        // Another alert is showing: the new one fades in over it while the old fades out (swapNotice), in
        // place, instead of the island emptying and the new one sliding in from the edges.
        if let cur = model.liveNotice, model.noticeShown, cur.id != n.id {
            model.noticeShownAt = Date()
            model.noticeOut = cur; model.noticeOutFading = false
            model.notice = n
            DispatchQueue.main.async { [weak self] in
                withAnimation(.easeInOut(duration: 0.22)) { self?.model.noticeOutFading = true }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                if self?.model.noticeOut?.id == cur.id { self?.model.noticeOut = nil }
            }
            noticeUntil = Date().addingTimeInterval(seconds)
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.hideNotice(n.id) }
            showOnLockScreen(n, for: seconds)
            return
        }
        model.noticeShownAt = .distantFuture      // its name rests on its start until it has slid in
        model.noticeShown = false
        model.noticeClosing = false
        model.notice = n
        // Next frame: the label and value slide in from the island's edges and fade in, like iPhone.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            if self?.model.notice?.id == n.id { self?.model.noticeShownAt = Date(); self?.model.noticeShown = true }
        }
        noticeUntil = Date().addingTimeInterval(seconds)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.hideNotice(n.id) }
        showOnLockScreen(n, for: seconds)
    }

    /// Settings: Alerts on the lock screen. While the Mac is locked (and only locked: not the screen
    /// saver, a sleeping display or a mirror), a network or battery alert shows over the lock screen
    /// for its time, then the island hides again. It stays closed and takes no clicks (trackPointer
    /// ignores the pointer while away), so nothing can be played or opened without unlocking.
    private var lockShowUntil = Date.distantPast
    private func showOnLockScreen(_ n: Notice, for seconds: Double) {
        guard screenAway else { return }
        // Anything else that comes next (news that waited behind it, a drive, a copy) is never seen:
        // the island goes at once.
        guard awayReasons == [1], n.forLockScreen, UserDefaults.standard.bool(forKey: "alertsOnLockScreen") else {
            if panel.alphaValue > 0 { lockShowUntil = .distantPast; panel.alphaValue = 0; freezeAnimations(true) }
            return
        }
        lockShowUntil = Date().addingTimeInterval(seconds)
        freezeAnimations(false)
        panel.animator().alphaValue = 1
        // Fades as the alert closes, so the song the island would close to never shows.
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.screenAway, Date() >= self.lockShowUntil else { return }   // unlocked, or a newer alert
            NSAnimationContext.runAnimationGroup({ _ in self.panel.animator().alphaValue = 0 },
                                                 completionHandler: { [weak self] in
                guard let self, self.screenAway, Date() >= self.lockShowUntil else { return }
                self.freezeAnimations(true)
            })
        }
    }

    /// When the showing notice goes. Only the keyboard level pushes it back (each press keeps it 1.5 s more).
    private var noticeUntil = Date.distantPast
    private func hideNotice(_ id: UUID) {
        guard model.notice?.id == id else { return }
        let left = noticeUntil.timeIntervalSinceNow
        if left > 0.02 {
            DispatchQueue.main.asyncAfter(deadline: .now() + left) { [weak self] in self?.hideNotice(id) }
            return
        }
        // News waiting behind it takes its place at once (the island stays open).
        if let w = waiting { waiting = nil; show(w.notice, for: w.seconds); return }
        // The island closes to what comes next and the text fades with it, together; once closed
        // the notice is gone. (Removing the notice at once made the text vanish in one frame.)
        model.noticeClosing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, self.model.notice?.id == id else { return }       // another notice took over
            guard self.model.noticeClosing else { self.hideNotice(id); return } // a key press opened it again
            self.model.notice = nil
            self.model.noticeClosing = false
            if let w = self.waiting { self.waiting = nil; self.show(w.notice, for: w.seconds) }
        }
    }

    // MARK: Battery

    // MARK: Downloads

    private func startDownloadWatch() {
        downloads.onChange = { [weak self] d in
            guard let self else { return }
            let d = self.allows("showDownloads") ? d : nil      // settings: Downloads off
            if self.downloadFinishing { self.pendingDownload = .some(d); return }   // let the ring close first
            if d == nil, let last = self.model.download { self.lastDownload = last; self.lastDownloadGone = Date() }
            if self.model.download != d { self.model.download = d }
        }
        downloads.onFinished = { [weak self] name in
            guard let self, self.allows("showDownloads") else { return }
            // Close the ring: fill it to 100% for a moment, then show "Downloaded ✓".
            // Safari removes its download a moment before the finished file appears: use what was showing.
            let recent = Date().timeIntervalSince(self.lastDownloadGone) < 3 ? self.lastDownload : nil
            if var d = self.model.download ?? recent {
                d.fraction = 1
                if let t = d.total { d.bytes = t }          // show the full size as it closes
                self.finishingCount += 1
                self.downloadFinishing = true
                self.model.download = d
                // A second download finishing meanwhile waits its turn, so each notice gets its 3 s.
                let delay = 0.7 + Double(self.finishingCount - 1) * 3
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    self.finishingCount -= 1
                    if self.finishingCount == 0 {
                        self.downloadFinishing = false
                        if let next = self.pendingDownload { self.model.download = next }
                        self.pendingDownload = nil
                    }
                    self.showWhenFree(Notice(symbol: "checkmark.circle.fill", tint: .green, title: "Saved", subtitle: "",
                                             trailing: name, trailingTint: islandWhite), for: 3)
                }
            } else {
                self.showWhenFree(Notice(symbol: "checkmark.circle.fill", tint: .green, title: "Saved", subtitle: "",
                                 trailing: name, trailingTint: islandWhite), for: 3)
            }
        }
        updateBackgroundWork()      // downloads, copies, backups, screenshots: only the ones switched on
    }

    // MARK: Your own activities (`island` command, Shortcuts)

    private var customExpiry: Timer?
    private var downloadFinishing = false
    private var finishingCount = 0
    private var pendingDownload: DownloadInfo?? = nil
    private var lastDownload: DownloadInfo?
    private var lastDownloadGone = Date.distantPast

    /// Listens for `island show|done|clear …` (see the `island` script in the project).
    /// Shows your own activity, remembers it across a restart, and drops it after 10 minutes
    /// without an update.
    private func setCustom(_ c: CustomActivity) {
        model.custom = c
        UserDefaults.standard.set(["title": c.title, "symbol": c.symbol, "fraction": c.fraction ?? -1,
                                   "detail": c.detail, "updated": c.updated.timeIntervalSince1970],
                                  forKey: "customActivity")
        customExpiry?.invalidate()
        let left = max(1, 600 - Date().timeIntervalSince(c.updated))
        customExpiry = Timer.scheduledTimer(withTimeInterval: left, repeats: false) { [weak self] _ in
            self?.model.custom = nil
            UserDefaults.standard.removeObject(forKey: "customActivity")
        }
    }

    private func startCustomActivities() {
        // Bring back an activity that was showing before a restart.
        if let d = UserDefaults.standard.dictionary(forKey: "customActivity"),
           let title = d["title"] as? String, let symbol = d["symbol"] as? String,
           let updated = d["updated"] as? Double, Date().timeIntervalSince1970 - updated < 600 {
            let f = d["fraction"] as? Double ?? -1
            setCustom(CustomActivity(title: title, symbol: symbol, fraction: f < 0 ? nil : f,
                                     detail: d["detail"] as? String ?? "",
                                     updated: Date(timeIntervalSince1970: updated)))
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("local.island.activity"), object: nil, queue: .main) { [weak self] n in
            guard let self, let json = (n.object as? String)?.data(using: .utf8),
                  let d = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return }
            let action = d["action"] as? String ?? "show"
            let title = (d["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Activity"
            let symbolName = (d["symbol"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "bolt.fill"
            let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) != nil ? symbolName : "bolt.fill"
            switch action {
            case "settings":                                  // island settings (Terminal)
                self.settingsWindow.show()
                return
            case "alert":
                self.appAlert(title: title, detail: d["detail"] as? String ?? "", symbol: symbol,
                              app: (d["app"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                              iconApp: (d["icon"] as? String).flatMap { $0.isEmpty ? nil : $0 })
                return
            case "clear":
                self.customExpiry?.invalidate(); self.customExpiry = nil
                self.model.custom = nil
            case "done":
                self.customExpiry?.invalidate(); self.customExpiry = nil
                self.model.custom = nil
                self.showWhenFree(Notice(symbol: "checkmark.circle.fill", tint: .green, title: "Done", subtitle: "",
                                 trailing: title, trailingTint: islandWhite), for: 3)
            default:
                let pct = (d["progress"] as? NSNumber)?.doubleValue
                self.setCustom(CustomActivity(title: title, symbol: symbol,
                                              fraction: pct.map { min(max($0, 0), 100) / 100 },
                                              detail: d["detail"] as? String ?? "", updated: Date()))
            }
            if action != "show" { UserDefaults.standard.removeObject(forKey: "customActivity") }
        }
    }

    // MARK: Low Power Mode

    private func startLowPowerWatch() {
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil,
                                               queue: .main) { [weak self] _ in self?.lowPowerChanged() }
    }

    private func lowPowerChanged() {
        guard allows("alertPower") else { return }
        let on = ProcessInfo.processInfo.isLowPowerModeEnabled
        show(Notice(symbol: on ? "battery.25percent" : "battery.100percent", tint: on ? .yellow : islandWhite,
                    title: "Low Power", subtitle: "", trailing: on ? "On" : "Off",
                    trailingTint: on ? .yellow : .gray), for: 3)
    }

    // MARK: Mac running hot

    /// macOS slows the Mac down when it gets too hot ("serious"/"critical" thermal state) and says nothing.
    /// Island says so, with the app using the most CPU right then ("Hot · Brave"); click → Activity Monitor.
    /// Once per 10 minutes, unless it gets worse (critical: red, a warning nothing cuts short).
    private var toldHotAt = Date.distantPast
    private var toldHotLevel = ProcessInfo.ThermalState.nominal

    private func startThermalWatch() {
        NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            self?.thermalChanged(ProcessInfo.processInfo.thermalState)
        }
    }

    private func thermalChanged(_ state: ProcessInfo.ThermalState, fakeApp: String? = nil) {
        guard allows("alertHot") else { return }       // off: the busiest app isn't looked for either
        guard state == .serious || state == .critical else { return }
        let worse = state.rawValue > toldHotLevel.rawValue
        guard worse || Date().timeIntervalSince(toldHotAt) > 600 else { return }
        toldHotAt = Date(); toldHotLevel = state
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let top: (String, String?)? = fakeApp == "" ? nil : fakeApp.map { ($0, nil) } ?? Self.busiestApp()
            DispatchQueue.main.async {
                guard let self else { return }
                let critical = state == .critical
                let tint: Color = critical ? .red : .orange
                let icon = top?.1.map { appIcon(atPath: $0) }
                // Orange: "Throttling · Brave" (macOS is slowing the Mac; the app working it hardest).
                // Red: "Hot · Brave". With no app using the CPU the right side says "Overheating".
                // The app's name is in the app's colour, like Paused and Resume.
                guard self.allows("alertHot") else { return }
                self.show(Notice(symbol: "thermometer.high", tint: tint, title: critical ? "Hot" : "Throttling", subtitle: "",
                                 trailing: top.map { shortName($0.0, room: wingValueRoom, medium: true) } ?? "Overheating",
                                 trailingTint: icon.map { Color(nsColor: appColor(for: $0)) } ?? (top == nil ? tint : islandWhite),
                                 trailingIcon: icon,
                                 opensApp: "com.apple.ActivityMonitor", urgent: critical), for: 6)
            }
        }
    }

    /// The app using the most CPU, its helper processes added in (Brave's tabs count as Brave), as its
    /// name and path. macOS's own background processes are left out (cryptic names); only with no app
    /// using any CPU does the right side say "Overheating".
    private static func busiestApp() -> (String, String?)? {
        guard let data = runTool("/bin/ps", ["-Ao", "pcpu=,comm="], limit: 5) else { return nil }
        var byApp: [String: Double] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let cpu = Double(parts[0]), cpu > 0,
                  let r = parts[1].range(of: ".app/") else { continue }
            byApp[String(parts[1][..<r.lowerBound]) + ".app", default: 0] += cpu   // the outermost app
        }
        // Only real apps with an icon of their own: tools that ship as a bare bundle (Claude Code's
        // "claude") would show a lowercase name and a blank icon, so the next busiest app is named.
        let hasIcon = { (app: String) -> Bool in
            let info = Bundle(path: app)?.infoDictionary
            return info?["CFBundleIconFile"] != nil || info?["CFBundleIconName"] != nil
        }
        guard let (app, cpu) = byApp.filter({ !$0.key.hasPrefix("/System/") && hasIcon($0.key) })
                                    .max(by: { $0.value < $1.value }), cpu >= 1 else { return nil }
        let name = FileManager.default.displayName(atPath: app).replacingOccurrences(of: ".app", with: "")
        return (shortAppName(name), app)
    }

    // MARK: New apps

    /// An app installed in /Applications or ~/Applications (also one folder down, like "Adobe Photoshop/"
    /// or "Chrome Apps"): "Installed · Name" with its icon and its name in its colour; click opens it.
    /// Only once the app is all there: not while Finder is still copying it or a download is half
    /// done. An update (the same app replaced, or removed and put back within 2 minutes) and the apps
    /// already there when Island starts say nothing.
    private var knownApps: Set<String> = []                 // app paths seen complete
    private var pendingApps: Set<String> = []               // new, still being copied or downloaded
    private var removedApps: [String: Date] = [:]           // path → when it went (an update puts it back)
    private var pendingAppCheck: Timer?
    private var appsStale = false                            // New apps was off: learn the folder again first

    private func startAppInstallWatch() {
        if allows("alertApps") { knownApps = Self.installedApps() } else { appsStale = true }
        // AppIcons already watches both folders (and waits for 2 s of quiet after an install's burst).
        NotificationCenter.default.addObserver(forName: AppIcons.changed, object: nil, queue: .main) { [weak self] _ in
            self?.appsChanged()
        }
    }

    static let appFolders = ["/Applications", NSHomeDirectory() + "/Applications"]

    /// Every app in the folders and one folder down (a few hundred entries: milliseconds).
    static func installedApps() -> Set<String> {
        let fm = FileManager.default
        var apps = Set<String>()
        for dir in appFolders {
            for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where !name.hasPrefix(".") {
                let path = dir + "/" + name
                if name.hasSuffix(".app") { apps.insert(path); continue }
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { continue }
                for inner in (try? fm.contentsOfDirectory(atPath: path)) ?? [] where inner.hasSuffix(".app") && !inner.hasPrefix(".") {
                    apps.insert(path + "/" + inner)
                }
            }
        }
        return apps
    }

    /// All there: its Info.plist names a program that exists, and Finder isn't still copying it
    /// (Finder marks an item it's copying with the type 'brok').
    static func appComplete(_ path: String) -> Bool {
        guard let exe = appInfo(path)["CFBundleExecutable"] as? String,
              let size = (try? FileManager.default.attributesOfItem(atPath: path + "/Contents/MacOS/" + exe))?[.size] as? Int64,
              size > 0 else { return false }
        var info = [UInt8](repeating: 0, count: 32)
        if getxattr(path, "com.apple.FinderInfo", &info, 32, 0, 0) >= 8, String(bytes: info[0..<4], encoding: .ascii) == "brok" {
            return false
        }
        return true
    }

    /// The app's Info.plist, read fresh each time. (Bundle(path:) keeps the first answer for a path:
    /// a copy that failed and was tried again at the same place would read as unfinished for good.)
    static func appInfo(_ path: String) -> [String: Any] {
        NSDictionary(contentsOfFile: path + "/Contents/Info.plist") as? [String: Any] ?? [:]
    }

    private func appsChanged() {
        guard allows("alertApps") else { appsStale = true; return }     // off: /Applications isn't read
        let _u = Usage.begin("alertsAll"); defer { Usage.end(_u) }
        let now = Self.installedApps()
        for gone in knownApps.subtracting(now) { removedApps[gone] = Date() }
        removedApps = removedApps.filter { Date().timeIntervalSince($0.value) < 120 }
        knownApps.formIntersection(now)
        pendingApps.formIntersection(now)                     // a copy cancelled: forget it
        for path in now.subtracting(knownApps).subtracting(pendingApps) {
            if removedApps.removeValue(forKey: path) != nil { knownApps.insert(path) }   // an update: put back
            else { pendingApps.insert(path) }
        }
        for path in pendingApps where Self.appComplete(path) {
            pendingApps.remove(path); knownApps.insert(path)
            announceInstalled(path)
        }
        // Still arriving (a download paused, so the folders went quiet): look again every 10 s.
        pendingAppCheck?.invalidate(); pendingAppCheck = nil
        if !pendingApps.isEmpty {
            pendingAppCheck = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in self?.appsChanged() }
        }
    }

    private func announceInstalled(_ path: String) {
        guard allows("alertApps") else { return }
        let info = Self.appInfo(path)
        let name = (info["CFBundleDisplayName"] as? String)
            ?? FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: "")
        let icon = appIcon(atPath: path)
        showWhenFree(Notice(symbol: "checkmark.circle.fill", tint: .green, title: "Installed", subtitle: "",
                            trailing: shortName(name, room: wingValueRoom, medium: true),   // the full name: a long one scrolls
                            trailingTint: Color(nsColor: appColor(for: icon)), trailingIcon: icon,
                            opensApp: info["CFBundleIdentifier"] as? String, scrollsLong: true), for: 4)
    }

    // MARK: Disk almost full

    /// A disk running out of room, the Mac's own ("Storage · 8.4 GB Free") or a plugged-in drive or SD
    /// card ("T7 · 8.4 GB Free", its own icon): orange under 10 GB free, red under 3 GB (a warning nothing
    /// cuts short). A drive smaller than 100 GB warns under 10% / 3% instead, so a small stick isn't always
    /// "full". Free space is what Finder calls Available. Each shows once when the space drops past it,
    /// and again only after the space came back (1.5× the limit) and dropped again. Checked every minute
    /// and 10 s after login; a drive that's already almost full says so in its plug-in alert instead.
    /// Left out: Time Machine's backup disk (it fills it on purpose) and read-only disks.
    /// Click → Storage settings.
    private var diskTold: [String: Int] = [:]      // mount path → 0 nothing said, 1 orange said, 2 red said
    private var fakeDisk: (path: String, free: Int64, total: Int64)?   // ./test.sh disk:… stands in for one disk for 30 s
    private var fakeDiskUntil = Date.distantPast

    private func startDiskWatch() {
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in self?.checkDisks() }
        RunLoop.main.add(t, forMode: .common)
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.checkDisks() }
    }

    /// Free and total bytes of the disk at a path, and whether it's read-only (nothing can fill it).
    /// The plain free space comes from the kernel (statfs: microseconds, never wakes a sleeping drive).
    /// Near a limit (or with `finder`) the free space is what Finder shows as Available: the plain free
    /// space plus what macOS can clear for you (caches, local snapshots). That asks a system service
    /// (~6 ms) and is never less than the plain free space, so far from a limit the answer (fine) is
    /// the same without it. Every number Island shows is Finder's.
    static func space(at path: String, finder: Bool = false) -> (free: Int64, total: Int64, readOnly: Bool)? {
        var st = statfs()
        guard statfs(path, &st) == 0, st.f_blocks > 0 else { return nil }
        let block = Int64(st.f_bsize)
        let total = Int64(st.f_blocks) * block
        var free = Int64(st.f_bavail) * block
        let readOnly = st.f_flags & UInt32(MNT_RDONLY) != 0
        if finder || !readOnly && free < storageLimits(total).low * 3 / 2,   // near a limit (the re-arm level)
           let important = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
               .volumeAvailableCapacityForImportantUsage, important > 0 {   // 0: the disk doesn't report it (exFAT…)
            free = important
        }
        return (free, total, readOnly)
    }

    /// 0 fine, 1 almost full (orange), 2 very nearly full (red). Limits shrink for drives under 100 GB.
    static func fullness(_ s: (free: Int64, total: Int64, readOnly: Bool)) -> Int {
        if s.readOnly { return 0 }
        let (low, veryLow) = storageLimits(s.total)
        return s.free < veryLow ? 2 : s.free < low ? 1 : 0
    }

    /// The Mac's own disk, measured where your files are: "/" itself is macOS's sealed, read-only
    /// system volume (same space, but it reports read-only).
    static let macDisk = "/System/Volumes/Data"
    private let diskQueue = DispatchQueue(label: "island.disks", qos: .utility)

    private func checkDisks() {
        guard allows("alertStorage") else { return }      // off: no disk is measured
        let _u = Usage.begin("alertsAll"); defer { Usage.end(_u) }
        var disks: [(path: String, label: String, symbol: String)] = [(Self.macDisk, "Storage", "internaldrive.fill")]
        disks += drives.mounted.filter { !backups.backupMounts.contains($0.path) }.sorted { $0.path < $1.path }
        for path in Array(diskTold.keys) where !disks.contains(where: { $0.path == path }) { diskTold[path] = nil }  // unplugged
        let fake = Date() < fakeDiskUntil ? fakeDisk : nil
        // Measured off the main thread: a sleeping hard drive can take seconds to answer.
        diskQueue.async { [weak self] in
            let _u = Usage.begin("alertsAll"); defer { Usage.end(_u) }
            let measured = disks.compactMap { d -> ((path: String, label: String, symbol: String), (free: Int64, total: Int64, readOnly: Bool))? in
                if let f = fake, f.path == d.path { return (d, (f.free, f.total, false)) }
                return Self.space(at: d.path).map { (d, $0) }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                // Volumes of one APFS drive share its space (same size and free space): only the first
                // (by path, so always the same one) says so, not one alert per volume.
                var seen = Set<String>()
                for (d, s) in measured where d.path == Self.macDisk || self.drives.mounted.contains(where: { $0.path == d.path }) {
                    guard seen.insert("\(s.total)/\(s.free)").inserted else { continue }
                    self.diskChecked(d, s)      // (a drive unplugged while it was measured is left out)
                }
            }
        }
    }

    private func diskChecked(_ d: (path: String, label: String, symbol: String), _ s: (free: Int64, total: Int64, readOnly: Bool)) {
        var told = diskTold[d.path] ?? 0
        let (low, veryLow) = storageLimits(s.total)
        if s.free >= low * 3 / 2 { told = 0 } else if s.free >= veryLow * 3 / 2 { told = min(told, 1) }   // room again
        let level = Self.fullness(s)
        defer { diskTold[d.path] = max(told, level) }
        guard level > told else { return }
        let veryFull = level == 2
        let tint: Color = veryFull ? .red : .orange
        let n = Notice(symbol: d.symbol, tint: tint, title: d.label, subtitle: "",
                       trailing: "\(Self.bytes(max(s.free, 0))) Free", trailingTint: tint,
                       opensApp: Self.storageSettings, urgent: veryFull, scrollsLong: d.path != Self.macDisk)
        guard allows("alertStorage") else { return }
        if veryFull { show(n, for: 6) } else { showWhenFree(n, for: 4) }
    }

    /// Not an app: clicking "Storage" opens System Settings on its Storage page.
    static let storageSettings = "x-apple.systempreferences:com.apple.settings.Storage"

    private func startBatteryWatch() {
        lastBattery = readBattery()
        model.battery = lastBattery
        // Restarted while still on the charger: carry on with this plug-in. Within its first 5 minutes the
        // plug-in time too (Full In may still be due); what was already said is never said again
        // ("Charged", "Paused", "Full In").
        let d = UserDefaults.standard, at = Date(timeIntervalSince1970: d.double(forKey: "pluggedAt"))
        let since = Date().timeIntervalSince(at)
        if lastBattery?.onAC == true {
            pluggedAt = since >= 0 && since < 300 ? at : .distantPast     // (a clock set back: not trusted)
            toldFullIn = d.bool(forKey: "toldFullIn")
            toldCharged = d.bool(forKey: "toldCharged"); toldPaused = d.bool(forKey: "toldPaused")
        } else {
            forgetCharging()
        }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        powerSource = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            Unmanaged<AppDelegate>.fromOpaque(ctx).takeUnretainedValue().batteryChanged()
        }, ctx)?.takeRetainedValue()
        if let powerSource { CFRunLoopAddSource(CFRunLoopGetMain(), powerSource, .defaultMode) }
    }

    private var fakePowerUntil = Date.distantPast   // ./test.sh power:… holds off the real battery for 30 s

    private func batteryChanged() {
        let _u = Usage.begin("alertsAll"); defer { Usage.end(_u) }
        guard Date() > fakePowerUntil, let b = readBattery() else { return }
        powerChanged(b)
    }

    private func powerChanged(_ b: BatteryInfo) {
        model.battery = b
        defer { lastBattery = b; chargeFollowUp(b) }
        guard let old = lastBattery else { return }
        if b.onAC && !old.onAC {
            pluggedAt = Date(); toldFullIn = false; toldPaused = false; toldCharged = false; notChargingSince = nil
            // Right after plugging in macOS often still says "not charging", so don't guess.
            if allows("alertPower") { show(Notice(symbol: "bolt.fill", tint: .green, title: "Charging", subtitle: "",
                        trailing: chargingValue(b.percent), trailingTint: .green), for: 3) }
        } else if !b.onAC && old.onAC {
            forgetCharging()
            if allows("alertPower") { show(Notice(symbol: batterySymbol(b), tint: islandWhite, title: "On Battery", subtitle: "",
                        trailing: "\(b.percent)%"), for: 3) }
        } else if !b.onAC, lowBatteryLevels.contains(where: { old.percent > $0 && b.percent <= $0 }) {
            if allows("alertLowBattery") { show(Notice(symbol: "battery.25percent", tint: .red, title: "Battery",
                        subtitle: "", trailing: "\(b.percent)%", trailingTint: .red, urgent: true), for: 6) }
        } else if b.onAC, b.percent >= 100, old.percent < 100, !toldCharged {
            // Once per plug-in: left on the charger, macOS lets the battery slip to 99% and tops it up
            // again and again, which would announce "Charged" each time.
            toldCharged = true
            if allows("alertPower") { show(Notice(symbol: "battery.100percent.bolt", tint: .green, title: "Charged", subtitle: "",
                        trailing: "100%", trailingTint: .green), for: 3) }
        }
    }

    // MARK: Claude Code, copies, drives, network, backups, charging

    /// Brings an app forward (clicking "Claude · Done").
    private func openApp(_ id: String) {
        model.notice = nil
        if id.hasPrefix("x-apple.systempreferences:") || id.hasPrefix("https://"), let url = URL(string: id) {
            NSWorkspace.shared.open(url); return       // Storage, Accessibility, Island's GitHub page
        }
        if id == "report" { NSWorkspace.shared.open(ProblemReport.url()); return }       // "Island restarted · Report"
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    /// `island alert "Claude" "Done" asterisk com.apple.Terminal com.anthropic.claudefordesktop` (Claude Code's hooks send this):
    /// the app's icon and name on the left, the news on the right; click to go there. Not when that app
    /// is already in front (you're looking at it), and never over another alert.
    /// `iconApp`: whose icon to show when it isn't the app a click opens (Claude's icon on an alert
    /// from Claude Code running in Terminal). Without the app's icon, the SF Symbol shows instead.
    private func appAlert(title: String, detail: String, symbol: String, app: String?, iconApp: String? = nil) {
        guard allows("alertClaude") else { return }
        if let app, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == app { return }
        let icon = (iconApp ?? app).flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.map { appIcon(atPath: $0.path) }
        // "Waiting" (Claude Code asking your permission; was "Needs You", still understood): orange,
        // a warning other news waits behind.
        // Exactly "Waiting": your own `island alert … "Waiting for review"` stays plain news.
        let d = detail.lowercased().trimmingCharacters(in: .whitespaces)
        let needsYou = d == "waiting" || d.contains("needs")
        let n = Notice(symbol: symbol, tint: islandWhite, title: title, subtitle: "", trailing: detail,
                       trailingTint: needsYou ? .orange : islandWhite, leadingIcon: icon, opensApp: app, urgent: needsYou, isAppAlert: true)
        // Another alert on screen (Saved, Charging, Low Battery…): this one waits and shows once that
        // goes, instead of being lost.
        if !(model.liveNotice == nil || model.liveNotice?.opensClipboard == true || model.liveNotice?.isAppAlert == true) {
            queueBehind(n, for: needsYou ? 6 : 4); return
        }
        // Another session's "Done" waits for a "Waiting" to finish showing instead of replacing it.
        if needsYou { show(n, for: 6) } else { showWhenFree(n, for: 4) }
    }

    private let copies = FileCopyWatcher()
    private let drives = DriveWatcher()
    private let backups = BackupWatcher()
    private let netMonitor = NWPathMonitor()
    private let locator = CLLocationManager()
    private var copyTask: SystemTask? { didSet { showTasks() } }
    private var backupTask: SystemTask? { didSet { showTasks() } }
    /// Settings: Copies and backups off → no ring and no "Copied" / "Backup · Done".
    private func showTasks() { model.task = allows("showCopies") ? copyTask ?? backupTask : nil }

    private func startSystemWatch() {
        AppIcons.shared.start()
        NotificationCenter.default.addObserver(forName: AppIcons.changed, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            for i in self.model.clips.indices {                // clipboard rows: the source app's current icon
                if let p = self.model.clips[i].sourcePath { self.model.clips[i].sourceIcon = appIcon(atPath: p) }
            }
            self.model.objectWillChange.send()                // the player's music-app icon
        }
        // Location access only so macOS reveals the Wi-Fi network's name; Island never asks where you are.
        if locator.authorizationStatus == .notDetermined { locator.requestWhenInUseAuthorization() }
        copies.onChange = { [weak self] t in self?.copyTask = t }
        copies.onFinished = { [weak self] dest in
            guard self?.allows("showCopies") == true else { return }
            self?.showWhenFree(Notice(symbol: "checkmark.circle.fill", tint: .green, title: "Copied", subtitle: "",
                              trailing: shortName(dest, room: wingValueRoom, medium: true), trailingTint: islandWhite,
                              scrollsLong: true), for: 3)
        }
        drives.onMount = { [weak self] label, free, symbol, path in
            guard let self else { return }
            let announce = { (free: Int64?, level: Int) in
                guard self.allows("alertDrives") else { return }
                self.showWhenFree(Notice(symbol: symbol, tint: islandWhite, title: label, subtitle: "",
                                  trailing: free.map { "\(Self.bytes($0)) Free" } ?? "Connected",
                                  trailingTint: level == 2 ? .red : level == 1 ? .orange : .gray,
                                  scrollsLong: true), for: 3)
            }
            guard let path else { announce(free, 0); return }       // ./test.sh drivemount
            // Already almost full when plugged in: the free space in orange/red, and no second alert for it.
            // First: is it Time Machine's disk (asked now, it may have just been plugged in)? Then the space
            // Finder shows, measured off the main thread.
            self.backups.refreshBackupMounts {
                let isBackup = self.backups.backupMounts.contains(path)
                self.diskQueue.async {
                    let space = Self.space(at: path, finder: true)
                    DispatchQueue.main.async {
                        let level = isBackup ? 0 : space.map { Self.fullness($0) } ?? 0
                        self.diskTold[path] = level
                        announce(space?.free, level)
                    }
                }
            }
        }
        drives.onGone = { [weak self] name, ejected in
            // Pulled out without ejecting: an orange warning, since a file being saved may be incomplete.
            let n = Notice(symbol: ejected ? "eject.fill" : "externaldrive.badge.exclamationmark",
                           tint: ejected ? islandWhite : .orange, title: name,
                           subtitle: "", trailing: ejected ? "Ejected" : "Not Ejected",
                           trailingTint: ejected ? .green : .orange, urgent: !ejected, scrollsLong: true)
            guard self?.allows("alertDrives") == true else { return }
            if ejected { self?.showWhenFree(n, for: 3) } else { self?.show(n, for: 4) }
        }
        drives.start()
        backups.onChange = { [weak self] t in self?.backupTask = t }
        backups.onFinished = { [weak self] in
            guard self?.allows("showCopies") == true else { return }
            self?.showWhenFree(Notice(symbol: "checkmark.circle.fill", tint: .green, title: "Backup", subtitle: "",
                              trailing: "Done", trailingTint: islandWhite), for: 3)
        }
        updateBackgroundWork()      // now that copies and backups report somewhere
        netMonitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            // Your iPhone's hotspot over Wi-Fi, or over its cable ("iPhone USB": macOS marks both as costly).
            let usb = online && path.isExpensive && path.usesInterfaceType(.wiredEthernet)
            let hotspot = online && path.isExpensive && path.usesInterfaceType(.wifi) || usb
            let kind = usb ? Self.interfaceName(path.availableInterfaces.first { $0.type == .wiredEthernet }?.name) ?? "USB"
                : path.usesInterfaceType(.wiredEthernet) ? "Ethernet" : hotspot ? "Hotspot" : "Wi-Fi"
            DispatchQueue.main.async {
                guard let self, Date() > self.fakeNetUntil else { return }   // ./test.sh net:… is running
                // Off: nothing is worked out (no Wi-Fi name asked); back on, the state is learnt quietly.
                guard self.allows("alertNetwork") else { self.netOnline = nil; self.lastWifi = nil; return }
                self.networkChanged(online: online, hotspot: hotspot, kind: kind)
                self.wifiMaybeChanged(onWifi: online && path.usesInterfaceType(.wifi))
            }
        }
        netMonitor.start(queue: DispatchQueue(label: "island.network"))
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                          queue: .main) { [weak self] _ in self?.wokeAt = Date() }
        let power = Timer(timeInterval: 20, repeats: true) { [weak self] _ in
            guard let self, self.allows("alertPower"), self.lastBattery?.onAC == true, Date() > self.fakePowerUntil,
                  let b = readBattery() else { return }
            self.powerChanged(b)                  // macOS's charge estimate and holds don't always notify
        }
        RunLoop.main.add(power, forMode: .common)
    }

    /// A size in Finder's units (1 GB = 1,000,000,000 bytes), short enough for the wing: whole numbers
    /// from 100 up, else one decimal ("287 GB", "45.2 GB", "8.4 GB", "9 GB", "1.8 TB"). Finder's two
    /// decimals ("287.19 GB Free") overflowed the wing and scrolled.
    static func bytes(_ n: Int64) -> String {
        var v = Double(max(n, 0)) / 1e6, unit = "MB"
        for next in ["GB", "TB"] where v >= 999.5 { v /= 1000; unit = next }
        let f = NumberFormatter()
        f.numberStyle = .decimal; f.usesGroupingSeparator = false
        f.maximumFractionDigits = v >= 99.95 ? 0 : 1; f.minimumFractionDigits = 0
        return "\(f.string(from: NSNumber(value: v)) ?? "\(Int(v))") \(unit)"
    }

    // Network: "Offline" only once it's lasted 4 s (switching networks drops it for a moment), never
    // just after waking from sleep, and "Back Online" only after an "Offline" or on joining a different
    // Wi-Fi network (see wifiMaybeChanged). Joining your iPhone's
    // hotspot says so.
    private var netOnline: Bool?
    private var fakeNetUntil = Date.distantPast    // ./test.sh net:… holds off the real network for 30 s
    private var netHotspot = false
    private var toldOffline = false
    private var offlineCheck: DispatchWorkItem?
    private var wokeAt = Date.distantPast
    private var lastWifi: String?                  // the Wi-Fi network last joined, by name
    private var wifiCheck: DispatchWorkItem?
    private var toldOnlineAt = Date.distantPast    // "Online" after "Offline" already named the network
    private var fakeWifi: String?                  // ./test.sh joinwifi:<name> stands in for the real name

    /// Joined a different Wi-Fi network than the last one: "Online · Its Name". Checked 1 s after the
    /// connection settles (the name comes with it). Nothing at launch, for the same network again
    /// (after sleep or a drop), for your iPhone's hotspot (that says "Hotspot"), or without Location
    /// access (macOS hides the name, so networks can't be told apart).
    private func wifiMaybeChanged(onWifi: Bool) {
        wifiCheck?.cancel()
        guard onWifi else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.netOnline == true, let name = self.fakeWifi ?? Self.wifiName() else { return }
            let was = self.lastWifi
            self.lastWifi = name
            guard let was, was != name, !self.netHotspot,
                  Date().timeIntervalSince(self.toldOnlineAt) > 3, self.allows("alertNetwork") else { return }
            self.showWhenFree(Notice(symbol: "wifi", tint: .green, title: "Online", subtitle: "",
                                     trailing: shortName(name, room: wingValueRoom, medium: true),
                                     trailingTint: islandWhite, scrollsLong: true), for: 3)
        }
        wifiCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: work)
    }

    private func networkChanged(online: Bool, hotspot: Bool, kind: String) {
        defer { netOnline = online; netHotspot = hotspot }
        guard let was = netOnline else { return }            // at launch: just learn the state
        if !online, was {
            offlineCheck?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.netOnline == false, Date().timeIntervalSince(self.wokeAt) > 20 else { return }
                self.toldOffline = true
                guard self.allows("alertNetwork") else { return }
                self.showWhenFree(Notice(symbol: "wifi.slash", tint: .red, title: "Offline", subtitle: "",
                                 trailing: "No Internet", trailingTint: .gray), for: 4)
            }
            offlineCheck = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
        } else if online, !was {
            offlineCheck?.cancel()
            if toldOffline {
                toldOffline = false
                toldOnlineAt = Date()
                // "Online · Home Wi-Fi": the network's name goes on the right, where a typical name fits
                // the normal wing. Without Location access macOS hides the name: "Online · Wi-Fi".
                if allows("alertNetwork") { showWhenFree(Notice(symbol: hotspot ? "personalhotspot" : "wifi", tint: .green, title: "Online",
                            subtitle: "", trailing: shortName((["Wi-Fi", "Hotspot"].contains(kind) ? Self.wifiName() : nil) ?? kind, room: wingValueRoom, medium: true),
                            trailingTint: islandWhite, scrollsLong: true), for: 3) }
                return
            }
        }
        if online, hotspot, !netHotspot, allows("alertNetwork") {
            // The iPhone's hotspot name ("Pavan's iPhone"), or the cable's ("iPhone USB").
            let name = kind == "Hotspot" ? Self.wifiName() : kind
            showWhenFree(Notice(symbol: "personalhotspot", tint: .green, title: "Hotspot", subtitle: "",
                        trailing: shortName(name ?? "Connected", room: wingValueRoom, medium: true),
                        trailingTint: islandWhite, scrollsLong: true), for: 3)
        }
    }

    /// What macOS calls a network connection in Network settings ("iPhone USB" for en7), or nil.
    static func interfaceName(_ bsd: String?) -> String? {
        guard let bsd, let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return nil }
        let i = all.first { SCNetworkInterfaceGetBSDName($0) as String? == bsd }
        return i.flatMap { SCNetworkInterfaceGetLocalizedDisplayName($0) as String? }
    }

    /// The Wi-Fi network's name; nil unless Island has Location access (macOS hides it otherwise).
    static func wifiName() -> String? {
        guard let n = CWWiFiClient.shared().interface()?.ssid(), !n.isEmpty else { return nil }
        return n
    }

    // Charging: "Full In 1 h 5 min" once macOS has worked it out (within 5 minutes of plugging in),
    // and "Charging · Paused 80%" when it holds the battery (Optimized Charging, a charge limit) for a minute.
    // Kept across restarts (an update, a rebuild, the watchdog): Island restarting a minute after you
    // plug in, before macOS has worked out the time, would otherwise forget the plug-in and say nothing.
    private var pluggedAt = Date.distantPast {
        didSet { UserDefaults.standard.set(pluggedAt.timeIntervalSince1970, forKey: "pluggedAt") }
    }
    private var toldFullIn = false {
        didSet { UserDefaults.standard.set(toldFullIn, forKey: "toldFullIn") }
    }
    private var toldCharged = false {            // "Charged" already shown since plugging in
        didSet { UserDefaults.standard.set(toldCharged, forKey: "toldCharged") }
    }
    private var toldPaused = false {
        didSet { UserDefaults.standard.set(toldPaused, forKey: "toldPaused") }
    }
    private var notChargingSince: Date?
    /// Off the charger: what Island kept about this plug-in (for a restart while plugged in) is gone.
    private func forgetCharging() {
        ["pluggedAt", "toldFullIn", "toldCharged", "toldPaused"].forEach { UserDefaults.standard.removeObject(forKey: $0) }
    }

    private func chargeFollowUp(_ b: BatteryInfo) {
        guard b.onAC else { notChargingSince = nil; return }
        let calm = model.liveNotice == nil || model.liveNotice?.opensClipboard == true
        if !toldFullIn, b.charging, let m = b.minutesToFull, Date().timeIntervalSince(pluggedAt) < 300, calm {
            toldFullIn = true
            if allows("alertPower") { show(Notice(symbol: "bolt.fill", tint: .green, title: "Full In", subtitle: "",
                        trailing: Self.duration(m), trailingTint: .green), for: 3) }
        }
        if b.charging || b.percent >= 100 { notChargingSince = nil; return }
        let since = notChargingSince ?? Date()
        notChargingSince = since
        // Only after you plug in: Island starting while the Mac is already plugged in and held says nothing.
        if !toldPaused, pluggedAt != .distantPast, Date().timeIntervalSince(since) >= 60,
           Date().timeIntervalSince(pluggedAt) >= 60, calm {
            toldPaused = true
            // "Charging · Paused 80%" fits the normal wings ("Charge Paused" would widen the island).
            if allows("alertPower") { show(Notice(symbol: "pause.circle.fill", tint: .yellow, title: "Charging", subtitle: "",
                        trailing: "Paused \(b.percent)%", trailingTint: .yellow), for: 4) }
        }
    }

    static func duration(_ minutes: Int) -> String {
        minutes < 60 ? "\(minutes) min" : minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    // MARK: Mouse, keyboard, trackpad

    private var inputDevicePort: IONotificationPortRef?
    /// A Magic Mouse, Keyboard or Trackpad turned on or off: the ring follows at once instead of at the
    /// next 15 s read. macOS tells us through IOKit; a new one's battery is known a few seconds later.
    private func startInputDeviceWatch() {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        inputDevicePort = port
        IONotificationPortSetDispatchQueue(port, .main)
        let me = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOServiceMatchingCallback = { ctx, iter in
            var changed = false
            while true { let s = IOIteratorNext(iter); if s == 0 { break }; IOObjectRelease(s); changed = true }
            guard changed, let ctx else { return }
            let me = Unmanaged<AppDelegate>.fromOpaque(ctx).takeUnretainedValue()
            for after in [0.3, 2, 5] {
                DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak me] in me?.refreshDevices(force: true) }
            }
        }
        for kind in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iter: io_iterator_t = 0
            guard IOServiceAddMatchingNotification(port, kind, IOServiceMatching("AppleDeviceManagementHIDEventService"),
                                                   callback, me, &iter) == KERN_SUCCESS else { continue }
            while true { let s = IOIteratorNext(iter); if s == 0 { break }; IOObjectRelease(s) }   // arms it; what's there now isn't news
        }
    }

    // MARK: Headphones

    private func startHeadphoneWatch() {
        let current = defaultOutputDevice()
        lastOutput = current?.name                   // no notice for whatever is already connected
        lastOutputBluetooth = current?.bluetooth ?? false
        lastOutputID = defaultOutputID()
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { [weak self] _, _ in
            self?.outputChanged()
        }
    }

    private func outputChanged() {
        let dev = defaultOutputDevice()
        // Headphones gone (e.g. AirPods moved to the iPhone) and macOS fell back to the speakers:
        // pause first, before anything else, so as little sound as possible leaks out loud.
        // Only when they really went away: if the headphones are still connected to the Mac,
        // you picked the speakers yourself (Control Centre, Sound settings) — keep playing.
        if let dev, dev.name != lastOutput, lastOutputBluetooth, !dev.bluetooth,
           Date().timeIntervalSince(userPickedOutputAt) > 3, !deviceStillConnected(lastOutputID) {
            pauseForDisconnect(previous: lastOutput ?? "Headphones")
        }
        updateOutputInfo()
        if audioTap.isRunning, let b = audioTap.bundleID { audioTap.stop(); audioTap.start(bundleID: b) }
        // Headphones or a speaker came or went: the ring follows. Gone ones leave at once (the
        // Bluetooth link outlives the sound output by a while); macOS knows a new device's battery
        // only a few seconds after it connects, so read it a few times.
        let still = playable(model.devices)
        if still != model.devices { model.devices = still }
        for after in [1.0, 4, 10] {
            DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak self] in self?.refreshDevices(force: true) }
        }
        guard let dev, dev.name != lastOutput else { return }
        lastOutput = dev.name
        lastOutputBluetooth = dev.bluetooth
        lastOutputID = defaultOutputID()
        guard dev.bluetooth else { return }
        // AirPods and Beats: macOS already shows its own connected popup with battery — don't repeat it.
        // Other Bluetooth headphones get no popup from macOS, so the island shows one.
        DispatchQueue.global(qos: .userInitiated).async {
            guard !isAppleBluetooth(named: dev.name) else { return }
            let battery = bluetoothBattery(named: dev.name)
            DispatchQueue.main.async {
                guard self.lastOutput == dev.name else { return }
                var n = Notice(symbol: headphoneSymbol(dev.name), tint: islandWhite, title: "Connected", subtitle: dev.name)
                if let battery {
                    n.trailing = "\(battery.lowest)%"
                    n.trailingTint = battery.lowest <= 20 ? .red : .green
                }
                if self.allows("alertHeadphones") { self.show(n, for: 4) }
            }
        }
    }

    /// Is this audio device still attached and usable as an output?
    private func deviceStillConnected(_ id: AudioObjectID) -> Bool {
        guard id != 0, outputDevices().contains(where: { $0.id == id }) else { return false }
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsAlive,
                                              mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &alive) == noErr else { return false }
        return alive != 0
    }

    /// "Paused · Spotify": every pause Island makes names the music player it paused, with its icon,
    /// in that player's colour (YouTube Music in Brave as "YT Music" with Brave's icon, to fit).
    private func pausedNotice(_ app: String, undoable: Bool = false) -> Notice {
        let icon = playerIcon(app)
        return Notice(symbol: "pause.circle.fill", tint: islandWhite, title: "Paused", subtitle: "",
                      trailing: app == MusicPlayers.youTubeMusic ? "YT Music" : app,
                      trailingTint: Color(nsColor: appColor(for: icon)), trailingIcon: icon, undoable: undoable)
    }

    /// Pauses the music when headphones disconnect, like iPhone.
    private func pauseForDisconnect(previous: String) {
        let _u = Usage.begin("pauseOnDisconnect"); defer { Usage.end(_u) }
        guard pauseOnDisconnect, let np = model.nowPlaying, np.isPlaying else { return }
        media.command("pause", app: np.app)
        show(pausedNotice(np.app), for: 3)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.refreshMusic() }
    }

    /// Like iPhone: when another app (Stremio, a browser video…) starts playing, pause the music.
    /// Its real loudness is checked, so a notification beep doesn't count: about 2 s of continuous
    /// sound is needed. A video paused (silent) for 3 s or more and played again pauses the music
    /// again, even though browsers and players keep their sound channel open in between. Never
    /// resumes the music by itself; a video that keeps playing while you press play is left alone
    /// until it goes silent.
    private func checkOtherAudio(now: Date) {
        let _u = Usage.begin("pauseForOtherAudio"); defer { Usage.end(_u) }
        guard pauseForOtherAudio, !userAway else {
            stopLoudnessProbes()
            // The bare notch over a full-screen video doesn't depend on pausing music for it.
            if userAway { updateFullScreenVideo([]) }
            else if Int(now.timeIntervalSince1970 * 2) % 2 == 0 { updateFullScreenVideo(OtherAudio.playing()) }
            return
        }
        // Asking macOS which apps are making sound costs its sound service a little each time:
        // ask once a second (every other tick); loudness checks still run twice a second.
        otherAudioTick += 1
        if otherAudioTick % 2 == 1 || lastSources == nil { lastSources = OtherAudio.playing() }
        // YouTube Music playing in Brave: Brave's sound is that music, not something to pause it for.
        let sources = (lastSources ?? []).filter { !(BraveLink.shared.isPlaying && $0.bundle.hasPrefix(MusicPlayers.brave)) }
        let ids = Set(sources.map(\.id))
        if Int(now.timeIntervalSince1970 * 2) % 2 == 0 { updateFullScreenVideo(sources) }   // once a second
        if !otherAudioPrimed {
            // Just launched (login, rebuild, restart): a video that's already playing isn't starting
            // now, so don't pause the music for it.
            otherAudioPrimed = true
            UserDefaults.standard.removeObject(forKey: "pausedFor")      // left by older versions
            for src in sources {
                otherAudioSince[src.id] = .distantPast
                otherAudioHandled.insert(src.id)
            }
        }
        otherAudioSince = otherAudioSince.filter { ids.contains($0.key) }
        otherAudioHandled.formIntersection(ids)
        probeFailed.formIntersection(ids)
        // The video the music was paused for closed its sound (ended, closed, or paused a while):
        // after 10 quiet seconds, offer to bring the music back (never automatic).
        if !pausedFor.subtracting(ids).isEmpty, model.nowPlaying?.isPlaying == false { resumeQuietSince = now }
        pausedFor.formIntersection(ids)
        pausedAt = pausedAt.filter { ids.contains($0.key) }
        for (id, probe) in loudnessProbes where !ids.contains(id) { probe.stop(); loudnessProbes[id] = nil }

        // Nothing to pause: listen to nothing, except the app Island paused the music for —
        // its silences (video paused) are noted so a quick pause → play music → resume still counts.
        let musicPlaying = model.nowPlaying?.isPlaying == true
        defer { musicWasPlaying = musicPlaying }
        // You started the music over these apps: leave the music alone for them from now on.
        if musicPlaying, !musicWasPlaying {
            for src in sources where keptApps[src.bundle] == nil { pauseLog("music started · \(src.bundle) kept: never pauses the music") }
            for src in sources { keptApps[src.bundle] = now }
            // The music is back: the pause Island made is over, so no "Resume" hint when that app closes later.
            pausedFor.removeAll(); pausedAt.removeAll(); resumeQuietSince = nil
        }
        for src in sources where keptApps[src.bundle] != nil { keptApps[src.bundle] = now }
        keptApps = keptApps.filter { now.timeIntervalSince($0.value) < 300 }
        if let q = resumeQuietSince {
            if musicPlaying || !sources.isEmpty { resumeQuietSince = nil }          // music back, or a video again
            else if now.timeIntervalSince(q) >= 10, let np = model.nowPlaying {
                resumeQuietSince = nil
                let icon = playerIcon(np.app)
                show(Notice(symbol: "play.circle.fill", tint: islandWhite, title: "Resume", subtitle: "",
                            trailing: np.app, trailingTint: Color(nsColor: appColor(for: icon)),
                            trailingIcon: icon, undoable: true), for: 6)        // click: play
            }
        }
        guard musicPlaying else {
            probeDone.removeAll()
            for (id, probe) in loudnessProbes {
                // Watch the app the music was paused for only 15 s after the pause (catches a quick
                // pause → resume of the video), then stop so macOS's recording dot goes away.
                let watch = pausedFor.contains(id) && now.timeIntervalSince(pausedAt[id] ?? .distantPast) < 15
                if watch {
                    if let share = probe.takeLoudShare(), share < 0.05 { probe.lastSilentAt = now }
                } else { probe.stop(); loudnessProbes[id] = nil }
            }
            for src in sources where otherAudioSince[src.id] == nil { otherAudioSince[src.id] = now }
            otherAudioHandled.formUnion(ids)     // already playing before the music: not a fresh start
            return
        }

        for src in sources {
            if keptApps[src.bundle] != nil {
                // Started the music over it: never paused for while it keeps playing. It's still listened
                // to (only while the bars listen anyway, so no extra recording dot), and once it's been
                // quiet 3 s (the video paused) it's no longer kept: playing it again pauses the music, as
                // for any video. Browsers keep their sound channel open while paused, so going by the
                // channel alone kept them for good.
                guard liveBars, !probeFailed.contains(src.id) else {
                    if let p = loudnessProbes[src.id] { p.stop(); loudnessProbes[src.id] = nil }
                    continue
                }
                if loudnessProbes[src.id] == nil {
                    if let p = LoudnessProbe(process: src.id) { p.armed = false; loudnessProbes[src.id] = p }
                    else { probeFailed.insert(src.id); continue }
                }
                guard let p = loudnessProbes[src.id] else { continue }
                if let share = p.takeLoudShare(), now.timeIntervalSince(p.started) >= 0.6 {
                    if share < 0.05 { p.lastSilentAt = now }
                    p.recent = Array((p.recent + [share]).suffix(5))
                    p.quietTicks = share < 0.05 ? p.quietTicks + 1 : 0
                }
                p.sounding = p.recent.count >= 4 && p.recent.reduce(0, +) / Double(p.recent.count) >= 0.4
                if p.quietTicks >= 6 {
                    keptApps[src.bundle] = nil
                    p.armed = true; p.sounding = false; p.keepMusic = false
                    pauseLog("\(src.bundle) kept app quiet 3 s · no longer kept · armed")
                }
                continue
            }
            let isNew = otherAudioSince[src.id] == nil
            let since = otherAudioSince[src.id] ?? now
            otherAudioSince[src.id] = since
            var startedNow = false

            if !probeFailed.contains(src.id), !probeDone.contains(src.id) {
                var probe = loudnessProbes[src.id]
                if probe == nil {
                    if let p = LoudnessProbe(process: src.id) {
                        // Opened its sound while the music plays: that's a start. An app whose sound was
                        // already on when the music started must go quiet first.
                        p.armed = isNew || !otherAudioHandled.contains(src.id)
                        loudnessProbes[src.id] = p
                        probe = p
                    } else { probeFailed.insert(src.id) }
                }
                if let p = probe {
                    if !musicWasPlaying, !p.keepMusic {
                        // Music just started again. If this app was silent a moment ago (video paused),
                        // its sound now is a resume: start fresh and pause the music again.
                        p.recent = []; p.sounding = false; p.quietTicks = 0; p.windowStart = now
                        // Also if it started or resumed in the last 15 s (Stremio closes its sound while
                        // paused, so a resume shows up as a fresh start): you're switching back to the video.
                        if now.timeIntervalSince(p.lastSilentAt) < 15 || now.timeIntervalSince(since) < 15 { p.armed = true }
                        pauseLog("music started · \(src.bundle) silent \(Int(now.timeIntervalSince(p.lastSilentAt)))s ago, sound since \(Int(now.timeIntervalSince(since)))s · armed=\(p.armed)")
                    }
                    let share = p.takeLoudShare()
                    if let share, now.timeIntervalSince(p.started) >= 0.6 {   // skip the silent warm-up
                        if share < 0.05 { p.lastSilentAt = now }
                        p.recent = Array((p.recent + [share]).suffix(5))
                        p.quietTicks = share < 0.05 ? p.quietTicks + 1 : 0
                    }
                    // Sound in most of the last 2.5 s (speech has short gaps between words; a beep doesn't).
                    let soundNow = p.recent.count >= 4
                        && p.recent.reduce(0, +) / Double(p.recent.count) >= 0.4
                        && p.recent.filter({ $0 > 0.15 }).count >= 3
                    if p.quietTicks >= 6 { if !p.armed { pauseLog("\(src.bundle) quiet 3 s · armed") }; p.sounding = false; p.armed = true; p.keepMusic = false }   // 3 s of real silence (video paused)
                    // Music just (re)started and this app is silent right now (video paused):
                    // its next sound is a resume, even if that comes within 3 s.
                    if !p.armed, !p.sounding, !p.keepMusic, p.quietTicks >= 1, p.recent.count <= 2 { p.armed = true; pauseLog("\(src.bundle) quiet right after play · recent=\(p.recent.map { String(format: "%.2f", $0) }) · armed") }
                    if soundNow, !p.sounding {
                        p.sounding = true
                        startedNow = p.armed
                        pauseLog("\(src.bundle) sounding · recent=\(p.recent.map { String(format: "%.2f", $0) }) · \(p.armed ? "PAUSE music" : "left alone")")
                        p.armed = false
                    }
                }
            }
            // Live Music Bars off: each check lasts at most 8 s (enough to tell a video from a beep and
            // to catch a resume right after you press play), so macOS's recording dot goes away.
            if !liveBars, !startedNow, let p = loudnessProbes[src.id], now.timeIntervalSince(p.windowStart) > 8 {
                p.stop(); loudnessProbes[src.id] = nil; probeDone.insert(src.id)
            }
            if probeFailed.contains(src.id) {
                // Measuring couldn't start: go by how long the sound is on.
                if !otherAudioHandled.contains(src.id), now.timeIntervalSince(since) >= 4 { startedNow = true }
            }
            guard startedNow else { continue }
            otherAudioHandled.insert(src.id)
            pausedFor.insert(src.id)
            pausedAt[src.id] = now
            guard var np = model.nowPlaying, np.isPlaying else { continue }
            media.command("pause", app: np.app)
            np.isPlaying = false
            model.nowPlaying = np               // paused now, not 0.4 s later: no second pause / notice
            show(pausedNotice(np.app, undoable: true), for: 4)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.refreshMusic() }
        }
    }

    /// Clicked the "Paused" notice: the pause was unwanted. Play the music again and leave the
    /// app that caused it alone (until it's really paused, then normal rules again).
    private func undoPause() {
        model.notice = nil
        for id in pausedFor {
            otherAudioSince[id] = .distantPast
            otherAudioHandled.insert(id)
            if let p = loudnessProbes[id] {
                p.keepMusic = true; p.armed = false; p.sounding = true; p.lastSilentAt = .distantPast
            }
        }
        pausedFor.removeAll(); pausedAt.removeAll()
        guard var np = model.nowPlaying else { return }
        media.command("play", app: np.app)
        np.isPlaying = true
        model.nowPlaying = np
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.refreshMusic() }
    }

    /// Does the app in front have a window filling this screen (full screen)? On a notch screen the
    /// strip beside the notch doesn't count. Window sizes and owners need no permission.
    private func fillsScreen(_ front: NSRunningApplication, _ scr: NSScreen) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return false }
        let full = scr.frame.size
        // The screen in window-list coordinates, so a full-screen app on another display doesn't count.
        let displayID = (scr.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        let bounds = displayID.map { CGDisplayBounds($0) }
        let below = model.drawnNotch ? 0 : model.notchHeight   // a drawn notch has no strip above
        return list.contains { w in
            guard (w[kCGWindowOwnerPID as String] as? Int32) == front.processIdentifier,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
            if let nb = bounds,
               !nb.contains(CGPoint(x: (b["X"] ?? 0) + (b["Width"] ?? 0) / 2, y: (b["Y"] ?? 0) + (b["Height"] ?? 0) / 2)) {
                return false
            }
            return (b["Width"] ?? 0) >= full.width - 1 && (b["Height"] ?? 0) >= full.height - below - 1
        }
    }

    /// Drawn notch only: is the app in front full screen? Checked once a second (a real notch hides
    /// in the strip a full-screen app leaves, so it never needs this).
    private func updateFrontFullScreen() {
        var on = false
        if model.drawnNotch, !screenAway, let scr = screen, let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            on = fillsScreen(front, scr)
        }
        if on != model.frontFullScreen {
            model.frontFullScreen = on
            if on { model.lifted = false; hoverSince = nil }
        }
    }

    /// Is the app in front full screen on the notch screen *and* playing sound (a video)? Window
    /// sizes and owners are readable without any permission. Only checked while another app plays.
    private func updateFullScreenVideo(_ sources: [OtherAudio.Source]) {
        var on = false
        if !sources.isEmpty, let scr = screen, let front = NSWorkspace.shared.frontmostApplication,
           let frontPath = front.bundleURL?.path {
            let playing = sources.contains { src in
                let p = NSRunningApplication(processIdentifier: src.pid)?.bundleURL?.path ?? ""
                let outer = p.range(of: ".app/").map { String(p[..<$0.lowerBound]) + ".app" } ?? p
                return outer == frontPath || (src.bundle.hasPrefix("com.apple.WebKit") && front.bundleIdentifier == "com.apple.Safari")
            }
            if playing { on = fillsScreen(front, scr) }
        }
        if on != model.videoFullScreen {
            model.videoFullScreen = on
            if on { model.lifted = false; hoverSince = nil }
        }
    }

    /// Live Music Bars off: nothing is listened to, but Spotify/Music say where the song is — the
    /// bars wind down in the last 2.5 s of a song and start again as soon as the next one begins
    /// (checked twice a second, so within half a second).
    private func updateResting() {
        if !liveBars, model.showMusic, let np = model.nowPlaying, np.isPlaying, np.duration > 0 {
            let pos = np.livePosition(at: Date())
            // Silent on purpose too: the Mac muted / at 0, or the player's own volume at 0.
            restTick += 1
            if restTick % 6 == 0 { media.playerVolume(app: np.app) { [weak self] v in self?.playerMuted = (v ?? 100) == 0 } }
            let macAtZero = outputIsSilent()
            WaveformDriver.shared.setSilent(macAtZero)
            let silent = macAtZero || playerMuted
            // Near the end by our count? Confirm with the player first (you may have skipped around
            // inside Spotify, which it doesn't announce) — once every 2 s at most, only near the end.
            if np.duration - pos < 4, Date().timeIntervalSince(lastEndCheck) > 2 {
                lastEndCheck = Date(); refreshMusic()
            }
            WaveformDriver.shared.setResting(silent || (np.duration - pos < 2.5 && pos > 1))
        } else if WaveformDriver.shared.resting {
            WaveformDriver.shared.setResting(false)
        }
    }

    /// Jump to a point in the song (0…1), from the open island's progress bar.
    private func seek(to f: Double) {
        guard var np = model.nowPlaying, np.duration > 0 else { return }
        let seconds = (min(max(f, 0), 1) * np.duration * 10).rounded() / 10
        media.command("set player position to \(seconds)", app: np.app)
        np.position = seconds; np.fetchedAt = Date()        // show it at once
        model.nowPlaying = np
        model.now = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.refreshMusic() }
    }

    /// Brings the music app that's playing (Spotify, Apple Music, Tunes, or Brave on the YouTube Music tab) to the front.
    private func openPlayer() {
        guard let app = model.nowPlaying?.app else { return }
        if app == MusicPlayers.youTubeMusic { BraveLink.shared.send("focus") }
        let id = MusicPlayers.bundle(app)
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
        closeAfterClick()
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    private func stopLoudnessProbes() {
        loudnessProbes.values.forEach { $0.stop() }
        loudnessProbes.removeAll()
    }

    // MARK: Clear History (🗑 beside 📋, and Settings)

    private func clearClips() {
        model.clips.forEach { clipWatcher.clearIfCurrent($0) }
        model.clips = []
    }

    private var clearAskedAt = Date.distantPast
    /// 🗑 on the clipboard page: the first click asks (it turns red for 3 s), the second clears, as
    /// Clear History does. One stray click beside 📋 never loses the list.
    private func clearClipsButton() {
        holdOpenUntil = max(holdOpenUntil, Date().addingTimeInterval(0.3))   // the list shrinking isn't the pointer leaving
        if model.confirmClear {
            // A double-click isn't two choices: the second click counts only once the red has shown a moment.
            guard Date().timeIntervalSince(clearAskedAt) > 0.4 else { return }
            model.confirmClear = false
            clearClips()
            return
        }
        model.confirmClear = true
        let asked = Date(); clearAskedAt = asked
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.clearAskedAt == asked else { return }
            self.model.confirmClear = false
        }
    }

    /// Off now and at future logins; ./enable.sh turns it back on.
    private func turnOff() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = ["disable", "gui/\(getuid())/local.island.notch"]
        try? p.run()
        p.waitUntilExit()
        // Unload the service too, so KeepAlive doesn't bring it back.
        let b = Process()
        b.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        b.arguments = ["bootout", "gui/\(getuid())/local.island.notch"]
        try? b.run()
        b.waitUntilExit()
        exit(0)
    }

    // MARK: Away (screen saver / locked / display asleep)

    private var awayReasons: Set<Int> = []        // 0 screen saver, 1 locked, 2 display asleep, 3 mirrored, 9 test hook

    /// Settings: Hide while mirrored. A mirror shows the Mac's own picture, so the island can only
    /// stay off the iPad or TV by going from the Mac too; it comes back when the mirroring ends.
    private var fakeMirror = false                // test hook "mirror:on"
    private var mirrorPeek = false                // shown for ⌥V's list while mirrored, until it closes
    private func updateMirrorHide() {
        let mirrored = fakeMirror || links.contains { $0.mirroring }
        setAway(3, mirrored && UserDefaults.standard.bool(forKey: "hideWhenMirrored") && !mirrorPeek)
    }
    private var screenAway: Bool { !awayReasons.isEmpty }
    /// Away for real (screen saver, locked, asleep), not just hidden while mirrored: you're still using the Mac.
    private var userAway: Bool { !awayReasons.subtracting([3]).isEmpty }

    private var lockedAt = Date.distantPast       // when macOS last said the screen locked

    /// macOS doesn't always announce the end (a screen saver that quits or crashes, a missed
    /// unlock): while "away", check once a second whether it's really still so.
    private func recheckAway() {
        guard screenAway else { return }
        if awayReasons.contains(0),
           NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.ScreenSaver.Engine").isEmpty,
           !NSWorkspace.shared.runningApplications.contains(where: { $0.localizedName == "ScreenSaverEngine" }) {
            setAway(0, false)
        }
        // macOS sets the session's "locked" flag up to a second after it says the screen locked: checked
        // straight away, the flag still said unlocked and the island came back over the lock screen.
        if awayReasons.contains(1), Date().timeIntervalSince(lockedAt) > 5 {
            let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
            if (session["CGSSessionScreenIsLocked"] as? Bool) != true { setAway(1, false) }
        }
    }

    private func setAway(_ reason: Int, _ on: Bool) {
        let was = screenAway
        if on { awayReasons.insert(reason) } else { awayReasons.remove(reason) }
        guard was != screenAway else { return }
        if screenAway { closeForAway() }
        if screenAway {
            // Fade out, then stop every animation in the island (bars, glint, ring): nobody sees them,
            // but each frame would still cost WindowServer as much as a visible one.
            NSAnimationContext.runAnimationGroup({ _ in panel.animator().alphaValue = 0 },
                                                 completionHandler: { [weak self] in
                guard let self, self.screenAway else { return }
                self.freezeAnimations(true)
            })
        } else {
            freezeAnimations(false)
            panel.animator().alphaValue = 1
        }
        if screenAway {
            audioTap.stop()                          // music bars stop listening
            stopLoudnessProbes()                     // video check stops listening
            WaveformDriver.shared.setLive(false)
        } else {
            lastLevelsAt = Date(); silentSince = nil
            updateAudioTap()                         // back: bars listen again if music plays
            refreshMusic()
        }
    }

    /// The lid closed, the screen locked or slept, the screen saver started: the open island closes at once
    /// (no animation: it's fading out, and its clock is about to stop). Coming back, it's closed; a pointer
    /// still resting where the island was only lifts it again once it has moved off and back.
    private func closeForAway() {
        stopClipKeys()                                     // ⌥V's typing ends with the list
        outputMenu?.cancelTracking()                       // an open output menu goes with the island
        var t = Transaction(); t.disablesAnimations = true
        withTransaction(t) {
            if model.expanded { model.expanded = false }
            if model.lifted { model.lifted = false }
        }
        leftSince = nil; hoverSince = nil; hoverNeedsLeave = true
    }

    /// Stops (or restarts) the clock of every animation in the island at once.
    private var frozen = false
    private func freezeAnimations(_ on: Bool) {
        guard on != frozen, let layer = host.layer else { return }
        frozen = on
        if on {
            let t = layer.convertTime(CACurrentMediaTime(), from: nil)
            layer.speed = 0
            layer.timeOffset = t
        } else {
            // Back on the real clock (not shifted by the time away): SwiftUI starts its animations at
            // the real time, and on a shifted clock they waited that long before moving. The looping
            // ones just carry on from a different point, which nobody can tell.
            layer.speed = 1
            layer.timeOffset = 0
        }
    }

    // MARK: Test hook

    private func runTest(_ what: String) {
        let b = model.battery ?? BatteryInfo(percent: 80, charging: true, onAC: true)
        switch what {
        case "expand": expand()
        case "settings": settingsWindow.show()
        case "drawnnotch:on": testDrawnNotch = true; placeOnNotchScreen()
        case "drawnnotch:off": testDrawnNotch = false; placeOnNotchScreen()
        case "reducemotion:on": Motion.override = true
        case "reducemotion:off": Motion.override = false
        case "reducemotion:real": Motion.override = nil
        case "settings:end": settingsWindow.show(); settingsWindow.scrollTo(1)
        case "settings:close": settingsWindow.close()
        case "settings:scrolltest":
            settingsWindow.scrollTest { line in
                try? (line + "\n").write(to: URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Island.noindex/status.txt"),
                                          atomically: true, encoding: .utf8)
            }
        case _ where what.hasPrefix("settings:press:"): _ = settingsWindow.press(String(what.dropFirst(15)))
        case _ where what.hasPrefix("settings:tab:"):
            let line = settingsWindow.pickTab(Int(what.dropFirst(13)) ?? 0) + " windows=\(NSApp.windows.count)\n"
            let url = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Island.noindex/status.txt")
            let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            try? (old + line).write(to: url, atomically: true, encoding: .utf8)
        case "usage":     // each feature's measured cost (as Settings shows it) into status.txt
            let keys = ["island"] + SettingsWindow.measured.sorted()
            let text = keys.map { k in
                let ns = Usage.snapshot()[k] ?? 0
                return "\(k) total=\(String(format: "%.3f", Double(ns) / 1e9))s recent=\(usageMeter.recent[k].map { String(format: "%.3f", $0) } ?? "-") avg=\(usageMeter.averages[k].map { String(format: "%.3f", $0) } ?? "-") | \(usageLine(k) ?? "")"
            }.joined(separator: "\n") + "\n"
            try? text.write(to: URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Island.noindex/status.txt"),
                            atomically: true, encoding: .utf8)
        case "settings:mid": settingsWindow.show(); settingsWindow.scrollTo(0.6)
        case _ where what.hasPrefix("settings:page:"): settingsWindow.show(page: Int(what.dropFirst(14)) ?? 0)   // 0 Music … 4 General, 5 Privacy, 6 Permissions
        case _ where what.hasPrefix("settings:alerts:"): settingsWindow.show(page: 2); settingsWindow.showAlerts(Int(what.dropFirst(16)) ?? 0)
        case _ where what.hasPrefix("settings:general:"): settingsWindow.show(page: 4); settingsWindow.showGeneral(Int(what.dropFirst(17)) ?? 0)
        case _ where what.hasPrefix("setting:"): applySetting(String(what.dropFirst(8)))   // setting:<key>=<value>, as the settings window sends it
        case "freeze": Thread.sleep(forTimeInterval: 25)    // tests the watchdog: Island restarts itself
        case "reporturl":    // writes Island.noindex/report.txt: the Report a problem page's address
            try? ProblemReport.url().absoluteString.write(toFile: NSHomeDirectory() + "/Library/Application Support/Island.noindex/report.txt", atomically: true, encoding: .utf8)
        case "mirror:on": fakeMirror = true; updateMirrorHide()        // as if mirrored to an iPad
        case "mirror:off": fakeMirror = false; updateMirrorHide()
        case "capture:on": capturable = true; hideWindowsFromCapture()   // for test screenshots, until a restart
        case "capture:off": capturable = false; hideWindowsFromCapture()
        case "kbup": changeBacklight(by: 1.0 / 32)       // changes your keyboard backlight
        case "kbdown": changeBacklight(by: -1.0 / 32)
        case "kblevel": showLevel(Notice(symbol: "light.max", tint: islandWhite, title: "Keyboard", subtitle: "",
                                         trailing: "40%", level: 0.4))   // the notice only, the light is left alone
        case "collapse": model.expanded = false; leftSince = nil
        case "clipboard": holdOpenUntil = Date().addingTimeInterval(4); expand(); model.showingClipboard = true
        case _ where what.hasPrefix("cliptype:"):                // cliptype:<text>: typed into ⌥V's list (not into any app)
            for ch in what.dropFirst(9) { _ = typeInClipList(code: -1, text: String(ch)) }
        case _ where what.hasPrefix("testimageclip:"):   // testimageclip:<png path>: a picture in the list (not on the clipboard)
            let path = String(what.dropFirst(14))
            if let data = FileManager.default.contents(atPath: path), let img = NSImage(data: data) {
                model.clips.insert(ClipItem(kind: .image, text: "Image", image: img, data: data, dataType: .png, date: Date()), at: 0)
            }
        case _ where what.hasPrefix("hoverclip:"):       // hoverclip:<n>: as if the pointer rests on row n (its buttons show)
            if let i = Int(what.dropFirst(10)), i < model.clips.count { model.hoverClip = model.clips[i].id }
        case "clipclear": clearClipsButton()                     // as a click on 🗑 (twice clears the list)
        case "clipkey:esc": _ = typeInClipList(code: kVK_Escape, text: nil)
        case "clipkey:delete": _ = typeInClipList(code: kVK_Delete, text: nil)
        case "clipkey:up": _ = typeInClipList(code: kVK_UpArrow, text: nil)
        case "clipkey:down": _ = typeInClipList(code: kVK_DownArrow, text: nil)
        case "charging:watts": show(Notice(symbol: "bolt.fill", tint: .green, title: "Charging", subtitle: "",
                                           trailing: chargingValue(62), trailingTint: .green), for: 3)
        case "charging": show(Notice(symbol: "bolt.fill", tint: .green, title: "Charging", subtitle: "",
                                     trailing: "\(b.percent)%", trailingTint: .green), for: 3)
        case "unplug": show(Notice(symbol: "battery.75percent", tint: islandWhite, title: "On Battery", subtitle: "",
                                   trailing: "\(b.percent)%"), for: 3)
        case "low": show(Notice(symbol: "battery.25percent", tint: .red, title: "Battery",
                                subtitle: "", trailing: "20%", trailingTint: .red, urgent: true), for: 6)
        case "lowpower": lowPowerChanged()
        case _ where what.hasPrefix("hot"):   // hot | hot:critical | hot:none (no app) | hot:<app name> (runs the real rules)
            let arg = what.dropFirst(4)
            toldHotAt = .distantPast; toldHotLevel = .nominal
            thermalChanged(arg == "critical" ? .critical : .serious,
                           fakeApp: arg == "none" ? "" : arg.isEmpty || arg == "critical" ? nil : String(arg))
        case _ where what.hasPrefix("disk:"):   // disk:<GB free>[:<GB total>[:<drive name>]] (runs the real rules); disk:reset
            let f = what.dropFirst(5).split(separator: ":", maxSplits: 2).map(String.init)
            if f.first == "reset" { diskTold = [:]; fakeDisk = nil; fakeDiskUntil = .distantPast; break }
            guard let gb = f.first.flatMap(Double.init) else { break }
            let total = f.count > 1 ? (Double(f[1]) ?? 500) : 500
            let d = f.count > 2 ? (path: "/Volumes/" + f[2], label: f[2], symbol: "externaldrive.fill") : (path: Self.macDisk, label: "Storage", symbol: "internaldrive.fill")
            fakeDisk = (d.path, Int64(gb * 1e9), Int64(total * 1e9)); fakeDiskUntil = Date().addingTimeInterval(30)
            diskChecked(d, (Int64(gb * 1e9), Int64(total * 1e9), false))
        case "headphonesgone": pauseForDisconnect(previous: "Pavan's AirPods Pro")   // runs the real pause
        case "play": mediaCommand("play")
        case "liveoff": UserDefaults.standard.set(false, forKey: "liveBars"); updateAudioTap()
            audioTap.stop(); updateAudioTap()
        case "liveon": UserDefaults.standard.set(true, forKey: "liveBars"); updateAudioTap()
        case "download": model.download = DownloadInfo(name: "macOS-Wallpapers.zip", fraction: 0.42, bytes: 42_000_000, count: 1)
        case "downloadunknown": model.download = DownloadInfo(name: "video.mp4", fraction: nil, bytes: 128_400_000, count: 2)
        case "nodownload": model.download = nil
        case "full": show(Notice(symbol: "battery.100percent.bolt", tint: .green, title: "Charged",
                                 subtitle: "", trailing: "100%", trailingTint: .green), for: 3)
        case "headphones": show(Notice(symbol: "airpodspro", tint: islandWhite, title: "Connected",
                                       subtitle: "Pavan's AirPods Pro", trailing: "80%", trailingTint: .green), for: 4)
        case "close": model.showingClipboard = false
        case "stall":   // simulate a stuck listener: point it at a running but silent process
            audioTap.stop(); audioTap.start(bundleID: "com.apple.PowerChime"); lastTapRestart = .distantPast
        case "claudedone": appAlert(title: "Claude", detail: "Done", symbol: "asterisk", app: "com.anthropic.claudefordesktop.test", iconApp: "com.anthropic.claudefordesktop")
        case "claudeneeds": appAlert(title: "Claude", detail: "Waiting", symbol: "asterisk", app: "com.anthropic.claudefordesktop.test", iconApp: "com.anthropic.claudefordesktop")
        case "drivemount": drives.onMount?("T7", 412_000_000_000, "externaldrive.fill", nil)
        case "recordraw": audioTap.recordRaw()
        case "glidecheck":   // appends to Island.noindex/glide.txt: worked-out bar heights vs drawn
            let line = WaveformDriver.shared.glideCheck() + "\n"
            let url = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Island.noindex/glide.txt")
            if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
            else { try? line.write(to: url, atomically: true, encoding: .utf8) }
        case _ where what.hasPrefix("casecharging"):   // casecharging[:<pct>]: the first device's case put on its charger (open island)
            let pct = Int(what.dropFirst(13)) ?? 45
            if let name = model.devices.first?.name { caseChargingAlert(name: name, percent: pct) }
        case _ where what.hasPrefix("latency:"):   // latency:<ms> fakes the output's delay (as AirPods in call mode) | latency:real
            let v = what.dropFirst(8)
            audioTap.latencyOverride = v == "real" ? nil : Double(v).map { $0 / 1000 }
        case _ where what.hasPrefix("devices:"):   // devices:<name>,<pct>,<kind>;… (kind headphones|mouse|keyboard|…) | devices:none | devices:real
            let arg = String(what.dropFirst(8))
            if arg == "real" { fakeDevicesUntil = .distantPast; devicesReadAt = -.infinity; refreshDevices(); break }
            fakeDevicesUntil = Date().addingTimeInterval(30)
            model.devices = arg == "none" ? [] : arg.split(separator: ";").compactMap { e in
                let f = e.split(separator: ",").map(String.init)
                guard f.count >= 2, let p = Int(f[1]) else { return nil }
                let kind = f.count > 2 ? f[2] : "headphones"
                let symbol = deviceSymbol(kind: kind, name: f[0])
                let c = f.count > 3 ? f[3] : ""              // case level, "c" at the end = charging: "45c"
                let cl = Int(c.replacingOccurrences(of: "c", with: ""))
                return DeviceBattery(name: f[0], symbol: symbol, percent: p, detail: "\(p)%", isAudio: isAudioKind(kind),
                                     caseLevel: cl, caseSymbol: cl == nil ? nil : caseSymbol(symbol), caseCharging: c.hasSuffix("c"))
            }
            model.devices = ringOrder(model.devices)
        case _ where what.hasPrefix("installed:"):   // installed:<app path>: the alert for that app being installed
            announceInstalled(String(what.dropFirst(10)))
        case _ where what.hasPrefix("drivemountat:"):   // drivemountat:<path>: a drive mounted there (real measuring, Time Machine check)
            drives.onMount?("Test", nil, "externaldrive.fill", String(what.dropFirst(13)))
        case _ where what.hasPrefix("drivemount:"):   // drivemount:<name>[|ssd|sd|hdd[|maker]]: what a drive like that shows
            let f = what.dropFirst(11).split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            let kind = f.count > 1 ? (f[1] == "sd" ? "SD Card" : f[1] == "ssd" ? "SSD" : "Drive") : "Drive"
            let maker = f.count > 2 ? knownBrands[f[2].lowercased()] : nil
            // as identity(): a maker the drive reports only for its factory name; none reported → a maker in the name
            let brand = kind == "SD Card" ? brandIn(f[0])
                : maker.map { isFactoryName(f[0], brand: $0, model: f.count > 3 ? f[3] : nil) ? $0 : nil } ?? brandIn(f[0])
            drives.onMount?(deviceLabel(name: f[0], brand: brand, kind: kind),
                            412_000_000_000, kind == "SD Card" ? "sdcard.fill" : "externaldrive.fill", nil)
        case _ where what.hasPrefix("screenname:"):   // screenname:<name>[|maker]: a screen with that name connects
            let f = what.dropFirst(11).split(separator: "|").map(String.init)
            var l = Self.screenLink(name: f.first ?? "", mirroring: false)
            // screenname:<name>|<maker>[|<model>]: a monitor always has its maker's name; an AirPlay TV
            // only while it has its factory name
            if f.count > 1, let b = knownBrands[f[1].lowercased()] {
                if l.symbol == "airplayvideo" { Self.apply(.init(brand: b, kind: "TV", model: f.count > 2 ? f[2] : ""), to: &l) }
                else { l.brand = b }
            }
            announceScreen(l)
        case _ where what.hasPrefix("wifiname:"):     // wifiname:<name>: "Online" with that network name
            show(Notice(symbol: "wifi", tint: .green, title: "Online", subtitle: "",
                        trailing: shortName(String(what.dropFirst(9)), room: wingValueRoom, medium: true),
                        trailingTint: islandWhite, scrollsLong: true), for: 3)
        case "driveeject": drives.onGone?("T7", true)
        case "driveyank": drives.onGone?("T7", false)
        case _ where what.hasPrefix("net:"):     // net:<online 0/1>:<hotspot 0/1>  (runs the real rules)
            let f = what.split(separator: ":").map(String.init)
            if f.count == 3 || f.count == 4 {     // net:1:1:usb — the iPhone's hotspot over its cable
                fakeNetUntil = Date().addingTimeInterval(30)
                let usb = f.count == 4 && f[3] == "usb"
                networkChanged(online: f[1] == "1", hotspot: f[2] == "1",
                               kind: usb ? "iPhone USB" : f[2] == "1" ? "Hotspot" : "Wi-Fi")
                // Afterwards, quietly take the real state back (no notice), so a test never leaves it wrong.
                DispatchQueue.main.asyncAfter(deadline: .now() + 31) { [weak self] in
                    guard let self, Date() > self.fakeNetUntil else { return }
                    let path = self.netMonitor.currentPath
                    self.offlineCheck?.cancel(); self.toldOffline = false
                    self.netOnline = path.status == .satisfied
                    self.netHotspot = self.netOnline == true && path.isExpensive
                        && (path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet))
                }
            }
        case _ where what.hasPrefix("joinwifi:"):   // joinwifi:<name>: as if the Mac joined that network (runs the real rules)
            fakeWifi = String(what.dropFirst(9))
            wifiMaybeChanged(onWifi: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.fakeWifi = nil }
        case _ where what.hasPrefix("joinwifi"):    // joinwifi (no name): back to the real network, quietly
            lastWifi = Self.wifiName()
        case "nowoke": wokeAt = .distantPast
        case _ where what.hasPrefix("backup:"):  // backup:<0-100> running, backup:done finished
            let v = what.dropFirst(7)
            backups.fakeUntil = Date().addingTimeInterval(30)
            backups.apply(v == "done" ? (false, nil) : (true, Double(v).map { $0 / 100 }), fake: true)
            // Afterwards the real state comes back at once (with no Time Machine disk the next check
            // would be 10 minutes away), and a test's backup going away says nothing.
            DispatchQueue.main.asyncAfter(deadline: .now() + 31) { [weak self] in
                guard let self, Date() > self.backups.fakeUntil else { return }
                self.backups.checkNow()
            }
        case _ where what.hasPrefix("power:"):   // power:<percent>:<onAC>:<charging>:<minutesToFull> (runs the real rules)
            let f = what.split(separator: ":").map(String.init)
            if f.count == 5, let pct = Int(f[1]) {
                fakePowerUntil = Date().addingTimeInterval(30)
                powerChanged(BatteryInfo(percent: pct, charging: f[3] == "1", onAC: f[2] == "1",
                                         minutesToFull: Int(f[4]).flatMap { $0 > 0 ? $0 : nil }))
                // Afterwards the real battery comes back with no notice, so a test never ends in a false
                // "Charging" or "Battery" alert.
                DispatchQueue.main.asyncAfter(deadline: .now() + 31) { [weak self] in
                    guard let self, Date() > self.fakePowerUntil, let b = readBattery() else { return }
                    self.lastBattery = b; self.model.battery = b
                    self.pluggedAt = .distantPast; self.notChargingSince = nil
                }
            }
        case "pluggedlongago": pluggedAt = Date().addingTimeInterval(-120); notChargingSince = Date().addingTimeInterval(-90)
        case _ where what.hasPrefix("iconof:"):   // iconof:<app path>: that app's icon in the wings, as Island has it now
            show(Notice(symbol: "app", tint: islandWhite, title: "Icon", subtitle: "", trailing: "Now",
                        leadingIcon: appIcon(atPath: String(what.dropFirst(7)))), for: 3)
        case "refreshicons": AppIcons.shared.refresh()
        case "screenalert":       // what a connecting iPad shows in the wings
            announceScreen(Self.screenLink(name: "Sidecar Display (AirPlay)", mirroring: false))
        case _ where what.hasPrefix("airplay:"):     // airplay:<AirPlay name>: that TV connects (its maker read from the network)
            let name = String(what.dropFirst(8))
            airplayMakers.lookup(name) { [weak self] m in
                var l = Self.screenLink(name: name + " (AirPlay)", mirroring: false)
                if let m { Self.apply(m, to: &l) }
                self?.announceScreen(l)
            }
        case "screenalert:mirror": announceScreen(Self.screenLink(name: "Sidecar Display (AirPlay)", mirroring: true))
        case "screenalert:gone": announceScreenGone(Self.screenLink(name: "Sidecar Display (AirPlay)", mirroring: false))
        case _ where what.hasPrefix("moved:"):   // moved:<Pasted|Dropped>:<bundle id of a running app>, with the newest clip
            let f = what.split(separator: ":", maxSplits: 2).map(String.init)
            if f.count == 3, let app = NSRunningApplication.runningApplications(withBundleIdentifier: f[2]).first {
                show(Self.moved(f[1], model.clips.first, to: app), for: 1.5)
            }
        case "screens":           // the connected screens as the island sees them, into status.txt
            let text = links.map { "\($0.name)|\($0.symbol)|\($0.mode)" }.joined(separator: " ") + " last alert: \(lastScreenAlert)\n"
            try? text.write(to: URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Island.noindex/status.txt"),
                            atomically: true, encoding: .utf8)
        case "status":
            let dl = model.download.map { "download=\($0.name)|app=\($0.appIcon != nil)|tint=\($0.appTint.map { String(format: "%.2f,%.2f,%.2f", $0.redComponent, $0.greenComponent, $0.blueComponent) } ?? "blue") " } ?? ""
            let np = model.nowPlaying
            let posText = np.map { String(format: "pos=%.1f/%.1f ", $0.livePosition(at: Date()), $0.duration) } ?? ""
            let clipCount = "clips=\(model.clips.count) pinned=\(model.clips.filter(\.pinned).count) " +   // counts only, never contents
                "clipKeys=\(clipKeysOn) typed=\(model.clipFilter?.count ?? -1) shown=\(model.shownClips.count) pick=\(model.clipPick) "
            // The island's state and the alert it shows (its label and value; never clipboard contents).
            let shownNotice = model.liveNotice.map { n in
                "\(n.title)|\(n.opensClipboard ? "(copy)" : n.trailing)".replacingOccurrences(of: " ", with: "_") } ?? "-"
            let text = "state=\(model.state) notice=\(shownNotice) " + clipCount + dl + posText + AutoPlayer.shared.statusText + " away=\(awayReasons.sorted().map(String.init).joined(separator: ",")) alpha=\(String(format: "%.2f", panel.alphaValue)) ringTimer=\(ringTimer != nil) ring=\(model.ringName ?? "-") rings=\(SongRingView.alive) frozen=\(frozen) " + "resting=\(WaveformDriver.shared.resting) live=\(WaveformDriver.shared.live) videoFullScreen=\(model.videoFullScreen) ax=\(AXIsProcessTrusted()) hotkey=\(hotKeyStatus) refreshes=\(musicRefreshes) tap=\(audioTap.isRunning) source=\(audioTap.bundleID ?? "-") [\(audioTap.startLog)] wait=\(Int((audioTap.waitNow * 1000).rounded()))ms analyses=\(audioTap.analyses) sent=\(audioTap.sent) delivered=\(audioTap.delivered) dropped=\(audioTap.dropped) partsChecks=\(partsChecks) partsMs=\(String(format: "%.3f", partsChecks == 0 ? 0 : partsTime / Double(partsChecks) * 1000)) callbacks=\(audioTap.callbacks) \(audioTap.lastShape) live=\(WaveformDriver.shared.live) " +
                "levels=\(lastLevels.map { String(format: "%.2f", $0) }.joined(separator: ","))\n"
            let url = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Island.noindex/status.txt")
            try? text.write(to: url, atomically: true, encoding: .utf8)
        case _ where what.hasPrefix("pausedby:"):
            // Preview: ./test.sh pausedby:Spotify (or Music, Tunes, YouTube Music); nothing is really paused
            show(pausedNotice(String(what.dropFirst(9))), for: 4)
        case _ where what.hasPrefix("downloadfrom:"):
            // Preview: ./test.sh "downloadfrom:/Applications/Brave Browser.app"
            let icon = appIcon(atPath: String(what.dropFirst(13)))
            model.download = DownloadInfo(name: "macOS-Wallpapers.zip", fraction: 0.42, bytes: 42_000_000, count: 1,
                                          appIcon: icon, appTint: appColor(for: icon), total: 100_000_000)
        case "undo": undoPause()
        case "downloadfinish": downloads.onFinished?("macOS-Wallpapers.zip"); pendingDownload = .some(nil)
        // Same code the open island's buttons run (for testing without clicking).
        case "tap:playpause": mediaCommand("playpause")
        case "tap:next": mediaCommand("next track")
        case "tap:previous": mediaCommand("previous track")
        case "tap:clipboard": model.showingClipboard.toggle()
        case "key:clipboard": toggleClipboardFromKey()
        case _ where what.hasPrefix("drop:"):     // item 0 dropped and accepted at screen point x,y (top-left based)
            let xy = what.dropFirst(5).split(separator: ",").compactMap { Double($0) }
            if xy.count == 2, !model.clips.isEmpty, let h = NSScreen.screens.first?.frame.height {
                draggedClip = model.clips[0]
                dragEnded(at: NSPoint(x: xy[0], y: h - xy[1]), operation: .copy)
            }
        case _ where what.hasPrefix("copiedfrom:"):    // preview the Copied notice with an app's icon
            let path = String(what.dropFirst(11))
            show(Notice(symbol: "doc.on.clipboard", tint: islandWhite, title: "Copied", subtitle: "",
                        trailing: "apple.com", trailingTint: .gray, trailingIcon: appIcon(atPath: path),
                        opensClipboard: true), for: 0.9)
        case _ where what.hasPrefix("tap:pin"): if let i = Int(what.dropFirst(7)), i < model.clips.count { togglePin(model.clips[i]) }
        case _ where what.hasPrefix("tap:plain"): if let i = Int(what.dropFirst(9)), i < model.clips.count { copyClip(model.clips[i], plain: true) }
        case _ where what.hasPrefix("tap:open"): if let i = Int(what.dropFirst(8)), i < model.clips.count { openClip(model.clips[i]) }
        case "ageshots":     // screenshots' 5 minutes are up (tests the screenshot expiry)
            for i in model.clips.indices where model.clips[i].expires != nil { model.clips[i].expires = Date().addingTimeInterval(-1) }
            forgetOldClips()
        case _ where what.hasPrefix("ageclip"):     // make item N's time run out (tests Forget After, codes)
            if let i = Int(what.dropFirst(7)), i < model.clips.count {
                model.clips[i].date = Date().addingTimeInterval(-clipForget - 60)
                if model.clips[i].expires != nil { model.clips[i].expires = .distantPast }
                forgetOldClips()
            }
        case "tap:notice":        // a click on the closed island, as the tap gesture handles it
            if model.liveNotice?.undoable == true { undoPause() }
            else if model.liveNotice?.opensClipboard == true { openClipboard() }
            else if let app = model.liveNotice?.opensApp { openApp(app) }
            else { expand() }
        case _ where what.hasPrefix("tap:delete"): if let i = Int(what.dropFirst(10)), i < model.clips.count { deleteClip(model.clips[i]) }
        case _ where what.hasPrefix("tap:clip"): if let i = Int(what.dropFirst(8)), i < model.clips.count { copyClip(model.clips[i]) }
        case "tap:openplayer": openPlayer()
        case "resumehint":       // preview the hint
            if let np = model.nowPlaying {
                let icon = playerIcon(np.app)
                show(Notice(symbol: "play.circle.fill", tint: islandWhite, title: "Resume", subtitle: "",
                            trailing: np.app, trailingTint: Color(nsColor: appColor(for: icon)),
                            trailingIcon: icon, undoable: true), for: 6)
            }
        case _ where what.hasPrefix("seek:"): seek(to: Double(what.dropFirst(5)) ?? 0)
        case "outputs":      // what the output button's menu would list, ✓ = current
            let current = defaultOutputID()
            let text = outputDevices().map { ($0.id == current ? "✓ " : "  ") + $0.name + " [" + outputSymbol(name: $0.name, kind: $0.kind) + "]" }
                .joined(separator: "\n") + "\nbutton shows: " + model.outputName + "\n"
            try? text.write(to: URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Island.noindex/status.txt"),
                            atomically: true, encoding: .utf8)
        case "away": setAway(0, true)           // simulate the screen saver starting
        case "lock:on": lockedAt = .distantFuture; setAway(1, true)    // as if locked, until "lock:off" (not rechecked)
        case "lock:off": lockedAt = .distantPast; setAway(1, false)
        case "away:on": setAway(9, true)        // away until "away:off" (not rechecked like the screen saver)
        case "away:off": setAway(9, false)
        case "back": setAway(0, false)          // …and stopping
        case "nomusic": fakeMusicUntil = .distantPast; model.nowPlaying = nil           // preview: as if no music app is running
        case "tabreadings:off": BraveLink.shared.dropReadings = true
        case "tabreadings:on": BraveLink.shared.dropReadings = false
        case "tapstop": audioTap.stop()   // the next tick starts it again, as when a song starts
        case "hold": holdOpenUntil = Date().addingTimeInterval(4); expand()
        case "samplemusic", "samplemusic:playing", "samplemusic:loading":   // preview the player with a sample song (no app needed)
            let playing = what.hasSuffix(":playing") || what.hasSuffix(":loading")   // shown as playing (ring, glint), nothing really plays
            let loading = what.hasSuffix(":loading")      // playing, but its data hasn't come yet (bars rest, time holds)
            fakeMusicUntil = Date().addingTimeInterval(30)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self.model.nowPlaying = NowPlaying(app: "Spotify", title: "Sample Song", artist: "Sample Artist",
                                                   isPlaying: playing, loading: loading, position: 120, duration: 200, fetchedAt: Date(),
                                                   artworkURL: "")
            }
        case _ where what.hasPrefix("artcolor:"):    // artcolor:<r>,<g>,<b> (0–1): the song's colour, as if taken from its artwork
            let c = what.dropFirst(9).split(separator: ",").compactMap { Double($0) }
            if c.count == 3 { model.artColor = NSColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: 1); model.barColors = Array(repeating: model.artColor, count: MusicBars.count) }
        case _ where what.hasPrefix("ringbeat:"):    // ringbeat:<0–1>: the song ring as at that bass level (use with liveoff, or live readings replace it)
            if let v = Float(what.dropFirst(9)) { SongRingView.beat(v) }
        case "recordlevels": recording = []
        case "audioapps":
            let text = OtherAudio.playing().map { src -> String in
                var line = "\(src.bundle) \(OtherAudio.name(of: src))"
                if let p = loudnessProbes[src.id] {
                    line += " recent=\(p.recent.map { String(format: "%.2f", $0) }.joined(separator: ",")) sounding=\(p.sounding) armed=\(p.armed) silentAgo=\(min(999, Int(Date().timeIntervalSince(p.lastSilentAt))))"
                }
                // Why an app isn't measured: kept (music started over it), handled, probe failed/done.
                line += " kept=\(keptApps[src.bundle].map { "\(Int(Date().timeIntervalSince($0)))s" } ?? "no") handled=\(otherAudioHandled.contains(src.id)) failed=\(probeFailed.contains(src.id)) done=\(probeDone.contains(src.id))"
                return line
            }.joined(separator: "\n") + "\n" + "ytMusicPlaying=\(BraveLink.shared.isPlaying) musicPlaying=\(model.nowPlaying?.isPlaying == true) app=\(model.nowPlaying?.app ?? "-")\n"
            let url = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Island.noindex/status.txt")
            try? text.write(to: url, atomically: true, encoding: .utf8)
        case "reset": model.expanded = false
        default: break
        }
    }
}

// ── App start. tests/rules.sh builds everything above this line with its own tests in place of what follows.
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
