// Island — a Dynamic Island for the MacBook notch, modelled on Apple's Mac Dynamic Island
// (MacBook Pro, Oct 2026): home for search, Siri, music and live activities. Built only with Apple frameworks.
//
// Idle      just the black notch; it "lifts" slightly when the pointer is over it
// Compact   wings beside the notch while music plays (artwork + live waveform)
// Notice    drops down for a few seconds (charging, low battery, headphones)
// Expanded  click the island: music controls, search and Siri buttons
// Search    click 🔍 or press ⌥Space: apps, files, quick maths, web
// Right-click the island for its settings.

import Cocoa
import SwiftUI
import IOKit.ps
import CoreAudio
import AudioToolbox
import Accelerate
import Carbon
import Combine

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
    var shuffle: Bool = false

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
    var trailingIcon: NSImage? = nil     // app icon shown just before the trailing text
    var undoable = false                 // clicking it undoes what it reports (resumes the music)
}

struct BatteryInfo: Equatable { var percent: Int; var charging: Bool; var onAC: Bool }

struct SearchResult: Identifiable, Equatable {
    enum Kind { case app, file, calc, web }
    let id = UUID()
    let kind: Kind
    let name: String
    let detail: String
    let icon: NSImage?
    let url: URL?
    static func == (a: SearchResult, b: SearchResult) -> Bool { a.id == b.id }
}

enum IslandState: Equatable { case idle, compact, notice, expanded, search }
enum Activity: Equatable { case custom, download, music }

/// A file downloading in a browser (Chrome/Brave .crdownload, Safari .download, Firefox .part).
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

    @Published var nowPlaying: NowPlaying?
    /// While the progress bar is dragged: the second under the pointer (the elapsed time shows it).
    @Published var scrubSeconds: Int?
    @Published var artwork: NSImage?
    @Published var artColor: NSColor = .white   // tint for the waveform, taken from the artwork
    @Published var outputName = ""              // current sound output (for the output button icon)
    @Published var outputKind: UInt32 = 0
    @Published var notice: Notice?
    @Published var battery: BatteryInfo?
    @Published var download: DownloadInfo?
    @Published var custom: CustomActivity?
    @Published var now = Date()

    @Published var expanded = false
    @Published var lifted = false {        // pointer resting on the island
        didSet { if lifted != oldValue { debugHoverLog(lifted ? "lift" : "drop") } }
    }
    @Published var noticeShown = false     // drives the notice's slide-in
    /// A video is playing full screen: keep to the bare notch (alerts still show).
    @Published var videoFullScreen = false
    @Published var searching = false
    @Published var query = ""
    @Published var results: [SearchResult] = []
    @Published var selected = 0

    // Settings (right-click menu), remembered between launches.
    @Published var showMusic = UserDefaults.standard.object(forKey: "showMusic") as? Bool ?? true

    let wing: CGFloat = 54     // narrow enough to clear the menu bar items beside the notch
    let musicWing: CGFloat = 36   // music needs less: just the artwork and the slim bars

    /// Wing width beside the notch for what's showing (music is slimmer than % readouts).
    var activeWing: CGFloat { primary == .music ? musicWing : wing }
    let noticeWing: CGFloat = 100   // alerts (charging, AirPods…) widen the closed island briefly
    let hoverWing: CGFloat = 108    // pointer resting on the island during music: room for the song name (was 130)

    /// Pointer resting on the closed island while music shows: reveal title and artist.
    var showsSongPeek: Bool { lifted && primary == .music }

    /// Live activities shown beside the notch, most important first. Short-lived ones (your own
    /// activity, a download) take the island while they run; music comes back afterwards.
    var activities: [Activity] {
        if videoFullScreen { return [] }          // watching full screen: no wings beside the notch
        var list: [Activity] = []
        if custom != nil { list.append(.custom) }
        if download != nil { list.append(.download) }
        if showMusic, nowPlaying?.isPlaying == true { list.append(.music) }
        return list
    }
    var primary: Activity? { activities.first }
    /// Rows shown in the open island and in search: an alert, your own activity, a download.
    var activityRowCount: Int { (notice != nil ? 1 : 0) + (custom != nil ? 1 : 0) + (download != nil ? 1 : 0) }

    var state: IslandState {
        if searching { return .search }
        if expanded { return .expanded }
        if notice != nil { return .notice }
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
        case .notice: return CGSize(width: notchWidth + noticeWing * 2, height: notchHeight)
        case .expanded:
            // No music app running (or stopped): no music card, just search and Siri.
            let hasMusic = showMusic && nowPlaying != nil
            let rows = CGFloat(activityRowCount)
            // (+6: the search/Siri row is the menu bar's full height, so its icons line up with it.)
            let musicHeight: CGFloat = hasMusic ? 98 : (rows > 0 ? 12 : 0)   // no music, nothing else: level with the notch
            return CGSize(width: 312, height: notchHeight + musicHeight + rows * 34)   // was 360, then 336
        case .search:
            let rows = CGFloat(min(results.count, 6))
            return CGSize(width: 560, height: notchHeight + 52 + (rows > 0 ? rows * 40 + 10 : 0))
        }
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

// MARK: - Actions the views can trigger

struct IslandActions {
    var playPause: () -> Void
    var toggleShuffle: () -> Void
    var chooseOutput: () -> Void
    var next: () -> Void
    var previous: () -> Void
    var expand: () -> Void
    var openSearch: () -> Void
    var closeSearch: () -> Void
    var openSiri: () -> Void
    var open: (SearchResult) -> Void
    var queryChanged: (String) -> Void
    var moveSelection: (Int) -> Void
    var openSelected: () -> Void
    var undoPause: () -> Void
    var openPlayer: () -> Void
    var seek: (Double) -> Void
}

// MARK: - Views

struct IslandView: View {
    @ObservedObject var m: IslandModel
    let actions: IslandActions

