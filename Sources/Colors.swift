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

/// The music bars' colours, as macOS's Now Playing bars take them (learned from 36 different artworks,
/// Now Playing's bars measured on screen). In OKLab (lightness + colour): each bar's colour is 80% the
/// whole artwork's average and 20% its own slice of it, left to right, at full strength; its lightness
/// is the artwork's own, a touch lighter, kept between 0.69 and 0.80 so dark art still shows, and dark
/// art gets more colour.
/// Island's bars show on screen lighter and paler than the colour they're given (measured on tall bars:
/// L 0.114 + 0.902×, a ×0.705, b ×0.812), so each colour is set to land on Now Playing's once drawn.
func barsColors(for image: NSImage?) -> [NSColor] {
    let white = Array(repeating: NSColor.white, count: MusicBars.count)
    guard let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return white }
    let n = MusicBars.count
    var px = [UInt8](repeating: 0, count: 4 * n)
    guard let ctx = CGContext(data: &px, width: n, height: 1, bitsPerComponent: 8, bytesPerRow: 4 * n,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return white }
    ctx.interpolationQuality = .medium
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: 1))   // each pixel averages one slice
    let slices = (0..<n).map { k in (0..<3).map { Double(px[4 * k + $0]) / 255 } }
    let whole = (0..<3).map { c in slices.map { $0[c] }.reduce(0, +) / Double(n) }
    let w = OKLab.from(srgb: whole)
    let lightness = min(max(w.0 + 0.03, 0.69), 0.80)
    let boost = 1 + 0.8 * max(0, 0.70 - w.0)     // darker art: more colour, as Now Playing does
    return slices.map { sl in
        let s = OKLab.from(srgb: sl)
        let a = boost * (0.8 * w.1 + 0.2 * s.1), b = boost * (0.8 * w.2 + 0.2 * s.2)
        let c = OKLab.toSRGB(((lightness - 0.114) / 0.902, a / 0.705, b / 0.812))
        return NSColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: 1)
    }
}

/// OKLab, a colour space where lightness and colour are separate and evenly spaced to the eye.
enum OKLab {
    private static func lin(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
    private static func gam(_ x: Double) -> Double { let v = x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055; return min(max(v, 0), 1) }
    static func from(srgb c: [Double]) -> (Double, Double, Double) {
        let r = lin(c[0]), g = lin(c[1]), b = lin(c[2])
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }
    static func toSRGB(_ o: (Double, Double, Double)) -> [CGFloat] {
        let l = pow(o.0 + 0.3963377774 * o.1 + 0.2158037573 * o.2, 3)
        let m = pow(o.0 - 0.1055613458 * o.1 - 0.0638541728 * o.2, 3)
        let s = pow(o.0 - 0.0894841775 * o.1 - 1.2914855480 * o.2, 3)
        return [4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s].map { CGFloat(gam($0)) }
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
func appIcon(atPath path: String) -> NSImage { AppIcons.shared.icon(atPath: path) }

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

/// App icons, kept in memory and thrown away whenever apps change: an app installed, updated or
/// removed in /Applications or ~/Applications, or the icon style switched (Light / Dark / Tinted).
/// Whatever shows an icon then draws the current one, and a newly installed app's icon appears
/// without restarting Island.
final class AppIcons: NSObject {
    static let shared = AppIcons()
    static let changed = Notification.Name("local.island.appIconsChanged")
    private var byPath: [String: NSImage] = [:]
    private var stream: FSEventStreamRef?
    private var pending: DispatchWorkItem?

    /// The icon of the app at `path` (an alias or symlink is followed, so no arrow badge).
    func icon(atPath path: String) -> NSImage {
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        if let i = byPath[real] { return i }
        let i = NSWorkspace.shared.icon(forFile: real)
        byPath[real] = i
        return i
    }

    /// The icon of an installed app, nil while it isn't installed.
    func icon(bundleID: String) -> NSImage? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map { icon(atPath: $0.path) }
    }

    func start() {
        let fm = FileManager.default
        let folders = ["/Applications", fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path]
            .filter { fm.fileExists(atPath: $0) }
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<AppIcons>.fromOpaque(info).takeUnretainedValue().somethingChanged()
        }, &ctx, folders as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0,
           FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            FSEventStreamStart(stream)
        }
        // Icon style (System Settings → Appearance → Icon & widget style) and Light/Dark mode.
        UserDefaults.standard.addObserver(self, forKeyPath: "AppleIconAppearanceTheme", options: [.new], context: nil)
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(somethingChanged),
                                                            name: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil)
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?,
                               context: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async { self.somethingChanged() }
    }

    /// An install or update touches many files at once: wait until it has been quiet for 2 s.
    @objc func somethingChanged() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refresh() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    func refresh() {
        byPath.removeAll()
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }
}

