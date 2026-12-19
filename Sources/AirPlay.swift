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

// MARK: - AirPlay TVs' makers (as they announce themselves on the network)

/// Who made an AirPlay TV, from what it announces on the network (Bonjour _airplay._tcp:
/// manufacturer=TCL, model=55QM67K), so its label doesn't depend on the name you gave it.
/// Browsing starts the first time an AirPlay screen connects; macOS asks once for Local Network access.
final class AirPlayMakers {
    struct Maker { var brand: String; var kind: String; var model: String }
    private(set) var known: [String: Maker] = [:]       // AirPlay name → maker
    private var browser: NWBrowser?
    private var waiting: [(name: String, done: (Maker?) -> Void)] = []

    /// The maker of the AirPlay device with this name: at once if known, else as soon as it's heard
    /// (nil after 2 s: no access, or it doesn't say).
    func lookup(_ name: String, done: @escaping (Maker?) -> Void) {
        if let m = known[name] { done(m); return }
        start()
        waiting.append((name, done))
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.answer(name, giveUp: true) }
    }

    private func answer(_ name: String, giveUp: Bool) {
        let m = known[name]
        guard m != nil || giveUp else { return }
        let ready = waiting.filter { $0.name == name }
        waiting.removeAll { $0.name == name }
        ready.forEach { $0.done(m) }
        // Nothing left to look up: stop listening to the network a moment later (it would otherwise
        // listen for good, and macOS logs every device that comes and goes).
        if waiting.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, self.waiting.isEmpty else { return }
                self.browser?.cancel(); self.browser = nil
            }
        }
    }

    private func start() {
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: "_airplay._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in self?.heard(results) }
        b.stateUpdateHandler = { [weak self] state in                // failed: look again next time
            if case .failed = state { self?.browser?.cancel(); self?.browser = nil }
        }
        b.start(queue: .main)
        browser = b
    }

    private func heard(_ results: Set<NWBrowser.Result>) {
        for r in results {
            guard case let .service(name, _, _, _) = r.endpoint, case let .bonjour(txt) = r.metadata else { continue }
            let model = txt.dictionary["model"] ?? ""
            var brand = txt.dictionary["manufacturer"].map(Self.clean)
            var kind = "TV"
            if model.hasPrefix("AppleTV") { brand = "Apple" }
            else if model.hasPrefix("Mac") || model.hasPrefix("iMac") { brand = "Apple"; kind = "Mac" }
            guard let brand, !brand.isEmpty else { continue }
            known[name] = Maker(brand: brand, kind: kind, model: model)
            answer(name, giveUp: false)
        }
    }

    /// "LG Electronics" → "LG", "Samsung Electronics Co., Ltd." → "Samsung"; a maker not on the list as it writes itself.
    static func clean(_ raw: String) -> String {
        var m = raw.trimmingCharacters(in: .whitespaces)
        if let b = knownBrands[m.lowercased()] ?? brandIn(m) { return b }
        for tail in [" Co., Ltd.", " Co.,Ltd.", " Ltd.", " Inc.", " Inc", " Corporation", " Corp.", " Electronics"] where m.hasSuffix(tail) {
            m = String(m.dropLast(tail.count))
        }
        return m
    }
}

