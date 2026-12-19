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

