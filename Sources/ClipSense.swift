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

// MARK: - What a copy is (colours, links, secrets)

enum ClipSense {
    // Colour codes ---------------------------------------------------------------------------

    /// "#FF6A00", "#f60", "#FF6A0080", "rgb(255, 106, 0)", "rgba(…)", "hsl(25, 100%, 50%)", "hsla(…)".
    static func color(_ raw: String) -> NSColor? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count <= 40 else { return nil }
        if let m = match(#"^#([0-9a-fA-F]{3,4}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$"#, t) {
            var hex = m[1]
            if hex.count <= 4 { hex = hex.map { "\($0)\($0)" }.joined() }
            guard let v = UInt64(hex, radix: 16) else { return nil }
            let n = hex.count == 8
            let r = CGFloat((v >> (n ? 24 : 16)) & 0xff) / 255, g = CGFloat((v >> (n ? 16 : 8)) & 0xff) / 255
            let b = CGFloat((v >> (n ? 8 : 0)) & 0xff) / 255, a = n ? CGFloat(v & 0xff) / 255 : 1
            return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
        }
        let sep = #"\s*[,\s]\s*"#, alpha = #"(?:\s*[,/]\s*([\d.]+%?))?"#
        if let m = match(#"^rgba?\(\s*(\d{1,3})"# + sep + #"(\d{1,3})"# + sep + #"(\d{1,3})"# + alpha + #"\s*\)$"#, t.lowercased()),
           let r = Double(m[1]), let g = Double(m[2]), let b = Double(m[3]), r <= 255, g <= 255, b <= 255 {
            return NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: alphaValue(m[4]))
        }
        if let m = match(#"^hsla?\(\s*([\d.]+)(?:deg)?"# + sep + #"([\d.]+)%"# + sep + #"([\d.]+)%"# + alpha + #"\s*\)$"#, t.lowercased()),
           let h = Double(m[1]), let sat = Double(m[2]), let l = Double(m[3]), sat <= 100, l <= 100 {
            let (r, g, b) = hslToRGB(h.truncatingRemainder(dividingBy: 360) / 360, sat / 100, l / 100)
            return NSColor(srgbRed: r, green: g, blue: b, alpha: alphaValue(m[4]))
        }
        return nil
    }

    private static func alphaValue(_ s: String) -> CGFloat {
        guard !s.isEmpty else { return 1 }
        if s.hasSuffix("%") { return CGFloat(min(100, Double(s.dropLast()) ?? 100) / 100) }
        return CGFloat(min(1, Double(s) ?? 1))
    }

