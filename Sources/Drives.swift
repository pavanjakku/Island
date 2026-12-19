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

// MARK: - Drives (plugged in, ejected; disk images and network shares are left out)

final class DriveWatcher {
    var onMount: ((String, Int64?, String, String?) -> Void)?   // label, free bytes, symbol (an SD card or a drive), mount path
    var onGone: ((String, Bool) -> Void)?              // label, ejected first (safe) or pulled out
    private var names: [String: String] = [:]          // mount path → label, for drives only
    private var symbols: [String: String] = [:]        // mount path → its icon
    /// The drives plugged in now: mount path, label and icon (for the almost-full check).
    var mounted: [(path: String, label: String, symbol: String)] {
        names.map { ($0.key, $0.value, symbols[$0.key] ?? "externaldrive.fill") }
    }
    private var ejecting: [String: Date] = [:]          // mount path → when an eject started

    func start() {
        for url in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        where Self.isDrive(url) {
            let id = Self.identity(url)
            names[url.path] = id.label; symbols[url.path] = id.symbol
        }
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let url = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL, Self.isDrive(url) else { return }
            let id = Self.identity(url)
            self.names[url.path] = id.label; self.symbols[url.path] = id.symbol
            self.onMount?(id.label, nil, id.symbol, url.path)        // its free space: measured by onMount
        }
        nc.addObserver(forName: NSWorkspace.willUnmountNotification, object: nil, queue: .main) { [weak self] n in
            if let url = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL { self?.ejecting[url.path] = Date() }
        }
        nc.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let url = n.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            // An eject counts only if it started just now: one that failed (a file was open) and a
            // pull-out later must still say "Not Ejected". Disk images leave no mark behind either.
            let ejectedAt = self.ejecting.removeValue(forKey: url.path)
            self.symbols[url.path] = nil
            guard let name = self.names.removeValue(forKey: url.path) else { return }
            self.onGone?(name, ejectedAt.map { Date().timeIntervalSince($0) < 30 } ?? false)
        }
    }

    private static func name(_ url: URL) -> String {
        (try? url.resourceValues(forKeys: [.volumeLocalizedNameKey]))?.volumeLocalizedName ?? url.lastPathComponent
    }

    /// The drive's label for the wings and its icon. A long name becomes the maker and what it is,
    /// read from the drive itself ("Samsung" + an SSD), never guessed from the name's other words.
    static func identity(_ url: URL) -> (label: String, symbol: String) {
        let name = Self.name(url)
        var vendor: String?, model: String?, kind = "Drive", symbol = "externaldrive.fill"
        if let session = DASessionCreate(kCFAllocatorDefault),
           let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL),
           let d = DADiskCopyDescription(disk) as? [CFString: Any] {
            if d[kDADiskDescriptionDeviceProtocolKey] as? String == "Secure Digital" {
                kind = "SD Card"; symbol = "sdcard.fill"        // the card's maker isn't known, only the slot's
            } else {
                model = d[kDADiskDescriptionDeviceModelKey] as? String
                vendor = (d[kDADiskDescriptionDeviceVendorKey] as? String)
                    .flatMap { knownBrands[$0.trimmingCharacters(in: .whitespaces).lowercased()] }
                    ?? model.flatMap(brandIn)
                if isSolidState(disk) { kind = "SSD" }
            }
        }
        // The maker's name only while the drive still has the name it came with; one you renamed stays
        // yours (even if it has another maker's name in it: "Apple Photos" on a Samsung drive).
        if let v = vendor {
            return (deviceLabel(name: name, brand: isFactoryName(name, brand: v, model: model) ? v : nil, kind: kind), symbol)
        }
        return (deviceLabel(name: name, brand: brandIn(name), kind: kind), symbol)
    }

    private static func isSolidState(_ disk: DADisk) -> Bool {
        let media = DADiskCopyIOMedia(disk)
        guard media != 0 else { return false }
        defer { IOObjectRelease(media) }
        let c = IORegistryEntrySearchCFProperty(media, kIOServicePlane, "Device Characteristics" as CFString, kCFAllocatorDefault,
                                                IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)) as? [String: Any]
        return c?["Medium Type"] as? String == "Solid State"
    }

    /// A USB/Thunderbolt drive or SD card: on this Mac, browsable, not the Mac's own disk, and not a disk image.
    /// The built-in SD card slot counts as "internal" to macOS, so a card in it is let in by its protocol.
    static func isDrive(_ url: URL) -> Bool {
        guard let v = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsInternalKey, .volumeIsBrowsableKey,
                                                         .volumeIsRootFileSystemKey]),
              v.volumeIsLocal == true, v.volumeIsBrowsable == true, v.volumeIsRootFileSystem != true else { return false }
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL),
              let d = DADiskCopyDescription(disk) as? [CFString: Any] else { return v.volumeIsInternal == false }
        let model = (d[kDADiskDescriptionDeviceModelKey] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let proto = d[kDADiskDescriptionDeviceProtocolKey] as? String ?? ""
        if model == "Disk Image" || proto == "Virtual Interface" { return false }
        return v.volumeIsInternal == false || proto == "Secure Digital"
    }
}