    var body: some View {
        let state = m.state
        let size = m.size(for: state)
        // Closed: the notch's own curve. Open: ~30% of the height, between 14 and 30 pt — the
        // short search & Siri bar gets soft 14 pt corners without turning into a pill.
        // The black island itself (its size and corners) is drawn and animated by Core Animation
        // (IslandShape), with the same spring: SwiftUI only lays the content out once per change
        // instead of on every frame of the spring (that was most of a notice's CPU). The content
        // keeps its own size while it fades, and IslandShape's mask clips it to the island.
        ZStack(alignment: .top) {
            ZStack(alignment: .top) {
                content(state)
                    .frame(width: size.width, height: size.height, alignment: .top)
                    .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .top)))
                    .id(state)
            }
            .animation(springy, value: state)
            .animation(springy, value: m.notice)
            .animation(springy, value: m.lifted)
            .animation(springy, value: m.showsSongPeek)
            .animation(springy, value: m.results.count)
            .frame(width: size.width, height: size.height, alignment: .top)
            .contentShape(Rectangle())
            .onTapGesture {
                if state == .notice, m.notice?.undoable == true { actions.undoPause() }   // "Paused" → play again
                else if [.idle, .compact, .notice].contains(state) { actions.expand() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundColor(.white)
        .preferredColorScheme(.dark)
    }

    @ViewBuilder func content(_ state: IslandState) -> some View {
        switch state {
        case .idle: Color.clear
        case .compact: compact
        // Own identity per notice: a new one replaces the old instead of SwiftUI morphing the text
        // (that morph rendered off-screen and took ~60 MB of graphics memory for a moment).
        case .notice: if let n = m.notice { noticeView(n).id(n.id) }
        case .expanded: expanded
        case .search: search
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
                artworkView(size: 20, corner: 5)
                Marquee(text: p.title, font: .systemFont(ofSize: 12, weight: .semibold), color: .white,
                        width: m.hoverWing - 10 - 20 - 4)
            }
            .frame(width: m.hoverWing - 10, alignment: .leading)
            .padding(.leading, 10)
            Spacer(minLength: m.notchWidth)
            HStack(spacing: 7) {
                Marquee(text: p.artist, font: .systemFont(ofSize: 12), color: .gray,
                        width: m.hoverWing - 10 - 20 - 7, alignRight: true, alwaysScroll: true, speed: 20)
                MusicBars(color: m.artColor)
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
    }

    @ViewBuilder func compactLeft(_ a: Activity?) -> some View {
        switch a {
        case .music: artworkView(size: 20, corner: 5)
        case .download:
            ProgressRing(fraction: m.download?.fraction, symbol: "arrow.down", tint: downloadTint,
                         icon: m.download?.appIcon)
        case .custom:
            if let c = m.custom { ProgressRing(fraction: c.fraction, symbol: c.symbol, tint: .cyan) }
        case nil: EmptyView()
        }
    }

    @ViewBuilder func compactRight(_ a: Activity?) -> some View {
        switch a {
        case .music: MusicBars(color: m.artColor)
        case .download:
            // The ring already shows the %, so beside the notch show how much has downloaded.
            if let d = m.download { compactValue(sizeText(d.bytes),
                                                  tint: downloadTint) }
        case .custom:
            if let c = m.custom { compactValue(customValue(c), tint: .cyan) }
        case nil: EmptyView()
        }
    }

    /// Downloads use the browser's colour when known, else blue.
    var downloadTint: Color { m.download?.appTint.map { Color(nsColor: $0) } ?? .blue }

    func compactValue(_ text: String, tint: Color) -> some View {
        Text(text).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundColor(tint)
            .lineLimit(1).minimumScaleFactor(0.7)
    }

    func downloadValue(_ d: DownloadInfo) -> String {
        if let f = d.fraction { return "\(Int((f * 100).rounded()))%" }
        return sizeText(d.bytes)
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
        if let n = m.notice { noticeRow(n).id(n.id) }     // own identity: no text morph (memory)
        if let c = m.custom {
            activityRow(symbol: c.symbol, tint: .cyan, title: c.title, fraction: c.fraction,
                        value: customValue(c), fractionKnown: c.fraction != nil)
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
            Image(systemName: n.symbol).font(.system(size: 14, weight: .semibold)).foregroundColor(n.tint)
                .frame(width: 26, height: 26)
            Text(n.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 6)
            HStack(spacing: 4) {
                Text(n.trailing).font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundColor(n.trailingTint).lineLimit(1)
                if let icon = n.trailingIcon {
                    Image(nsImage: icon).resizable().interpolation(.high).frame(width: 16, height: 16)
                }
            }
        }
        .frame(height: 26)
        .contentShape(Rectangle())
        .onTapGesture { if n.undoable { actions.undoPause() } }
        .transition(.opacity)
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
                Image(systemName: n.symbol).font(.system(size: 13, weight: .semibold)).foregroundColor(n.tint)
                Text(n.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(width: m.noticeWing - 12, alignment: .leading)
            .padding(.leading, 12)
            .offset(x: m.noticeShown ? 0 : -14)
            .opacity(m.noticeShown ? 1 : 0)
            Spacer(minLength: m.notchWidth)
            // Mirrors the left side: text, then the app icon at the outer edge (like the symbol on the
            // left). App icons carry ~10% transparent margin, so 16 pt reads as the 13 pt symbol's size;
            // the negative padding takes that margin back so the edge gaps match.
            HStack(spacing: 4) {
                Text(n.trailing).font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundColor(n.trailingTint).lineLimit(1).minimumScaleFactor(0.8)
                if let icon = n.trailingIcon {
                    Image(nsImage: icon).resizable().interpolation(.high).frame(width: 16, height: 16)
                        .padding(.trailing, -1)
                }
            }
            .frame(width: m.noticeWing - 12, alignment: .trailing)
            .padding(.trailing, 12)
            .offset(x: m.noticeShown ? 0 : 14)
            .opacity(m.noticeShown ? 1 : 0)
        }
        .frame(height: m.notchHeight)
        .animation(.spring(response: 0.45, dampingFraction: 0.82), value: m.noticeShown)
    }

    // MARK: Expanded

    var expanded: some View {
        VStack(spacing: 4) {
            // Top band beside the notch: search on the left, Siri on the right.
            // Every row shares the same left edge (the artwork's) and right edge (the bars').
            // Icon buttons have 5 pt of tap area around the glyph; the -5 puts the glyph on the edge.
            HStack {
                IconButton(symbol: "magnifyingglass", size: 14) { actions.openSearch() }
                    .padding(.leading, -5)
                Spacer()
                SiriButton(size: 14) { actions.openSiri() }      // same size as the menu bar's icons (~14 pt)
                    .padding(.trailing, -5)
            }
            .frame(height: m.notchHeight)                 // centred like the menu bar's own items

            activityRows
            if m.showMusic, m.nowPlaying != nil { music }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, (m.showMusic && m.nowPlaying != nil) || m.download != nil || m.custom != nil || m.notice != nil ? 8 : 0)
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
                    if p.isPlaying { MusicBars(color: m.artColor) }   // live waveform, like iPhone
                }
                // elapsed · bar · total length on one line, bar shorter than the panel.
                HStack(spacing: 10) {
                    // While dragging, the elapsed time follows the pointer (like iPhone).
                    ElapsedLabel(song: p, scrub: m.scrubSeconds).frame(width: 38, height: 14)
                    SongProgress(fraction: p.duration > 0 ? pos / p.duration : 0,
                                 tint: Color(nsColor: m.artColor), playing: p.isPlaying, duration: p.duration,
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
                    .padding(.leading, -7.5)          // the icon's own transparent margin, too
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

    // MARK: Search

    var search: some View {
        VStack(spacing: 6) {
            // Beside the notch, in the menu bar band: the same live activities (or alert) the closed
            // island shows there, at the same spot, so they don't disappear while you search.
            ZStack {
                Color.clear                     // keeps the band's height when nothing is showing
                if let n = m.notice {
                    noticeView(n).id(n.id).frame(width: m.notchWidth + m.noticeWing * 2)
                } else if m.primary != nil {
                    compactActivity.frame(width: m.notchWidth + m.activeWing * 2)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: m.notchHeight)
            .padding(.bottom, -4)
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(.system(size: 17)).foregroundColor(.gray)
                SearchField(text: m.query, actions: actions)
                    .frame(height: 26)
                SiriButton(size: 18) { actions.openSiri() }
            }
            .padding(.horizontal, 18)
            .frame(height: 40)

            if !m.results.isEmpty {
                VStack(spacing: 2) {
                    ForEach(Array(m.results.prefix(6).enumerated()), id: \.element.id) { i, r in
                        resultRow(r, selected: i == m.selected)
                            .contentShape(Rectangle())
                            .onTapGesture { actions.open(r) }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }
            Spacer(minLength: 0)
        }
    }

    func resultRow(_ r: SearchResult, selected: Bool) -> some View {
        HStack(spacing: 10) {
            Group {
                if let icon = r.icon { Image(nsImage: icon).resizable() }
                else {
                    Image(systemName: r.kind == .calc ? "equal.circle.fill" : "globe")
                        .resizable().foregroundColor(r.kind == .calc ? .orange : .blue)
                }
            }
            .frame(width: 24, height: 24)
            Text(r.name).font(.system(size: 14, weight: r.kind == .calc ? .semibold : .regular)).lineLimit(1)
            Spacer(minLength: 8)
            Text(r.detail).font(.system(size: 12)).foregroundColor(.gray).lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(height: 38)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(selected ? 0.14 : 0)))
    }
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

/// Siri-style colourful orb.
struct SiriButton: View {
    let size: CGFloat
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Circle()
                .fill(AngularGradient(colors: [.purple, .pink, .orange, .blue, .purple], center: .center))
                .frame(width: size, height: size)
                .overlay(Circle().fill(Color.black.opacity(0.35)).padding(size * 0.28))
                .frame(width: size + 10, height: size + 10)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressFade())
        .help("Siri")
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

/// Song progress: slim bar with a gradient in the artwork's colour flowing into white. While the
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

final class SongProgressView: NSView {
    private let track = CALayer(), glow = CALayer(), fill = CALayer(), gradient = CAGradientLayer()
    private let sweep = CAGradientLayer(), knob = CALayer()
    private var fraction = 0.0, playing = false, tint = NSColor.white, shown = false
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
            if shown && abs(incoming - fraction) * max(duration, 1) < 3 {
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
        guard playing, songLength > 1, bounds.width > 0 else { return }
        anchorFraction = f; anchorDate = Date(); running = true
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
        gradient.colors = [tint.withAlphaComponent(0.85).cgColor, NSColor(white: 1, alpha: 0.95).cgColor]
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
        gradient.colors = [tint.withAlphaComponent(0.85).cgColor, NSColor(white: 1, alpha: 0.95).cgColor]
        sweep.frame = CGRect(x: -36, y: 0, width: 36, height: h)
        knob.bounds = CGRect(x: 0, y: 0, width: 8, height: 8); knob.cornerRadius = 4
        knob.position = CGPoint(x: w, y: b.midY)
        knob.shadowColor = tint.cgColor
    }

    /// The sweep (every 2.4 s across the bar, visible only over the filled part) and the breathing
    /// handle run only while the song plays.
    private func updateMotion() {
        sweep.removeAllAnimations()
        knob.removeAnimation(forKey: "breathe"); knob.removeAnimation(forKey: "halo")
        sweep.opacity = playing ? 1 : 0
        knob.shadowRadius = 2
        guard playing, bounds.width > 0 else { return }
        let move = CABasicAnimation(keyPath: "position.x")
        move.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        move.fromValue = -18; move.toValue = bounds.width + 18
        move.duration = 2.4; move.repeatCount = .infinity
        sweep.add(move, forKey: "sweep")
        let breathe = CABasicAnimation(keyPath: "transform.scale")
        breathe.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        breathe.fromValue = 0.88; breathe.toValue = 1.12
        breathe.duration = 0.98; breathe.autoreverses = true; breathe.repeatCount = .infinity
        breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        knob.add(breathe, forKey: "breathe")
        let halo = CABasicAnimation(keyPath: "shadowRadius")
        halo.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        halo.fromValue = 1.5; halo.toValue = 4.5
        halo.duration = 0.98; halo.autoreverses = true; halo.repeatCount = .infinity
        halo.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        knob.add(halo, forKey: "halo")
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
    var color: NSColor

    // Same proportions as Apple's own Now Playing bars (measured): 5 bars, 1.5 pt wide,
    // 1.5 pt apart, up to 12 pt tall, single light-grey colour, bass on the left.
    static let count = 5
    private static let barWidth: CGFloat = 1.5
    private static let gap: CGFloat = 1.5
    private static let height: CGFloat = 12
    static let appleGrey = NSColor(white: 0.86, alpha: 1)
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
            bar.backgroundColor = color.cgColor          // the artwork's colour, like iPhone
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
        let a = CAKeyframeAnimation(keyPath: "transform.scale.y")
        a.values = patterns[i]
        a.duration = durations[i]
        a.repeatCount = .infinity
        // Each move eases in and out, like a bar bouncing to the beat (not a slow drift).
        a.calculationMode = .linear                                  // recorded readings, played as they came
        a.timeOffset = 0                              // keep the bars in step, as recorded
        a.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        a.isRemovedOnCompletion = false
        return a
    }

    func updateNSView(_ v: NSView, context: Context) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.4)          // fade to the new song's colour
        v.layer?.sublayers?.forEach { $0.backgroundColor = color.cgColor }   // fades to the new song's colour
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
        silent = outputIsSilent()                 // bars just appeared (play pressed): check now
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
    func setSilent(_ on: Bool) {
        guard on != silent else { return }
        silent = on
        allBars.forEach(apply)
    }

    private func apply(_ bars: [CALayer]) {
        for (i, bar) in bars.enumerated() {
            if live {
                bar.removeAnimation(forKey: "wave")
            } else if resting || silent {
                bar.removeAnimation(forKey: "wave")
                CATransaction.begin(); CATransaction.setAnimationDuration(0.5)
                bar.transform = CATransform3DMakeScale(1, 0.2, 1)        // settle to a dot
                CATransaction.commit()
            } else if bar.animation(forKey: "wave") == nil {
                bar.transform = CATransform3DIdentity
                bar.add(MusicBars.idleAnimation(i), forKey: "wave")
            }
        }
    }

    /// Levels 0…1 for each bar, ~30 times a second.
    func show(_ levels: [Float]) {
        guard live else { return }
        let sets = visibleBars
        guard !sets.isEmpty else { return }
        // Glide smoothly from where each bar is now to the new reading, at up to 60 fps. (A plain
        // implicit glide ran at the display's full 120 Hz on ProMotion — costly; no glide looked jerky.)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for bars in sets {
            for (i, bar) in bars.enumerated() where i < levels.count {
                let scale = CGFloat(0.2 + 0.72 * min(max(levels[i], 0), 1))    // like Apple: ~20–92% of full height
                let from = bar.presentation()?.transform ?? bar.transform
                // Under half a pixel of change (12 pt bar): not worth a redraw.
                if abs(from.m22 - scale) < 0.025 { continue }
                let to = CATransform3DMakeScale(1, scale, 1)
                bar.transform = to
                let glide = CABasicAnimation(keyPath: "transform")
                glide.fromValue = NSValue(caTransform3D: from)
                glide.toValue = NSValue(caTransform3D: to)
                glide.duration = 0.07                                         // a little longer than one reading
                glide.timingFunction = CAMediaTimingFunction(name: .easeOut)
                glide.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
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
    var onLevels: (([Float]) -> Void)?

    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "island.audiotap", qos: .userInteractive)
    private(set) var bundleID: String?

    // Analysis state (touched only on `queue`)
    private let n = 1024
    private let log2n: vDSP_Length = 10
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
    private var lastSent = Date.distantPast

    /// Note: while this tap runs, macOS treats Bluetooth headphones as busy, so AirPods don't
    /// switch to another device automatically (you chose live bars over that; use the
    /// "Move to iPhone" banner). ScreenCaptureKit avoided it but was removed: it keeps a screen
    /// capture running.
    var isRunning: Bool { procID != nil }
    // Diagnostics for `./test.sh status`
    private(set) var callbacks = 0
    private(set) var lastShape = ""
    private(set) var startLog = ""

    @discardableResult
    func start(bundleID: String) -> Bool {
        if isRunning && self.bundleID == bundleID { return true }
        stop()
        self.bundleID = bundleID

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
        bundleID = nil
        queue.async {
            self.samples.removeAll()
            self.smoothed = [Float](repeating: 0, count: 5)
            self.averageDB = [Float](repeating: -60, count: 5)
        }
    }

    // MARK: Audio thread

    private func consume(_ input: UnsafePointer<AudioBufferList>) {
        feed(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)))
    }

    /// Mixes any buffer layout (interleaved, or one buffer per channel) down to mono and analyses it.
    private func feed(_ list: UnsafeMutableAudioBufferListPointer) {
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
            samples.removeFirst(n / 2)        // 50% overlap → ~90 analyses/s at 48 kHz
        }
    }

    private func analyze(_ block: [Float]) {
        guard let fft else { return }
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

        // Six bands, low → high, spaced like hearing (bass, low-mid, mid, upper-mid, presence, air).
        let edges: [Double] = [40, 160, 500, 1_500, 4_500, 12_000]   // 5 bands: bass → treble
        let binHz = sampleRate / Double(n)
        var levels = [Float](repeating: 0, count: 5)
        for b in 0..<5 {
            let lo = max(1, Int(edges[b] / binHz)), hi = min(n / 2 - 1, max(lo + 1, Int(edges[b + 1] / binHz)))
            var sum: Float = 0
            vDSP_sve(Array(mags[lo..<hi]), 1, &sum, vDSP_Length(hi - lo))
            let energy = sqrt(sum / Float(hi - lo))
            let db = 20 * log10(energy + 1e-9)
            var level: Float = 0
            if !silent {
                // Loudness on a decibel scale inside a moving 28 dB window under the band's recent
                // peak. (Plain ratios bunched most readings near the bottom, so bars looked lazy.)
                ceilingDB[b] = max(db, ceilingDB[b] - 0.03)          // peak falls ~2.7 dB/s
                averageDB[b] += (db - averageDB[b]) * 0.05           // ~0.2 s average
                level = (db - (ceilingDB[b] - 28)) / 28
                level = min(max(level, 0), 1)
                level = pow(level, 2.0)                             // quiet parts low, hits high
                // Beat kick: a sudden jump above the running average pushes the bar up extra.
                let jump = db - averageDB[b]
                if jump > 5 { level = min(1, level + (jump - 5) / 20) }   // gentler, like Apple's
            }
            // Snappy rise, quick but visible fall.
            smoothed[b] = level > smoothed[b] ? smoothed[b] + (level - smoothed[b]) * 0.75
                                              : smoothed[b] + (level - smoothed[b]) * 0.25
            levels[b] = smoothed[b]
        }

        let now = Date()
        guard now.timeIntervalSince(lastSent) >= 1.0 / 30 else { return }   // UI at ~30 fps (bars glide between)
        lastSent = now
        // Bar order on screen.
        let order = [0, 1, 2, 3, 4]           // like Apple's: bass on the left, treble on the right
        let display = order.map { levels[$0] }
        DispatchQueue.main.async { self.onLevels?(display) }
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
            return (n.takeRetainedValue() as String).hasPrefix(bundlePrefix)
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
func appIcon(atPath path: String) -> NSImage {
    NSWorkspace.shared.icon(forFile: URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
}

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

/// The music app's icon for the player row (cached; it never changes).
private var playerIcons: [String: NSImage] = [:]
func playerIcon(_ app: String) -> NSImage {
    if let i = playerIcons[app] { return i }
    let id = app == "Spotify" ? "com.spotify.client" : "com.apple.Music"
    let icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { appIcon(atPath: $0.path) }
        ?? NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)!
    playerIcons[app] = icon
    return icon
}

/// Short everyday app names, so they fit beside the icon ("Brave Browser" → "Brave").
func shortAppName(_ n: String) -> String {
    var n = n
    for (long, short) in [("Google Chrome", "Chrome"), ("Microsoft Edge", "Edge"), ("Brave Browser", "Brave"),
                          ("QuickTime Player", "QuickTime"), ("Firefox Developer Edition", "Firefox")] where n == long {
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

/// AppKit text field (SwiftUI's focus handling needs macros the command-line SDK lacks).
/// ↑/↓ move the selection, Return opens it, Esc closes search.
struct SearchField: NSViewRepresentable {
    let text: String
    let actions: IslandActions

    func makeNSView(context: Context) -> NSTextField {
        let f = NSTextField()
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = .systemFont(ofSize: 18)
        f.textColor = .white
        f.placeholderAttributedString = NSAttributedString(
            string: "Search apps, files, maths…",
            attributes: [.foregroundColor: NSColor.gray, .font: NSFont.systemFont(ofSize: 18)])
        f.delegate = context.coordinator
        f.identifier = NSUserInterfaceItemIdentifier("islandSearch")
        return f
    }

    func updateNSView(_ f: NSTextField, context: Context) {
        context.coordinator.actions = actions
        if f.stringValue != text { f.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(actions: actions) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var actions: IslandActions
        init(actions: IslandActions) { self.actions = actions }

        func controlTextDidChange(_ n: Notification) {
            guard let f = n.object as? NSTextField else { return }
            actions.queryChanged(f.stringValue)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
            switch sel {
            case #selector(NSResponder.moveUp(_:)): actions.moveSelection(-1); return true
            case #selector(NSResponder.moveDown(_:)): actions.moveSelection(1); return true
            case #selector(NSResponder.insertNewline(_:)): actions.openSelected(); return true
            case #selector(NSResponder.cancelOperation(_:)): actions.closeSearch(); return true
            default: return false
            }
        }
    }
}

// MARK: - Search engine (apps, files via Spotlight, maths, web)

/// Tiny safe calculator: + - * / × ÷ and brackets. (NSExpression crashes on bad input.)
struct Calc {
    private var c: [Character]
    private var i = 0

    static func evaluate(_ s: String) -> Double? {
        var calc = Calc(c: Array(s.filter { !$0.isWhitespace }))
        guard let v = calc.expr(), calc.i == calc.c.count, v.isFinite else { return nil }
        return v
    }
    private init(c: [Character]) { self.c = c }

    private mutating func expr() -> Double? {
        guard var v = term() else { return nil }
        while i < c.count, c[i] == "+" || c[i] == "-" {
            let op = c[i]; i += 1
            guard let r = term() else { return nil }
            v = op == "+" ? v + r : v - r
        }
        return v
    }
    private mutating func term() -> Double? {
        guard var v = factor() else { return nil }
        while i < c.count, "*/x×÷".contains(c[i]) {
            let op = c[i]; i += 1
            guard let r = factor() else { return nil }
            v = (op == "/" || op == "÷") ? v / r : v * r
        }
        return v
    }
    private mutating func factor() -> Double? {
        guard i < c.count else { return nil }
        if c[i] == "-" { i += 1; return factor().map { -$0 } }
        if c[i] == "(" {
            i += 1
            let v = expr()
            guard i < c.count, c[i] == ")" else { return nil }
            i += 1
            return v
        }
        var s = ""
        while i < c.count, c[i].isNumber || c[i] == "." { s.append(c[i]); i += 1 }
        return Double(s)
    }
}

final class SearchEngine {
    /// Characters safe inside a query value: "c++", "a&b", "#tag" must be escaped (.urlQueryAllowed keeps them).
    static let queryValueAllowed = CharacterSet(charactersIn:
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
    private var apps: [(name: String, url: URL)] = []
    private var query: NSMetadataQuery?
    private var observer: NSObjectProtocol?
    private var lastText = ""

    init() { refreshApps() }

    /// Re-reads the Applications folders (called each time search opens, so new apps are found).
    func refreshApps() {
        let fm = FileManager.default
        apps = []
        let dirs = ["/Applications", "/Applications/Utilities", "/System/Applications",
                    "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"]
        var seen = Set<String>()
        for d in dirs {
            for item in (try? fm.contentsOfDirectory(atPath: d)) ?? [] where item.hasSuffix(".app") {
                let name = String(item.dropLast(4))
                if seen.insert(name).inserted { apps.append((name, URL(fileURLWithPath: d).appendingPathComponent(item))) }
            }
        }
    }

    /// Stops a running Spotlight query (search closed).
    func cancel() {
        lastText = ""
        query?.stop(); query = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    /// Results arrive in two steps: instant (maths + apps + web), then files from Spotlight.
    func search(_ text: String, update: @escaping ([SearchResult]) -> Void) {
        lastText = text
        query?.stop()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        let q = text.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { update([]); return }

        var instant: [SearchResult] = []
        if q.contains(where: { $0.isNumber }), q.contains(where: { "+-*/x×÷".contains($0) }),
           let v = Calc.evaluate(q.replacingOccurrences(of: ",", with: "")) {
            let text = v == v.rounded() && abs(v) < 1e15 ? String(Int64(v)) : String(format: "%.6g", v)
            instant.append(SearchResult(kind: .calc, name: "= \(text)", detail: "Return copies", icon: nil, url: nil))
        }
        let lower = q.lowercased()
        let matches = apps.filter { $0.name.lowercased().contains(lower) }
            .sorted { a, b in
                let ap = a.name.lowercased().hasPrefix(lower), bp = b.name.lowercased().hasPrefix(lower)
                return ap != bp ? ap : a.name.count < b.name.count
            }
            .prefix(4)
        instant += matches.map {
            SearchResult(kind: .app, name: $0.name, detail: "Application",
                         icon: appIcon(atPath: $0.url.path), url: $0.url)
        }
        let web = SearchResult(kind: .web, name: "Search the web for “\(q)”", detail: "Web", icon: nil,
                               url: URL(string: "https://www.google.com/search?q=" +
                                        (q.addingPercentEncoding(withAllowedCharacters: Self.queryValueAllowed) ?? q)))
        update(instant + [web])

        // Files and folders (Spotlight index), excluding apps already listed.
        let mq = NSMetadataQuery()
        mq.predicate = NSPredicate(format: "kMDItemDisplayName CONTAINS[cd] %@ AND kMDItemContentType != 'com.apple.application-bundle'", q)
        mq.searchScopes = [NSMetadataQueryUserHomeScope]
        mq.sortDescriptors = [NSSortDescriptor(key: NSMetadataItemFSContentChangeDateKey, ascending: false)]
        observer = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering, object: mq, queue: .main) { [weak self] _ in
            mq.stop()
            guard let self, self.lastText == text else { return }
            var files: [SearchResult] = []
            for i in 0..<min(mq.resultCount, 40) {
                guard files.count < min(4, max(0, 5 - instant.count)), let item = mq.result(at: i) as? NSMetadataItem,
                      let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                      !path.contains("/Library/") else { continue }
                let url = URL(fileURLWithPath: path)
                files.append(SearchResult(kind: .file, name: url.lastPathComponent,
                                          detail: url.deletingLastPathComponent().lastPathComponent,
                                          icon: NSWorkspace.shared.icon(forFile: path), url: url))
            }
            update(instant + files + [web])
        }
        query = mq
        mq.start()
    }
}

// MARK: - Now playing (Spotify / Apple Music via AppleScript)

final class MediaWatcher {
    private let queue = DispatchQueue(label: "island.media")
    private var scripts: [String: NSAppleScript] = [:]
    private var lastArtKey = ""
    /// Spotify artwork arrives separately (downloaded in the background), on the main queue.
    var onArtwork: ((NSImage?) -> Void)?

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
            set sh to \(app == "Spotify" ? "shuffling" : "shuffle enabled")
            return s & "\\n" & (name of t) & "\\n" & (artist of t) & "\\n" & (player position as string) & "\\n" & (d as string) & "\\n" & art & "\\n" & (sh as string)
        end tell
        """
        guard let out = run(src)?.stringValue, out != "stopped" else { return nil }
        let f = out.components(separatedBy: "\n")
        guard f.count >= 6 else { return nil }
        func num(_ s: String) -> Double { Double(s.replacingOccurrences(of: ",", with: ".")) ?? 0 }
        return NowPlaying(app: app, title: f[1], artist: f[2], isPlaying: f[0] == "playing",
                          position: num(f[3]), duration: num(f[4]), fetchedAt: Date(), artworkURL: f[5],
                          shuffle: f.count > 6 && f[6] == "true")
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
                    } else if c.app == "Spotify", let url = URL(string: c.artworkURL) {
                        // Download in the background so play/pause commands never wait on the network.
                        var req = URLRequest(url: url)
                        req.timeoutInterval = 10
                        URLSession.shared.dataTask(with: req) { data, _, _ in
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

    /// The player's own volume (0–100), or nil if it can't be read. Runs on the player queue.
    func playerVolume(app: String, _ done: @escaping (Int?) -> Void) {
        queue.async {
            let v = self.run("tell application \"\(app)\" to sound volume")?.int32Value
            DispatchQueue.main.async { done(v.map(Int.init)) }
        }
    }

    func command(_ verb: String, app: String) {
        queue.async { _ = self.run("tell application \"\(app)\" to \(verb)") }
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

    /// Download progress other apps publish for Finder's progress bar on a downloading file.
    /// Chrome/Brave/Edge report their % this way only (not on the file itself).
    private var published: [Progress] = []
    private var progressToken: Any?

    func start() {
        progressToken = Progress.addSubscriber(forFileURL: folder) { [weak self] p in
            DispatchQueue.main.async { self?.published.append(p) }
            return { [weak self] in DispatchQueue.main.async { self?.published.removeAll { $0 === p } } }
        }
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

    private func scan() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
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
            if names.contains(done) { onFinished?(done) }
            else if old.hasPrefix("Unconfirmed "), let newest = Self.newestFile(in: folder, names: names) {
                onFinished?(newest)                                   // renamed to something else (e.g. "x (1).dat")
            }
            _ = url
        }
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
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        p.arguments = ["-t", url.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        p.waitUntilExit()
        return out.split(separator: "\n").first.flatMap { pid_t($0) }
    }

    private func update() {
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

/// Is this Bluetooth device made by Apple (AirPods, Beats)? macOS shows its own popup for those.
func isAppleBluetooth(named name: String) -> Bool {
    let n = name.lowercased()
    if n.contains("airpods") || n.contains("beats") { return true }
    return bluetoothProps(named: name)?["device_vendorID"] as? String == "0x004C"
}

/// system_profiler's details for a connected Bluetooth device.
func bluetoothProps(named name: String) -> [String: Any]? {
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
            if let props = entry[name] as? [String: Any] { return props }
        }
    }
    return nil
}

/// "L 84%  R 80%" style battery text for a connected Bluetooth device, or nil.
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

func defaultOutputID() -> AudioObjectID {
    var id = AudioObjectID(0)
    _ = audioProperty(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, &id)
    return id
}

func setDefaultOutput(_ id: AudioObjectID) {
    var dev = id
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                          mScope: kAudioObjectPropertyScopeGlobal,
                                          mElement: kAudioObjectPropertyElementMain)
    AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil,
                               UInt32(MemoryLayout<AudioObjectID>.size), &dev)
}

// MARK: - Window that accepts clicks (and keys only while searching) without stealing focus

/// The black island shape, animated by Core Animation with the same spring the content uses
/// (response 0.42, damping 0.78). A twin layer masks the SwiftUI content to the same shape.
final class IslandShape {
    let backgroundView = NSView()
    private let shape = CALayer()
    let mask = CALayer()
    private var current: (CGSize, CGFloat)?

    init() {
        backgroundView.wantsLayer = true
        for l in [shape, mask] {
            l.backgroundColor = NSColor.black.cgColor
            l.anchorPoint = CGPoint(x: 0.5, y: 1)                       // grows down from the top centre
            l.cornerCurve = .continuous
            l.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]   // bottom corners only
        }
        backgroundView.layer?.addSublayer(shape)
    }

    /// Size and corner radius of the island now; animated with the spring unless `animated` is false.
    func set(size: CGSize, radius: CGFloat, in canvas: CGSize, flippedMask: Bool, animated: Bool) {
        if let c = current, c.0 == size, c.1 == radius { return }
        current = (size, radius)
        apply(shape, size: size, radius: radius, top: canvas.height, x: canvas.width / 2, animated: animated)
        // The hosting view is flipped: its top is y = 0, so the mask hangs from there.
        if flippedMask { mask.anchorPoint = CGPoint(x: 0.5, y: 0) }
        apply(mask, size: size, radius: radius, top: flippedMask ? 0 : canvas.height, x: canvas.width / 2, animated: animated)
    }

    private func apply(_ l: CALayer, size: CGSize, radius: CGFloat, top: CGFloat, x: CGFloat, animated: Bool) {
        let fromBounds = (l.presentation() ?? l).bounds
        let fromRadius = (l.presentation() ?? l).cornerRadius
        CATransaction.begin(); CATransaction.setDisableActions(true)
        l.position = CGPoint(x: x, y: top)
        l.bounds = CGRect(origin: .zero, size: size)
        l.cornerRadius = radius
        CATransaction.commit()
        guard animated else { l.removeAllAnimations(); return }
        for (key, from, to) in [("bounds", NSValue(rect: fromBounds), NSValue(rect: CGRect(origin: .zero, size: size))),
                                ("cornerRadius", fromRadius as NSNumber, radius as NSNumber)] as [(String, Any, Any)] {
            let a = CASpringAnimation(keyPath: key)
            a.mass = 1; a.stiffness = 223.8; a.damping = 23.34          // SwiftUI .spring(0.42, 0.78)
            a.fromValue = from; a.toValue = to
            a.duration = a.settlingDuration
            l.add(a, forKey: key)
        }
    }
}

final class IslandPanel: NSPanel {
    var allowsKey = false
    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
}

final class IslandHostingView<V: View>: NSHostingView<V> {
    var onRightClick: ((NSEvent) -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func rightMouseDown(with event: NSEvent) { onRightClick?(event) }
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
    private static let ownMusic = ["com.spotify.client", "com.apple.Music", "local.island"]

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
        return ids.compactMap { id in
            guard let who = identityOf(id), counts(who.bundle) else { return nil }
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
        let i = (n.takeRetainedValue() as String, pid)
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
    private let islandShape = IslandShape()
    private var shapeWatch: AnyCancellable?

    /// Gives the Core Animation island the size and corners of what the island shows now.
    private func syncShape(animated: Bool) {
        let state = model.state
        let size = model.size(for: state)
        let radius: CGFloat = [.idle, .compact, .notice].contains(state) ? 10 : min(30, max(14, size.height * 0.3))
        islandShape.set(size: size, radius: radius, in: canvas, flippedMask: host.isFlipped, animated: animated)
    }
    private var panel: IslandPanel!
    private var host: IslandHostingView<IslandView>!
    private let media = MediaWatcher()
    private let downloads = DownloadWatcher()
    private let audioTap = AudioLevelTap()
    private var silentSince: Date?
    private var lastTapRestart = Date.distantPast
    private var lastLevels: [Float] = []
    private var lastLevelsAt = Date()
    private let searchEngine = SearchEngine()

    private var screen: NSScreen?
    private var notchCenterX: CGFloat = 0
    private let canvas = CGSize(width: 640, height: 420)   // transparent window the island draws in

    private var lastBattery: BatteryInfo?
    private var lastOutput: String?
    private var lastOutputBluetooth = false
    private var lastOutputID = AudioObjectID(0)
    private var userPickedOutputAt = Date.distantPast
    /// Pause music when headphones disconnect, like iPhone (right-click setting).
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
    private var resumeQuietSince: Date?
    private var restTick = 0
    private var playerMuted = false
    private var lastEndCheck = Date.distantPast
    private var otherAudioTick = 0
    private var lastSources: [OtherAudio.Source]?
    private var hotKeyStatus: OSStatus = 0
    /// Live bars listen to the music app's audio; off = idle animation and no audio listening.
    private var liveBars: Bool { UserDefaults.standard.object(forKey: "liveBars") as? Bool ?? true }
    private var leftSince: Date?
    private var hoverSince: Date?
    /// How long the pointer must rest on the island before it reacts (so passing over it doesn't
    /// wake it). Change with: defaults write local.island.notch hoverDelay -float 1.2
    private var hoverDelay: TimeInterval { UserDefaults.standard.object(forKey: "hoverDelay") as? Double ?? 1.0 }
    private var powerSource: CFRunLoopSource?
    private var hotKey: EventHotKeyRef?
    private var previousApp: NSRunningApplication?


    func applicationDidFinishLaunching(_ notification: Notification) {
        let actions = IslandActions(
            playPause: { [weak self] in self?.mediaCommand("playpause") },
            toggleShuffle: { [weak self] in self?.toggleShuffle() },
            chooseOutput: { [weak self] in self?.showOutputMenu() },
            next: { [weak self] in self?.mediaCommand("next track") },
            previous: { [weak self] in self?.mediaCommand("previous track") },
            expand: { [weak self] in self?.expand() },
            openSearch: { [weak self] in self?.openSearch() },
            closeSearch: { [weak self] in self?.closeSearch() },
            openSiri: { [weak self] in self?.openSiri() },
            open: { [weak self] r in self?.open(r) },
            queryChanged: { [weak self] q in self?.runSearch(q) },
            moveSelection: { [weak self] d in self?.moveSelection(d) },
            openSelected: { [weak self] in self?.openSelected() },
            undoPause: { [weak self] in self?.undoPause() },
            openPlayer: { [weak self] in self?.openPlayer() },
            seek: { [weak self] f in self?.seek(to: f) })

        panel = IslandPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Above the menu bar: macOS draws its menu-bar tint at a high level, so lower levels look brown.
        // Highest level: macOS 27 draws its menu-bar tint above even screen-saver-level windows.
        // The window is transparent and click-through except where the island is drawn.
        panel.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.isMovable = false

        host = IslandHostingView(rootView: IslandView(m: model, actions: actions))
        host.onRightClick = { [weak self] e in self?.showSettings(e) }
        // Black island (Core Animation) behind the SwiftUI content, which it also masks.
        let container = NSView(frame: NSRect(origin: .zero, size: canvas))
        container.wantsLayer = true
        islandShape.backgroundView.frame = container.bounds
        islandShape.backgroundView.autoresizingMask = [.width, .height]
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(islandShape.backgroundView)
        container.addSubview(host)
        host.wantsLayer = true
        host.layer?.mask = islandShape.mask
        panel.contentView = container
        shapeWatch = model.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.syncShape(animated: true) }
        }

        placeOnNotchScreen()
        syncShape(animated: false)
        NotificationCenter.default.addObserver(self, selector: #selector(placeOnNotchScreen),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(panelLostFocus),
                                               name: NSWindow.didResignKeyNotification, object: panel)

        // Pointer tracking (cheap polling of the pointer position; needs no permissions).
        let pointer = Timer(timeInterval: 0.06, target: self, selector: #selector(trackPointer), userInfo: nil, repeats: true)
        RunLoop.main.add(pointer, forMode: .common)

        // Clock + timer + music, once a second.
        let tick = Timer(timeInterval: 1, target: self, selector: #selector(everySecond), userInfo: nil, repeats: true)
        let audioTick = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.checkOtherAudio(now: Date())
            self?.updateResting()
        }
        audioTick.tolerance = 0.1
        RunLoop.main.add(audioTick, forMode: .common)
        RunLoop.main.add(tick, forMode: .common)

        startBatteryWatch()
        startDownloadWatch()
        startCustomActivities()
        startLowPowerWatch()
        startHeadphoneWatch()
        audioTap.onLevels = { [weak self] levels in self?.levelsArrived(levels) }
        updateOutputInfo()
        startMusicWatch()
        registerHotKey()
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
                self?.setAway(flag, on)
            }
        }
        let wsnc = NSWorkspace.shared.notificationCenter
        wsnc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.setAway(2, true) }
        wsnc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.setAway(2, false) }

        // Test hook: `./test.sh <state>` (see test.sh).
        dnc.addObserver(forName: Notification.Name("local.island.test"), object: nil, queue: .main) { [weak self] n in
            self?.runTest(n.object as? String ?? "")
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
        let r = NSRect(x: notchCenterX - size.width / 2, y: s.frame.maxY - size.height,
                       width: size.width, height: size.height)
        return r
    }

    // MARK: Pointer: lift on hover, collapse when leaving

    @objc private func trackPointer() {
        guard screen != nil else { return }
        let p = NSEvent.mouseLocation
        let state = model.state

        let inside = islandRect(state).insetBy(dx: -6, dy: -6).contains(p)
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }

        // While open, a click anywhere else closes it at once (only watched while it's open;
        // the click still goes to whatever you clicked).
        if state == .expanded, outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
                self?.clickedOutside()
            }
        } else if state != .expanded, let m = outsideClickMonitor {
            NSEvent.removeMonitor(m); outsideClickMonitor = nil
        }

        switch state {
        case .expanded:
            if inside { leftSince = nil }
            else if leftSince == nil { leftSince = Date() }
            else if !outputMenuOpen, !SongProgressView.dragging, Date() > holdOpenUntil,
                    Date().timeIntervalSince(leftSince!) > 0.5 {
                model.expanded = false; leftSince = nil
            }
        case .idle, .compact:
            // React only after the pointer has rested here a moment; leaving reacts at once.
            if inside {
                if hoverSince == nil { hoverSince = Date(); debugHoverLog("enter") }
                if !model.lifted, !model.videoFullScreen,
                   Date().timeIntervalSince(hoverSince!) >= hoverDelay { model.lifted = true }
            } else {
                if hoverSince != nil { debugHoverLog("leave") }
                hoverSince = nil
                if model.lifted { model.lifted = false }
            }
        case .search:
            // Not in use and the pointer isn't on it: close after 3 s (8 s once something is typed,
            // so there's time to read the results), back to the app you were in.
            let idleLimit = model.query.isEmpty ? searchIdleClose : searchIdleCloseTyped
            if inside { searchActiveAt = Date() }
            else if Date().timeIntervalSince(searchActiveAt) > idleLimit { closeSearch() }
            hoverSince = nil
            if model.lifted { model.lifted = false }
        default:
            hoverSince = nil
            if model.lifted { model.lifted = false }
        }
    }

    private var outsideClickMonitor: Any?

    private func clickedOutside() {
        guard model.state == .expanded, !outputMenuOpen, !SongProgressView.dragging, Date() > holdOpenUntil,
              !islandRect(.expanded).insetBy(dx: -6, dy: -6).contains(NSEvent.mouseLocation) else { return }
        model.expanded = false; leftSince = nil
    }

    private func expand() {
        leftSince = nil          // a stale "pointer left at…" from the last open would close it at once
        model.lifted = false
        model.notice = nil
        model.expanded = true
        refreshMusic()
    }

    // MARK: Search

    private func registerHotKey() {
        // ⌥Space opens search from anywhere (Carbon hot keys need no permissions).
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, ctx in
            guard let ctx else { return noErr }
            let me = Unmanaged<AppDelegate>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.async { me.model.searching ? me.closeSearch() : me.openSearch() }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        let id = EventHotKeyID(signature: OSType(0x49534C44), id: 1)   // 'ISLD'
        hotKeyStatus = RegisterEventHotKey(UInt32(kVK_Space), UInt32(optionKey), id, GetApplicationEventTarget(), 0, &hotKey)
    }

    private func openSearch() {
        guard screen != nil else { return }
        let front = NSWorkspace.shared.frontmostApplication
        if front?.bundleIdentifier != Bundle.main.bundleIdentifier { previousApp = front }
        model.expanded = false
        model.query = ""
        model.results = []
        model.selected = 0
        model.searching = true
        searchActiveAt = Date()
        searchEngine.refreshApps()                  // apps installed since last time
        if searchKeyMonitor == nil {
            // Any key in the search bar counts as use (← →, ⌘A, Shift…), not just ones that change the text.
            searchKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] e in
                self?.searchActiveAt = Date()
                return e
            }
        }
        panel.allowsKey = true
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKey()
        focusSearchField(attempts: 6)
    }

    /// The field appears with the animation, so retry briefly until it exists.
    private func focusSearchField(attempts: Int) {
        if let field = findField(in: host) {
            panel.makeFirstResponder(field)
        } else if attempts > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.focusSearchField(attempts: attempts - 1) }
        }
    }

    private func findField(in view: NSView) -> NSTextField? {
        if let f = view as? NSTextField, f.identifier?.rawValue == "islandSearch" { return f }
        for sub in view.subviews { if let f = findField(in: sub) { return f } }
        return nil
    }

    private func closeSearch(restoreFocus: Bool = true) {
        guard model.searching else { return }
        searchEngine.cancel()                       // stop a Spotlight query still running
        if let searchKeyMonitor { NSEvent.removeMonitor(searchKeyMonitor) }
        searchKeyMonitor = nil                      // key watcher only lives while search is open
        model.searching = false
        model.query = ""
        model.results = []
        panel.allowsKey = false
        panel.resignKey()
        if restoreFocus { previousApp?.activate() }
        previousApp = nil
    }

    @objc private func panelLostFocus() {
        // Clicking anywhere else closes search, like Spotlight.
        if model.searching { closeSearch(restoreFocus: false) }
    }

    private func runSearch(_ q: String) {
        searchActiveAt = Date()                     // typing keeps it open
        model.query = q
        searchEngine.search(q) { [weak self] results in
            guard let self, self.model.query == q else { return }
            self.model.results = results
            self.model.selected = 0
        }
    }

    private func moveSelection(_ delta: Int) {
        let count = min(model.results.count, 6)
        searchActiveAt = Date()
        guard count > 0 else { return }
        model.selected = (model.selected + delta + count) % count
    }

    private func openSelected() {
        guard model.selected < model.results.count else { return }
        open(model.results[model.selected])
    }

    private func open(_ r: SearchResult) {
        switch r.kind {
        case .calc:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(String(r.name.dropFirst(2)), forType: .string)
            closeSearch()
            show(Notice(symbol: "doc.on.doc", tint: .orange, title: "Copied", subtitle: "",
                        trailing: String(r.name.dropFirst(2)), trailingTint: .orange), for: 2)
        case .app:
            closeSearch(restoreFocus: false)
            if let url = r.url { NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
        case .file, .web:
            closeSearch(restoreFocus: false)
            if let url = r.url { NSWorkspace.shared.open(url) }
        }
    }

    // MARK: Siri

    private func openSiri() {
        closeSearch(restoreFocus: false)
        model.expanded = false
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Siri.app"),
                                           configuration: .init())
    }

    // MARK: Every second

    private var ticks = 0

    @objc private func everySecond() {
        ticks += 1
        recheckAway()

        let now = Date()
        // The elapsed time and progress bar tick by themselves (Core Animation), so the island is
        // not redrawn every second; `now` only refreshes occasionally for anything else that reads it.
        if ticks % 30 == 0 { model.now = now }
        // Music normally updates from Spotify/Music's own announcements; poll only as a backup,
        // or every 4 s while the island is open so the progress bar stays exact.
        if (model.expanded && ticks % 4 == 0) || ticks % 30 == 0 { refreshMusic() }
        // Listener couldn't start (player not making sound yet): retry every 3 s while music plays.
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
        for name in ["com.spotify.client.PlaybackStateChanged", "com.apple.Music.playerInfo"] {
            dnc.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                self?.refreshMusic()
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let id = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            if id == "com.spotify.client" || id == "com.apple.Music" { self?.refreshMusic() }
        }
        refreshMusic()
    }

    private var musicRefreshes = 0
    private func refreshMusic() {
        musicRefreshes += 1
        guard model.showMusic else { model.nowPlaying = nil; return }
        if media.onArtwork == nil {
            media.onArtwork = { [weak self] art in
                guard let self else { return }
                self.model.artwork = art
                self.model.artColor = waveformColor(for: art)
            }
        }
        media.poll { [weak self] np, art in
            guard let self else { return }
            if self.model.nowPlaying != np, !Self.sameShown(self.model.nowPlaying, np) { self.model.nowPlaying = np }
            self.updateAudioTap()
            if let art {
                self.model.artwork = art
                self.model.artColor = waveformColor(for: art)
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
        let bundle = np.app == "Spotify" ? "com.spotify.client" : "com.apple.Music"
        if !audioTap.isRunning {                     // fresh start: give it time
            lastLevelsAt = Date(); silentSince = nil; heardMusic = false
            levelCount = 0; macSilent = outputIsSilent()   // first readings already know the Mac is at 0
        }
        WaveformDriver.shared.setSilent(outputIsSilent())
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
        // 0 you hear nothing, so the bars rest too (checked a few times a second, not every reading).
        levelCount += 1
        if levelCount % 8 == 0 { macSilent = outputIsSilent(); WaveformDriver.shared.setSilent(macSilent) }
        if macSilent { WaveformDriver.shared.setLive(true); WaveformDriver.shared.show([0, 0, 0, 0, 0]); return }
        if levels.contains(where: { $0 > 0.02 }) {
            silentSince = nil
            heardMusic = true
            WaveformDriver.shared.setLive(true)
            WaveformDriver.shared.show(levels)
        } else {
            if silentSince == nil { silentSince = Date() }
            let quietFor = Date().timeIntervalSince(silentSince!)
            // Heard music before: this is real silence (song ended, gap between songs, a quiet
            // part) — the bars settle low and still, like iPhone. Never heard anything (e.g. no
            // permission to listen): after 2 s fall back to the idle animation.
            if heardMusic || quietFor <= 2 { WaveformDriver.shared.setLive(true); WaveformDriver.shared.show(levels) }
            else { WaveformDriver.shared.setLive(false) }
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
        audioTap.start(bundleID: np.app == "Spotify" ? "com.spotify.client" : "com.apple.Music")
    }

    private func toggleShuffle() {
        guard let app = model.nowPlaying?.app else { return }
        mediaCommand(app == "Spotify" ? "set shuffling to not shuffling"
                                      : "set shuffle enabled to not shuffle enabled")
    }

    private var outputMenuOpen = false
    /// Test hook "hold": keep the open island open a few seconds without the pointer on it.
    private var holdOpenUntil = Date.distantPast
    /// Last sign of use of the search bar (opened, typed, ↑↓). It closes 3 s after that (8 s when
    /// there's a query) unless the
    /// pointer is resting on it.
    private var searchActiveAt = Date.distantPast
    private let searchIdleClose: TimeInterval = 3
    private let searchIdleCloseTyped: TimeInterval = 8
    private var searchKeyMonitor: Any?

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
        let mouse = host.convert(panel.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        menu.popUp(positioning: nil, at: mouse, in: host)   // returns when the menu closes
        outputMenuOpen = false
        leftSince = nil
    }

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

    private func show(_ n: Notice, for seconds: Double) {
        model.noticeShown = false
        model.notice = n
        // Next frame: the label and value slide in from the island's edges and fade in, like iPhone.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            if self?.model.notice?.id == n.id { self?.model.noticeShown = true }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            if self?.model.notice?.id == n.id { self?.model.notice = nil }
        }
    }

    // MARK: Battery

    // MARK: Downloads

    private func startDownloadWatch() {
        downloads.onChange = { [weak self] d in
            guard let self else { return }
            if self.downloadFinishing { self.pendingDownload = .some(d); return }   // let the ring close first
            if d == nil, let last = self.model.download { self.lastDownload = last; self.lastDownloadGone = Date() }
            if self.model.download != d { self.model.download = d }
        }
        downloads.onFinished = { [weak self] name in
            guard let self else { return }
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
                    self.show(Notice(symbol: "checkmark.circle.fill", tint: .green, title: "Downloaded", subtitle: "",
                                     trailing: name, trailingTint: .white), for: 3)
                }
            } else {
                self.show(Notice(symbol: "checkmark.circle.fill", tint: .green, title: "Downloaded", subtitle: "",
                                 trailing: name, trailingTint: .white), for: 3)
            }
        }
        downloads.start()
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
            case "clear":
                self.customExpiry?.invalidate(); self.customExpiry = nil
                self.model.custom = nil
            case "done":
                self.customExpiry?.invalidate(); self.customExpiry = nil
                self.model.custom = nil
                self.show(Notice(symbol: "checkmark.circle.fill", tint: .green, title: "Done", subtitle: "",
                                 trailing: title, trailingTint: .white), for: 3)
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
        let on = ProcessInfo.processInfo.isLowPowerModeEnabled
        show(Notice(symbol: on ? "battery.25percent" : "battery.100percent", tint: on ? .yellow : .white,
                    title: "Low Power", subtitle: "", trailing: on ? "On" : "Off",
                    trailingTint: on ? .yellow : .gray), for: 3)
    }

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
            // Right after plugging in macOS often still says "not charging", so don't guess.
            show(Notice(symbol: "bolt.fill", tint: .green, title: "Charging", subtitle: "",
                        trailing: "\(b.percent)%", trailingTint: .green), for: 3)
        } else if !b.onAC && old.onAC {
            show(Notice(symbol: batterySymbol(b), tint: .white, title: "On Battery", subtitle: "",
                        trailing: "\(b.percent)%"), for: 3)
        } else if !b.onAC, [20, 10, 5].contains(where: { old.percent > $0 && b.percent <= $0 }) {
            show(Notice(symbol: "battery.25percent", tint: .red, title: "Low Battery",
                        subtitle: "", trailing: "\(b.percent)%", trailingTint: .red), for: 6)
        } else if b.onAC, b.percent >= 100, old.percent < 100 {
            show(Notice(symbol: "battery.100percent.bolt", tint: .green, title: "Charged", subtitle: "",
                        trailing: "100%", trailingTint: .green), for: 3)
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
                var n = Notice(symbol: headphoneSymbol(dev.name), tint: .white, title: "Connected", subtitle: dev.name)
                if let battery {
                    n.trailing = "\(battery.lowest)%"
                    n.trailingTint = battery.lowest <= 20 ? .red : .green
                }
                self.show(n, for: 4)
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

    /// Pauses Spotify/Apple Music when headphones disconnect, like iPhone.
    private func pauseForDisconnect(previous: String) {
        guard pauseOnDisconnect, let np = model.nowPlaying, np.isPlaying else { return }
        media.command("pause", app: np.app)
        show(Notice(symbol: "pause.circle.fill", tint: .white, title: "Paused", subtitle: previous,
                    trailing: "Disconnected", trailingTint: .gray), for: 3)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.refreshMusic() }
    }

    /// Like iPhone: when another app (Stremio, a browser video…) starts playing, pause the music.
    /// Its real loudness is checked, so a notification beep doesn't count: about 2 s of continuous
    /// sound is needed. A video paused (silent) for 3 s or more and played again pauses the music
    /// again, even though browsers and players keep their sound channel open in between. Never
    /// resumes the music by itself; a video that keeps playing while you press play is left alone
    /// until it goes silent.
    private func checkOtherAudio(now: Date) {
        guard pauseForOtherAudio, !screenAway else { stopLoudnessProbes(); return }
        // Asking macOS which apps are making sound costs its sound service a little each time:
        // ask once a second (every other tick); loudness checks still run twice a second.
        otherAudioTick += 1
        if otherAudioTick % 2 == 1 || lastSources == nil { lastSources = OtherAudio.playing() }
        let sources = lastSources ?? []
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
        if let q = resumeQuietSince {
            if musicPlaying || !sources.isEmpty { resumeQuietSince = nil }          // music back, or a video again
            else if now.timeIntervalSince(q) >= 10, let np = model.nowPlaying {
                resumeQuietSince = nil
                let icon = playerIcon(np.app)
                show(Notice(symbol: "play.circle.fill", tint: .white, title: "Resume", subtitle: "",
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
                    if p.quietTicks >= 6 { p.sounding = false; p.armed = true; p.keepMusic = false }   // 3 s of real silence (video paused)
                    // Music just (re)started and this app is silent right now (video paused):
                    // its next sound is a resume, even if that comes within 3 s.
                    if !p.armed, !p.sounding, !p.keepMusic, p.quietTicks >= 1, p.recent.count <= 2 { p.armed = true }
                    if soundNow, !p.sounding {
                        p.sounding = true
                        startedNow = p.armed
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
            show(Notice(symbol: "pause.circle.fill", tint: .white, title: "Paused", subtitle: "",
                        trailing: OtherAudio.name(of: src), trailingTint: Color(nsColor: OtherAudio.color(of: src)),
                        trailingIcon: OtherAudio.icon(of: src), undoable: true), for: 4)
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
            if playing, let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                               kCGNullWindowID) as? [[String: Any]] {
                let full = scr.frame.size
                // The notch screen in window-list coordinates, so a full-screen video on another
                // display doesn't count.
                let displayID = (scr.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
                let notchBounds = displayID.map { CGDisplayBounds($0) }
                on = list.contains { w in
                    guard (w[kCGWindowOwnerPID as String] as? Int32) == front.processIdentifier,
                          (w[kCGWindowLayer as String] as? Int) == 0,
                          let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
                    if let nb = notchBounds,
                       !nb.contains(CGPoint(x: (b["X"] ?? 0) + (b["Width"] ?? 0) / 2, y: (b["Y"] ?? 0) + (b["Height"] ?? 0) / 2)) {
                        return false
                    }
                    // Full screen: as wide as the screen and as tall as it below the notch (or taller).
                    return (b["Width"] ?? 0) >= full.width - 1 && (b["Height"] ?? 0) >= full.height - model.notchHeight - 1
                }
            }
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
        if !liveBars, let np = model.nowPlaying, np.isPlaying, np.duration > 0 {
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

    /// Brings the music app that's playing (Spotify or Apple Music) to the front.
    private func openPlayer() {
        guard let app = model.nowPlaying?.app else { return }
        let id = app == "Spotify" ? "com.spotify.client" : "com.apple.Music"
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return }
        model.expanded = false
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    private func stopLoudnessProbes() {
        loudnessProbes.values.forEach { $0.stop() }
        loudnessProbes.removeAll()
    }

    // MARK: Settings (right-click)

    private func showSettings(_ event: NSEvent) {
        // The options (Live Music Bars, Turn Off) only on the open island — a right-click on the
        // closed island does nothing, so they can't be hit by accident.
        guard model.state == .expanded else { return }
        let menu = NSMenu()
        let live = NSMenuItem(title: "Live Music Bars (listens to the music)", action: #selector(toggleLiveBars),
                              keyEquivalent: "")
        live.state = liveBars ? .on : .off
        let off = NSMenuItem(title: "Turn Off Dynamic Island", action: #selector(turnOff), keyEquivalent: "")
        for item in [live, off] { item.target = self }
        menu.addItem(live)
        menu.addItem(.separator())
        menu.addItem(off)
        outputMenuOpen = true                       // keep the island open while the menu is up
        NSMenu.popUpContextMenu(menu, with: event, for: host)   // returns when the menu closes
        outputMenuOpen = false
        leftSince = nil
    }

    @objc private func toggleLiveBars() {
        UserDefaults.standard.set(!liveBars, forKey: "liveBars")
        updateAudioTap()                      // stops or starts listening straight away
    }

    /// Off now and at future logins; ./enable.sh turns it back on.
    @objc private func turnOff() {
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

    private var awayReasons: Set<Int> = []        // 0 screen saver, 1 locked, 2 display asleep
    private var screenAway: Bool { !awayReasons.isEmpty }

    /// macOS doesn't always announce the end (a screen saver that quits or crashes, a missed
    /// unlock): while "away", check once a second whether it's really still so.
    private func recheckAway() {
        guard screenAway else { return }
        if awayReasons.contains(0),
           NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.ScreenSaver.Engine").isEmpty,
           !NSWorkspace.shared.runningApplications.contains(where: { $0.localizedName == "ScreenSaverEngine" }) {
            setAway(0, false)
        }
        if awayReasons.contains(1) {
            let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
            if (session["CGSSessionScreenIsLocked"] as? Bool) != true { setAway(1, false) }
        }
    }

    private func setAway(_ reason: Int, _ on: Bool) {
        let was = screenAway
        if on { awayReasons.insert(reason) } else { awayReasons.remove(reason) }
        guard was != screenAway else { return }
        panel.animator().alphaValue = screenAway ? 0 : 1
        if screenAway {
            closeSearch(restoreFocus: false)         // don't leave an invisible search catching keys
            audioTap.stop()                          // music bars stop listening
            stopLoudnessProbes()                     // video check stops listening
            WaveformDriver.shared.setLive(false)
        } else {
            lastLevelsAt = Date(); silentSince = nil
            updateAudioTap()                         // back: bars listen again if music plays
            refreshMusic()
        }
    }

    // MARK: Test hook

    private func runTest(_ what: String) {
        let b = model.battery ?? BatteryInfo(percent: 80, charging: true, onAC: true)
        switch what {
        case "expand": expand()
        case "collapse": model.expanded = false; leftSince = nil
        case "search": openSearch()
        case "charging": show(Notice(symbol: "bolt.fill", tint: .green, title: "Charging", subtitle: "",
                                     trailing: "\(b.percent)%", trailingTint: .green), for: 3)
        case "unplug": show(Notice(symbol: "battery.75percent", tint: .white, title: "On Battery", subtitle: "",
                                   trailing: "\(b.percent)%"), for: 3)
        case "low": show(Notice(symbol: "battery.25percent", tint: .red, title: "Low Battery",
                                subtitle: "", trailing: "20%", trailingTint: .red), for: 6)
        case "lowpower": lowPowerChanged()
        case "headphonesgone": pauseForDisconnect(previous: "Pavan's AirPods Pro")   // runs the real pause
        case "play": mediaCommand("play")
        case "liveoff": UserDefaults.standard.set(false, forKey: "liveBars"); updateAudioTap()
        case "liveon": UserDefaults.standard.set(true, forKey: "liveBars"); updateAudioTap()
        case "download": model.download = DownloadInfo(name: "macOS-Wallpapers.zip", fraction: 0.42, bytes: 42_000_000, count: 1)
        case "downloadunknown": model.download = DownloadInfo(name: "video.mp4", fraction: nil, bytes: 128_400_000, count: 2)
        case "nodownload": model.download = nil
        case "full": show(Notice(symbol: "battery.100percent.bolt", tint: .green, title: "Charged",
                                 subtitle: "", trailing: "100%", trailingTint: .green), for: 3)
        case "headphones": show(Notice(symbol: "airpodspro", tint: .white, title: "Connected",
                                       subtitle: "Pavan's AirPods Pro", trailing: "80%", trailingTint: .green), for: 4)
        case "close": closeSearch(restoreFocus: false)
        case "stall":   // simulate a stuck listener: point it at a running but silent process
            audioTap.stop(); audioTap.start(bundleID: "com.apple.PowerChime"); lastTapRestart = .distantPast
        case "status":
            let dl = model.download.map { "download=\($0.name)|app=\($0.appIcon != nil)|tint=\($0.appTint.map { String(format: "%.2f,%.2f,%.2f", $0.redComponent, $0.greenComponent, $0.blueComponent) } ?? "blue") " } ?? ""
            let np = model.nowPlaying
            let posText = np.map { String(format: "pos=%.1f/%.1f ", $0.livePosition(at: Date()), $0.duration) } ?? ""
            let text = dl + posText + "resting=\(WaveformDriver.shared.resting) live=\(WaveformDriver.shared.live) videoFullScreen=\(model.videoFullScreen) hotkey=\(hotKeyStatus) refreshes=\(musicRefreshes) tap=\(audioTap.isRunning) source=\(audioTap.bundleID ?? "-") [\(audioTap.startLog)] callbacks=\(audioTap.callbacks) \(audioTap.lastShape) live=\(WaveformDriver.shared.live) " +
                "levels=\(lastLevels.map { String(format: "%.2f", $0) }.joined(separator: ","))\n"
            let url = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Island.noindex/status.txt")
            try? text.write(to: url, atomically: true, encoding: .utf8)
        case _ where what.hasPrefix("pausedby:"):
            // Preview: ./test.sh pausedby:/Applications/Stremio.app
            let path = String(what.dropFirst(9))
            let name = shortAppName(FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: ""))
            let icon = appIcon(atPath: path)
            show(Notice(symbol: "pause.circle.fill", tint: .white, title: "Paused", subtitle: "", trailing: name,
                        trailingTint: Color(nsColor: appColor(for: icon)), trailingIcon: icon), for: 4)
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
        case "tap:search": openSearch()
        case "tap:openplayer": openPlayer()
        case "resumehint":       // preview the hint
            if let np = model.nowPlaying {
                let icon = playerIcon(np.app)
                show(Notice(symbol: "play.circle.fill", tint: .white, title: "Resume", subtitle: "",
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
        case "back": setAway(0, false)          // …and stopping
        case "nomusic": model.nowPlaying = nil           // preview: as if no music app is running
        case "hold": holdOpenUntil = Date().addingTimeInterval(4); expand()
        case "samplemusic":                              // preview the player with a sample song (no app needed)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self.model.nowPlaying = NowPlaying(app: "Spotify", title: "Sample Song", artist: "Sample Artist",
                                                   isPlaying: false, position: 72, duration: 200, fetchedAt: Date(),
                                                   artworkURL: "")
            }
        case "recordlevels": recording = []
        case "audioapps":
            let text = OtherAudio.playing().map { src -> String in
                var line = "\(src.bundle) \(OtherAudio.name(of: src))"
                if let p = loudnessProbes[src.id] {
                    line += " recent=\(p.recent.map { String(format: "%.2f", $0) }.joined(separator: ",")) sounding=\(p.sounding) armed=\(p.armed) silentAgo=\(min(999, Int(Date().timeIntervalSince(p.lastSilentAt))))"
                }
                return line
            }.joined(separator: "\n") + "\n"
            let url = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Island.noindex/status.txt")
            try? text.write(to: url, atomically: true, encoding: .utf8)
        case "reset": model.expanded = false
            closeSearch(restoreFocus: false)
        default:
            if what.hasPrefix("query:") { runSearch(String(what.dropFirst(6))) }
        }
    }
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
