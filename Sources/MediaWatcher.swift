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

