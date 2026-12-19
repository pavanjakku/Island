// Tests for Island's small fixed rules: time and size text, battery symbols, storage limits, short
// names, app names, makers' names, link cleaning and the secrets the clipboard hides. Each line is
// one example with the answer it must give. Built with Island's Sources (all but main.swift, which starts the app):
//
//   tests/rules.sh
//
// A failure prints what it gave and what it should give; the run ends with a total.
import Cocoa

var passed = 0, failed = 0
func expect<T: Equatable>(_ got: T, _ want: T, _ what: String, line: Int = #line) {
    if got == want { passed += 1 } else { failed += 1; print("FAIL line \(line): \(what): gave \(got), should be \(want)") }
}

// Time on the progress bar.
expect(timeText(0), "0:00", "0 s")
expect(timeText(65), "1:05", "65 s")
expect(timeText(59.6), "1:00", "rounds to the nearest second")
expect(timeText(3725), "1:02:05", "over an hour")
expect(timeText(-5), "0:00", "never negative")

// The battery symbol for a level.
func battery(_ p: Int, charging: Bool = false) -> BatteryInfo {
    BatteryInfo(percent: p, charging: charging, onAC: charging, minutesToFull: nil)
}
expect(batterySymbol(battery(40, charging: true)), "battery.100percent.bolt", "charging")
expect(batterySymbol(battery(90)), "battery.100percent", "90%")
expect(batterySymbol(battery(63)), "battery.75percent", "63%")
expect(batterySymbol(battery(50)), "battery.50percent", "50%")
expect(batterySymbol(battery(13)), "battery.25percent", "13%")
expect(batterySymbol(battery(12)), "battery.0percent", "12%")

// Storage alerts: 10 GB free by default (red at 3 GB), never more than a tenth of a small disk.
UserDefaults.standard.removeObject(forKey: "storageLimit")
expect(storageLimits(500_000_000_000).low, 10_000_000_000, "500 GB disk: low")
expect(storageLimits(500_000_000_000).veryLow, 3_000_000_000, "500 GB disk: very low")
expect(storageLimits(50_000_000_000).low, 5_000_000_000, "50 GB disk: a tenth")
expect(storageLimits(50_000_000_000).veryLow, 1_500_000_000, "50 GB disk: 3%")

// Long names in the wings: only junk is taken off, nothing is guessed; numbers-only names stay.
expect(shortName("Home", room: 1000), "Home", "fits: unchanged")
expect(shortName("Pavan_Home_5G", room: 30), "Pavan Home", "Wi-Fi band and underscores")
expect(shortName("Cafe Guest 5GHz", room: 30), "Cafe Guest", "5GHz")
expect(shortName("Office (2)", room: 30), "Office", "a copy number")
expect(shortName("Router-A1B2", room: 30), "Router", "a code at the end")
expect(shortName("0001-0002-0003-0004", room: 30), "0001-0002-0003-0004", "numbers only: unchanged")
expect(shortName("[LG] webOS TV", room: 30), "[LG] webOS TV", "a maker in brackets at the start stays")

// App names beside the icon.
expect(shortAppName("Google Chrome"), "Chrome", "Chrome")
expect(shortAppName("Brave Browser"), "Brave", "Brave")
expect(shortAppName("Microsoft Word"), "Word", "Microsoft …")
expect(shortAppName("iPhone Mirroring"), "iPhone", "iPhone Mirroring")
expect(shortAppName("Safari"), "Safari", "short: unchanged")
expect(shortAppName("Adobe Photoshop Lightroom Classic"), "Adobe", "first words that fit")

// Makers' names.
expect(brandIn("SanDisk Extreme Pro"), "SanDisk", "a known maker")
expect(brandIn("WD_BLACK P10"), "WD", "underscore")
expect(brandIn("My Passport"), nil, "no maker")
expect(brandIn("Western Digital Elements"), "WD", "Western Digital")
expect(isFactoryName("Samsung 7 Series (55)", brand: "Samsung", model: nil), true, "maker in the name")
expect(isFactoryName("Living Room", brand: "Samsung", model: "QN55Q60"), false, "renamed")

// Clean links: tracking taken off, everything else kept; nothing to clean gives nil.
expect(ClipSense.cleanLink("https://example.com/a?utm_source=x&id=5"), "https://example.com/a?id=5", "utm_")
expect(ClipSense.cleanLink("https://youtu.be/abc?si=XYZ"), "https://youtu.be/abc", "YouTube si")
expect(ClipSense.cleanLink("https://example.com/?si=1"), nil, "si kept elsewhere")
expect(ClipSense.cleanLink("https://x.com/u/status/1?s=20&t=abc"), "https://x.com/u/status/1", "x.com s and t")
expect(ClipSense.cleanLink("https://example.com/a"), nil, "no query")
expect(ClipSense.cleanLink("not a link"), nil, "not a link")

// Secrets the clipboard hides: codes, card numbers (checked), IBANs (checked).
func kind(_ s: String) -> String {
    guard let (k, label) = ClipSense.secret(s) else { return "none" }
    return "\(k)" + (label.map { " " + $0 } ?? "")
}
expect(kind("482913"), "code", "6-digit code")
expect(kind("482 913"), "code", "spaced code")
expect(kind("4111 1111 1111 1111"), "card Card •••• 1111", "valid card")
expect(kind("4111 1111 1111 1112"), "none", "card that fails the check")
expect(kind("GB82 WEST 1234 5698 7654 32"), "iban IBAN GB •••• 5432", "valid IBAN")
expect(kind("GB82 WEST 1234 5698 7654 33"), "none", "IBAN that fails the check")
expect(kind("hello there"), "none", "plain text")

print("\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
