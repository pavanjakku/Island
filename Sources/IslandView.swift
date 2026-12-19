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

    /// Draws again once it has its real size: an alert that comes in while the island is still
    /// changing shape gets its first update before it's sized, and nothing else would redraw it.
    final class StripView: NSView {
        var onLayout: (() -> Void)?
        override func layout() { super.layout(); onLayout?() }
        override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); onLayout?() }
    }

    func makeNSView(context: Context) -> NSView {
        let v = StripView()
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
        let c = context.coordinator
        (v as? StripView)?.onLayout = { [weak v] in if let v { configure(v, c) } }
        DispatchQueue.main.async { configure(v, c) }   // after SwiftUI has sized the view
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

