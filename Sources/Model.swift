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

