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

