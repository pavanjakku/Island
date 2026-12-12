// island-nowplaying: reads macOS's Now Playing (the player Control Center shows) for Island, and sends
// that player play/pause/next/previous/seek. Built as a small library that Apple's own perl loads
// (`/usr/bin/perl` is allowed to read Now Playing; since macOS 15.4 ordinary apps aren't). Island
// starts it and keeps it running:
//
//   /usr/bin/perl -e '<load this library and call island_np_stream>' <path to this library>
//
// Out (stdout): one JSON line whenever what's playing changes, and every 5 s while something plays:
//   {"bundle", "name", "type" ("audio" | "video" | ""), "title", "artist", "album", "duration",
//    "elapsed", "rate", "art" (an id that changes with the picture), "artData" (base64, only when it changes)}
//   or {"bundle": ""} when nothing is playing.
// In (stdin): one word a line: play, pause, toggle, next, previous, seek <seconds>.
// Nothing is kept or sent anywhere: the lines go to Island only.

import AppKit
import Foundation

private typealias GetInfo = @convention(c) (DispatchQueue, @escaping ([String: Any]?) -> Void) -> Void
private typealias GetPID = @convention(c) (DispatchQueue, @escaping (Int32) -> Void) -> Void
private typealias Register = @convention(c) (DispatchQueue) -> Void
private typealias Send = @convention(c) (UInt32, CFDictionary?) -> Bool
private typealias SetElapsed = @convention(c) (Double) -> Void

private var lastArt = ""
private var lastLine = ""
private let out = FileHandle.standardOutput

private func emit(_ d: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: d), var line = String(data: data, encoding: .utf8) else { return }
    line += "\n"
    out.write(Data(line.utf8))
}

/// The app a process plays for: a WebKit helper (Safari, Tunes) answers for the app showing the page.
private func appBundle(of pid: Int32) -> (bundle: String, name: String) {
    typealias Resp = @convention(c) (pid_t) -> pid_t
    var p = pid
    if let f = dlsym(dlopen(nil, RTLD_NOW), "responsibility_get_pid_responsible_for_pid") {
        let owner = unsafeBitCast(f, to: Resp.self)(pid)
        if owner > 0 { p = owner }
    }
    let app = NSRunningApplication(processIdentifier: p)
    return (app?.bundleIdentifier ?? "", app?.localizedName ?? "")
}

@_cdecl("island_np_stream") public func stream() {
    guard let h = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW),
          let gi = dlsym(h, "MRMediaRemoteGetNowPlayingInfo"),
          let gp = dlsym(h, "MRMediaRemoteGetNowPlayingApplicationPID"),
          let rg = dlsym(h, "MRMediaRemoteRegisterForNowPlayingNotifications"),
          let sc = dlsym(h, "MRMediaRemoteSendCommand"),
          let se = dlsym(h, "MRMediaRemoteSetElapsedTime") else { emit(["error": "MediaRemote unavailable"]); exit(1) }
    let getInfo = unsafeBitCast(gi, to: GetInfo.self)
    let getPID = unsafeBitCast(gp, to: GetPID.self)
    let register = unsafeBitCast(rg, to: Register.self)
    let send = unsafeBitCast(sc, to: Send.self)
    let setElapsed = unsafeBitCast(se, to: SetElapsed.self)
    let q = DispatchQueue.main

    var pending = false
    func look(force: Bool = false) {
        if pending { return }
        pending = true
        // Changes come in bursts (title, then picture, then rate): look once they've settled.
        q.asyncAfter(deadline: .now() + 0.15) {
            pending = false
            getPID(q) { pid in
                getInfo(q) { info in
                    guard pid > 0, let info, let title = info["kMRMediaRemoteNowPlayingInfoTitle"] as? String, !title.isEmpty else {
                        if lastLine != "none" { lastLine = "none"; emit(["bundle": ""]) }
                        return
                    }
                    func v(_ k: String) -> Any? { info["kMRMediaRemoteNowPlayingInfo" + k] }
                    let app = appBundle(of: pid)
                    let strict = (v("StrictMediaType") as? String)?.lowercased() ?? ""
                    let kind = (v("MediaType") as? String) ?? ""
                    let type = strict.contains("video") || kind.hasSuffix("Video") ? "video"
                        : strict.contains("audio") || kind.hasSuffix("Audio") || kind.hasSuffix("Music") ? "audio" : ""
                    var elapsed = (v("ElapsedTime") as? NSNumber)?.doubleValue ?? 0
                    let rate = (v("PlaybackRate") as? NSNumber)?.doubleValue ?? 0
                    if let at = v("Timestamp") as? Date, rate > 0 { elapsed += Date().timeIntervalSince(at) * rate }
                    let artID = (v("ArtworkIdentifier") as? String) ?? (v("ArtworkData") as? Data).map { "\($0.count)" } ?? ""
                    var d: [String: Any] = ["bundle": app.bundle, "name": app.name, "type": type, "title": title,
                                            "artist": v("Artist") as? String ?? "", "album": v("Album") as? String ?? "",
                                            "duration": (v("Duration") as? NSNumber)?.doubleValue ?? 0,
                                            "elapsed": elapsed, "rate": rate, "art": artID]
                    let key = "\(app.bundle)|\(type)|\(title)|\(d["artist"]!)|\(rate)|\(artID)|\(Int(elapsed / 3))"
                    if key == lastLine && !force { return }
                    lastLine = key
                    if artID != lastArt, let data = v("ArtworkData") as? Data, data.count < 4_000_000 {
                        lastArt = artID
                        d["artData"] = data.base64EncodedString()
                    }
                    emit(d)
                }
            }
        }
    }

    register(q)
    for name in ["kMRMediaRemoteNowPlayingInfoDidChangeNotification",
                 "kMRMediaRemoteNowPlayingApplicationDidChangeNotification",
                 "kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification",
                 "kMRMediaRemoteNowPlayingApplicationClientStateDidChange"] {
        NotificationCenter.default.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { _ in look() }
    }
    // A safety look every 5 s (a missed notice), cheap: one question to macOS.
    Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in look() }
    look(force: true)

    // Commands from Island, one a line. Island quitting closes stdin: then this ends too.
    Thread.detachNewThread {
        while let line = readLine() {
            let p = line.split(separator: " ")
            guard let cmd = p.first else { continue }
            q.async {
                switch cmd {
                case "play": _ = send(0, nil)
                case "pause": _ = send(1, nil)
                case "toggle": _ = send(2, nil)
                case "next": _ = send(4, nil)
                case "previous": _ = send(5, nil)
                case "seek": if p.count > 1, let s = Double(p[1]) { setElapsed(s) }
                default: break
                }
                look(force: true)
            }
        }
        exit(0)
    }
    RunLoop.main.run()
}
