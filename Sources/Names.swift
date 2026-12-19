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

// MARK: - Long names in the wings

/// Room for words in an alert's wings (the 104 pt wing less its edge, icon and gap).
let wingLabelRoom: CGFloat = 66      // left of the camera, after the icon (13 pt regular)
let wingValueRoom: CGFloat = 90      // right of the camera (13 pt medium)

func wingTextWidth(_ s: String, medium: Bool) -> CGFloat {
    let size = NSFont.menuBarFont(ofSize: 0).pointSize
    // The right side draws digits all one width (wingValueFont), so it's measured that way too.
    let font = medium ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium) : NSFont.systemFont(ofSize: size)
    return (s as NSString).size(withAttributes: [.font: font]).width
}

/// A drive, network or screen name that's too long for the wings: only junk that's never part of
/// the real name is taken out (underscores, a Wi-Fi band like "5GHz", a code tacked on with "-" or "_"
/// like "A1B2" or "8472", anything in brackets), then it ends in "…" if it still doesn't fit.
/// It never guesses or drops real words: "TP-Link_5GHz_A1B2" → "TP-Link", "ATT-WIFI-8472" → "ATT-WIFI",
/// "LG UltraFine (2)" → "LG UltraFine". A name that fits is never changed.
func shortName(_ raw: String, room: CGFloat, medium: Bool = false) -> String {
    if wingTextWidth(raw, medium: medium) <= room { return raw }
    // A name that's only numbers ("0001-0002-0003-0004", "2024_12_02"): the numbers are the name, so
    // nothing in it is junk. It stays exactly as it is (and scrolls when long).
    if !raw.contains(where: \.isLetter) { return raw }
    var s = raw
    for (pattern, with) in [(#"\s+[\(\[\{][^\)\]\}]*[\)\]\}]"#, ""),                 // " (2)", " [old]" (not "[LG] …")
                            (#"(?i)[-_\s]+(5\s?GHz|2\.4\s?GHz|5G|2\.4G)(?=$|[-_\s])"#, ""),   // the Wi-Fi band
                            (#"[-_]+(?=[0-9A-Fa-f]*\d)[0-9A-Fa-f]{4,}$"#, ""),       // a code: "_A1B2", "-8472"
                            ("_", " "), (#"\s+"#, " ")] {
        s = s.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
    }
    s = s.trimmingCharacters(in: CharacterSet(charactersIn: " -_"))
    return s.isEmpty ? raw : s            // still too long: the wing ends it in "…"
}

/// Makers as they write their own name, for "brand + what it is" labels ("LaCie SSD", "LG Display").
let knownBrands: [String: String] = [
    "samsung": "Samsung", "sandisk": "SanDisk", "wd": "WD", "seagate": "Seagate", "lacie": "LaCie", "crucial": "Crucial",
    "kingston": "Kingston", "lexar": "Lexar", "transcend": "Transcend", "toshiba": "Toshiba", "pny": "PNY", "sony": "Sony",
    "adata": "ADATA", "sabrent": "Sabrent", "orico": "ORICO", "ugreen": "UGREEN", "netac": "Netac", "teamgroup": "TeamGroup",
    "lg": "LG", "dell": "Dell", "benq": "BenQ", "asus": "ASUS", "acer": "Acer", "hp": "HP", "aoc": "AOC", "msi": "MSI",
    "philips": "Philips", "viewsonic": "ViewSonic", "lenovo": "Lenovo", "eizo": "EIZO", "gigabyte": "Gigabyte",
    "apple": "Apple", "xiaomi": "Xiaomi", "sharp": "Sharp", "vizio": "Vizio", "hisense": "Hisense", "tcl": "TCL",
    "panasonic": "Panasonic", "huawei": "Huawei", "canon": "Canon", "nikon": "Nikon", "fujifilm": "Fujifilm", "gopro": "GoPro",
    "dji": "DJI"]

/// The maker written in a name, only when a word is exactly a known maker ("SanDisk Extreme Pro" → "SanDisk").
func brandIn(_ name: String) -> String? {
    let lower = name.lowercased()
    if lower.contains("western digital") { return "WD" }
    for w in lower.split(whereSeparator: { " _-[]()".contains($0) }) { if let b = knownBrands[String(w)] { return b } }
    return nil
}

/// Whether a name is still the one the maker gave it, so the maker's name and what it is can stand in
/// for it: it has the maker's name or the model in it ("Samsung 7 Series (55)", "[LG] webOS TV OLED55C2",
/// "My Passport" on a "My Passport 25E2"). A name you chose ("Thunderstormers", "Pavan's Living Room")
/// is never replaced by a brand.
func isFactoryName(_ name: String, brand: String, model: String?) -> Bool {
    if brandIn(name) == brand { return true }
    let n = name.lowercased()
    guard let m = model?.trimmingCharacters(in: .whitespaces).lowercased(), m.count >= 3 else { return false }
    if n.contains(m) || m.contains(n) { return true }
    return m.split(whereSeparator: { " _-".contains($0) })
        .contains { $0.count >= 3 && $0.contains(where: \.isNumber) && n.contains($0) }
}

/// A drive's or screen's name for the left wing: as you named it when it fits; else its maker and what
/// it is, read from the device ("LG Display", "LaCie SSD", "Samsung SSD", "TCL TV"), which scrolls when
/// it's wider than the wing; with no known maker, your name (scrolling when long).
func deviceLabel(name: String, brand: String?, kind: String) -> String {
    if wingTextWidth(name, medium: false) <= wingLabelRoom { return name }
    if let brand { return "\(brand) \(kind)" }
    return shortName(name, room: wingLabelRoom)
}

/// Short everyday app names, so they fit beside the icon ("Brave Browser" → "Brave").
func shortAppName(_ n: String) -> String {
    var n = n
    for (long, short) in [("Google Chrome", "Chrome"), ("Microsoft Edge", "Edge"), ("Brave Browser", "Brave"),
                          ("QuickTime Player", "QuickTime"), ("Firefox Developer Edition", "Firefox"),
                          ("System Settings", "Settings"), ("Visual Studio Code", "VS Code")] where n == long {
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

