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

