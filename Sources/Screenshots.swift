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

// MARK: - Screenshots saved as files

/// macOS saves screenshots as files (Desktop by default), so they never reach the clipboard.
/// This watches the screenshot folder and hands each new one over for the clipboard list.
/// macOS tags its screenshot files (kMDItemIsScreenCapture), so only real screenshots count.
final class ScreenshotWatcher {
    var onShot: ((URL) -> Void)?
    private var folder: URL?
    private var source: DispatchSourceFileSystemObject?
    private var seen = Set<String>()

    /// Where screenshots go now (Screenshot app → Options → Save to; Desktop if never changed).
    static func currentFolder() -> URL {
        let path = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location")
        let dir = (path.map { ($0 as NSString).expandingTildeInPath }).map { URL(fileURLWithPath: $0, isDirectory: true) }
        var isDir: ObjCBool = false
        if let dir, FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue { return dir }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
    }

    /// Settings: Screenshots off: the folder isn't watched.
    func stop() { source?.cancel(); source = nil; folder = nil }

    /// Starts watching (or moves to a new folder if the setting changed). Cheap to call again.
    func refresh() {
        let dir = Self.currentFolder()
        guard dir != folder else { return }
        source?.cancel(); source = nil
        folder = dir
        seen = Set(files(in: dir).map(\.path))        // what's there already isn't new
        let fd = open(dir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        src.setEventHandler { [weak self] in self?.scheduleScans() }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    private func files(in dir: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil,
                                                      options: [.skipsHiddenFiles])) ?? []
    }

    private var scanRun = 0

    /// macOS writes a screenshot's file first and tags it as a screenshot a moment later (sometimes
    /// seconds later). So a new picture that isn't tagged yet is looked at again for ~8 s.
    private func scheduleScans() {
        scanRun += 1
        let run = scanRun
        for delay in [0.3, 0.8, 1.5, 2.5, 4.0, 6.0, 8.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.scanRun == run || delay <= 0.3 else { return }
                self.scan()
            }
        }
    }

    private func scan() {
        let _u = Usage.begin("clipScreenshots"); defer { Usage.end(_u) }
        guard let dir = folder else { return }
        let now = files(in: dir)
        for url in now where !seen.contains(url.path) {
            guard ["png", "jpg", "jpeg", "heic", "tiff", "tif"].contains(url.pathExtension.lowercased()),
                  Self.isScreenshot(url) else { continue }
            seen.insert(url.path)
            onShot?(url)
        }
        // Forget removed files; untagged new ones stay out of `seen`, so a late tag is still noticed.
        let paths = Set(now.map(\.path))
        seen = seen.filter { paths.contains($0) }
    }

    static func isScreenshot(_ url: URL) -> Bool {
        getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) > 0
    }
}

