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

// MARK: - Window that accepts clicks without stealing focus (never takes the keyboard)

final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Receives the end of a clipboard row's drag (SwiftUI's hosting view is a drag source of its own).
final class ClipDragSource: NSObject, NSDraggingSource {
    var onEnded: ((NSPoint, NSDragOperation) -> Void)?
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onEnded?(screenPoint, operation)
    }
}

final class IslandHostingView<V: View>: NSHostingView<V> {
    /// A clipboard row's drag ended: where (screen point) and what the app did with it ([] = refused).
    var onDragEnded: ((NSPoint, NSDragOperation) -> Void)? {
        get { dragSource.onEnded } set { dragSource.onEnded = newValue }
    }
    private let dragSource = ClipDragSource()

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    /// A right-click on the island does nothing (Clear History is 🗑 beside 📋; settings are ⚙︎ beside Siri).
    override func rightMouseDown(with event: NSEvent) {}

    /// Starts a drag of these items with this picture under the pointer.
    func startDrag(_ writers: [NSPasteboardWriting], image: NSImage) -> Bool {
        guard let event = NSApp.currentEvent,
              [.leftMouseDown, .leftMouseDragged].contains(event.type), !writers.isEmpty else { return false }
        let at = convert(event.locationInWindow, from: nil)
        let items = writers.enumerated().map { i, w -> NSDraggingItem in
            let item = NSDraggingItem(pasteboardWriter: w)
            let size = image.size
            let origin = NSPoint(x: at.x - size.width / 2 + CGFloat(i) * 3, y: at.y - size.height / 2 - CGFloat(i) * 3)
            item.setDraggingFrame(NSRect(origin: origin, size: size), contents: image)
            return item
        }
        let session = beginDraggingSession(with: items, event: event, source: dragSource)
        session.animatesToStartingPositionsOnCancelOrFail = true
        return true
    }
}