    private static func hslToRGB(_ h: Double, _ s: Double, _ l: Double) -> (CGFloat, CGFloat, CGFloat) {
        guard s > 0 else { return (l, l, l) }
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s, p = 2 * l - q
        func f(_ t0: Double) -> Double {
            var t = t0; if t < 0 { t += 1 }; if t > 1 { t -= 1 }
            if t < 1.0 / 6 { return p + (q - p) * 6 * t }
            if t < 0.5 { return q }
            if t < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - t) * 6 }
            return p
        }
        return (f(h + 1.0 / 3), f(h), f(h - 1.0 / 3))
    }

    /// A small rounded square of the colour, with a faint rim so black or very dark colours still show.
    static func swatch(_ c: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 22, height: 22), flipped: false) { r in
            let path = NSBezierPath(roundedRect: r.insetBy(dx: 1.5, dy: 1.5), xRadius: 5, yRadius: 5)
            c.setFill(); path.fill()
            NSColor.white.withAlphaComponent(0.35).setStroke(); path.lineWidth = 1; path.stroke()
            return true
        }
    }

    // Links ----------------------------------------------------------------------------------

    /// The link without tracking junk (utm_…, fbclid, YouTube/Spotify "si", X "s"/"t"…),
    /// or nil if there was nothing to take out. Everything else in the link stays exactly as it was.
    static func cleanLink(_ raw: String) -> String? {
        let _u = Usage.begin("clipCleanLinks"); defer { Usage.end(_u) }
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var c = URLComponents(string: t), let items = c.percentEncodedQueryItems, !items.isEmpty,
              let host = c.host?.lowercased() else { return nil }
        func on(_ sites: [String]) -> Bool { sites.contains { host == $0 || host.hasSuffix("." + $0) } }
        let always: Set<String> = ["fbclid", "gclid", "dclid", "gbraid", "wbraid", "msclkid", "yclid", "twclid",
                                   "ttclid", "igshid", "igsh", "mc_cid", "mc_eid", "_hsenc", "_hsmi", "mkt_tok",
                                   "li_fat_id", "ref_src", "ref_url", "srsltid", "_gl", "oly_anon_id", "oly_enc_id",
                                   "vero_id", "wickedid", "rb_clickid", "s_cid", "trk", "trkcampaign"]
        func tracking(_ name: String) -> Bool {
            let n = name.lowercased()
            if n.hasPrefix("utm_") || always.contains(n) { return true }
            if n == "si", on(["youtube.com", "youtu.be", "spotify.com", "spotify.link"]) { return true }
            if n == "feature", on(["youtube.com", "youtu.be"]) { return true }      // "?feature=shared"
            if n == "s" || n == "t", on(["x.com", "twitter.com"]) { return true }
            if n == "context", on(["spotify.com"]) { return true }
            return false
        }
        let kept = items.filter { !tracking($0.name) }
        guard kept.count < items.count else { return nil }
        c.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        return c.string
    }

    // Secrets --------------------------------------------------------------------------------

    enum Secret { case code, card, iban }

    /// One-time codes ("482913", "482 913"), card numbers (Luhn-checked) and IBANs (checksum-checked).
    static func secret(_ raw: String) -> (Secret, String?)? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count <= 42 else { return nil }
        if match(#"^\d{6,8}$|^\d{3}[ -]\d{3}$"#, t) != nil { return (.code, nil) }
        let digits = t.filter(\.isNumber)
        if t.allSatisfy({ $0.isNumber || $0 == " " || $0 == "-" }), (13...19).contains(digits.count), luhn(digits) {
            return (.card, "Card •••• " + digits.suffix(4))
        }
        let compact = t.replacingOccurrences(of: " ", with: "").uppercased()
        if match(#"^[A-Z]{2}\d{2}[A-Z0-9]{11,30}$"#, compact) != nil, ibanValid(compact) {
            return (.iban, "IBAN " + compact.prefix(2) + " •••• " + compact.suffix(4))
        }
        return nil
    }

    private static func luhn(_ d: String) -> Bool {
        var sum = 0
        for (i, ch) in d.reversed().enumerated() {
            guard var v = ch.wholeNumberValue else { return false }
            if i % 2 == 1 { v *= 2; if v > 9 { v -= 9 } }
            sum += v
        }
        return sum % 10 == 0
    }

    private static func ibanValid(_ s: String) -> Bool {
        let moved = s.dropFirst(4) + s.prefix(4)
        var rem = 0
        for ch in moved {
            guard let v = ch.isNumber ? ch.wholeNumberValue : (ch.isLetter ? Int(ch.asciiValue ?? 0) - 55 : nil) else { return false }
            for d in String(v) { guard let n = d.wholeNumberValue else { return false }; rem = (rem * 10 + n) % 97 }
        }
        return rem == 1
    }

    // ----------------------------------------------------------------------------------------

    private static func match(_ pattern: String, _ s: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
    }

    /// What a row carries when it's dragged out: the text, the link, the files, or the picture
    /// (a saved screenshot drags as its file).
    static func dragWriters(_ c: ClipItem) -> [NSPasteboardWriting] {
        switch c.kind {
        case .text:
            return [c.text as NSString]
        case .link:
            let link = c.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let item = NSPasteboardItem()
            item.setString(link, forType: .string)
            item.setString(link, forType: .URL)
            return [item]
        case .files:
            return c.text.split(separator: "\n").map { URL(fileURLWithPath: String($0)) as NSURL }
        case .image:
            if let f = c.file { return [f as NSURL] }
            guard let d = c.data else { return [] }
            let item = NSPasteboardItem()
            item.setData(d, forType: c.dataType ?? .png)
            return [item]
        }
    }

    /// The badge for copies from your iPhone: a white phone outline on a dark rounded square,
    /// shaped like the app icons the other badges show.
    static let iPhoneBadge: NSImage = NSImage(size: NSSize(width: 48, height: 48), flipped: false) { r in
        let bg = NSBezierPath(roundedRect: r.insetBy(dx: 2, dy: 2), xRadius: 11, yRadius: 11)
        NSColor(white: 0.24, alpha: 1).setFill(); bg.fill()
        let phone = NSBezierPath(roundedRect: NSRect(x: 16, y: 9, width: 16, height: 30), xRadius: 4, yRadius: 4)
        NSColor.white.setStroke(); phone.lineWidth = 2.6; phone.stroke()
        NSColor.white.setFill()
        NSBezierPath(roundedRect: NSRect(x: 21.5, y: 33, width: 5, height: 2), xRadius: 1, yRadius: 1).fill()  // its island
        return true
    }
}

