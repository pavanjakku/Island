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
            guard ahead > 0, changed.contains(where: { appFiles.contains($0) || $0.hasPrefix("Sources/") }) else {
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

