// island-brave-host — the link between the "Island for YouTube Music" Brave extension and Island.
// Brave starts it (native messaging: 4-byte length + JSON on stdin/stdout) and only for that
// extension (allowed_origins in the host manifest build.sh installs). It passes the tab's song to
// Island and Island's buttons to the tab, as notices on this Mac only; nothing is saved or sent out.

import Foundation

let stateNotice = Notification.Name("local.island.ytmusic.state")
let commandNotice = Notification.Name("local.island.ytmusic.command")
let center = DistributedNotificationCenter.default()
let out = FileHandle.standardOutput
let outLock = NSLock()

func post(_ json: String) {
    center.postNotificationName(stateNotice, object: nil, userInfo: ["json": json], deliverImmediately: true)
}

/// One message to Brave.
func write(_ object: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
    var n = UInt32(data.count).littleEndian
    outLock.lock(); defer { outLock.unlock() }
    out.write(Data(bytes: &n, count: 4))
    out.write(data)
}

// Island's buttons → the tab.
center.addObserver(forName: commandNotice, object: nil, queue: .main) { n in
    guard let cmd = n.userInfo?["cmd"] as? String else { return }
    var msg: [String: Any] = ["cmd": cmd]
    if let v = n.userInfo?["value"] as? Double { msg["value"] = v }
    write(msg)
}

// The tab's song → Island. Brave closing the pipe (tab, extension or Brave gone) ends the helper.
Thread.detachNewThread {
    let input = FileHandle.standardInput
    while true {
        let head = input.readData(ofLength: 4)
        guard head.count == 4 else { break }
        let len = Int(head.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian)
        guard len > 0, len < 1_000_000 else { break }
        let body = input.readData(ofLength: len)
        guard body.count == len, let json = String(data: body, encoding: .utf8) else { break }
        DispatchQueue.main.async { post(json) }
    }
    DispatchQueue.main.async {
        // Brave closed the link: it does that when the extension sleeps (a paused tab in the background),
        // so this only says the link went; Island clears the song if nothing more comes.
        post("{\"type\":\"gone\"}")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { exit(0) }
    }
}

RunLoop.main.run()
