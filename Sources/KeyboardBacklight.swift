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

// MARK: - Keyboard backlight (macOS's own CoreBrightness, the one Control Center's slider uses)

/// Reads and sets the built-in keyboard's backlight. CoreBrightness is a private framework, so
/// everything is looked up at run time; if a macOS update changes it, the keys just do nothing.
/// All of it runs on its own queue: a slow brightness service never holds up Island or your keys.
final class KeyboardBacklight {
    private typealias GetF = @convention(c) (AnyObject, Selector, UInt64) -> Float
    private typealias GetB = @convention(c) (AnyObject, Selector, UInt64) -> Bool
    private typealias SetF = @convention(c) (AnyObject, Selector, Float, Int32, Bool, UInt64) -> Bool
    private let queue = DispatchQueue(label: "island.backlight", qos: .userInitiated)
    private var client: NSObject?
    private var id: UInt64 = 0
    private var get: (GetF, Selector)?
    private var dimmedQ: (GetB, Selector)?
    private var suppressedQ: (GetB, Selector)?
    private var set: (SetF, Selector)?
    private var target: (level: Double, at: Date)?    // the level just set: macOS reads the old one for a moment
    private var waitingSteps: Double?                 // presses while waiting for the light to wake: added up
    /// The level last seen lit (while dimmed or kept off macOS reads 0). Kept across restarts.
    private var lastLit: Double {
        get { UserDefaults.standard.object(forKey: "keyboardLightLevel") as? Double ?? 0.5 }
        set { UserDefaults.standard.set(newValue, forKey: "keyboardLightLevel") }
    }

    /// Looks up the brightness service in the background; `ready(true)` on the main queue if it's there.
    func prepare(_ ready: @escaping (Bool) -> Void) {
        queue.async {
            self.setUp()
            let ok = self.client != nil && self.get != nil && self.set != nil
            DispatchQueue.main.async { ready(ok) }
        }
    }

    private func setUp() {
        guard dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW) != nil,
              let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type,
              cls.instancesRespond(to: NSSelectorFromString("copyKeyboardBacklightIDs")) else { return }
        let c = cls.init()
        guard let ids = c.perform(NSSelectorFromString("copyKeyboardBacklightIDs"))?.takeRetainedValue() as? [NSNumber],
              let first = ids.first else { return }
        func imp<T>(_ name: String, _ t: T.Type) -> (T, Selector)? {
            let sel = NSSelectorFromString(name)
            guard let m = class_getInstanceMethod(cls, sel) else { return nil }
            return (unsafeBitCast(method_getImplementation(m), to: t), sel)
        }
        client = c; id = first.uint64Value
        get = imp("brightnessForKeyboard:", GetF.self)
        set = imp("setBrightness:fadeSpeed:commit:forKeyboard:", SetF.self)
        dimmedQ = imp("isBacklightDimmedOnKeyboard:", GetB.self)
        suppressedQ = imp("isBacklightSuppressedOnKeyboard:", GetB.self)
        if reading > 0.001 { lastLit = reading }    // lit now: remember it
    }

    private var reading: Double {
        guard let c = client, let (f, sel) = get else { return 0 }
        return Double(f(c, sel, id))
    }
    private func ask(_ q: (GetB, Selector)?) -> Bool {
        guard let c = client, let (f, sel) = q else { return false }
        return f(c, sel, id)
    }

    /// Moves it by `step` from the level you set (snapped to that step, like macOS's own keys) and
    /// hands back the new level on the main queue.
    /// - Pressed again within 1.5 s: from the level Island just set (macOS still reads the old one).
    /// - Dimmed after idle it reads 0 until the key you pressed wakes it: wait up to 0.4 s for that,
    ///   adding up any presses meanwhile.
    /// - Kept off by a bright room (no wake helps): the level last seen lit, straight away.
    func change(by step: Double, done: @escaping (Double) -> Void) {
        queue.async { self.changeOnQueue(by: step, done: done) }
    }

    private func changeOnQueue(by step: Double, done: @escaping (Double) -> Void) {
        guard let c = client, let (f, sel) = set else { return }
        let size = abs(step)
        func apply(from level: Double, steps: Double) {
            let new = min(1, max(0, ((level + steps) / size).rounded() * size))
            _ = f(c, sel, Float(new), 0, true, id)
            lastLit = new                      // 0 too: from off, the next press starts at 0
            target = (new, Date())
            DispatchQueue.main.async { done(new) }
        }
        if waitingSteps != nil { waitingSteps! += step; return }
        if let t = target, Date().timeIntervalSince(t.at) < 1.5 { apply(from: t.level, steps: step); return }
        let v = reading
        if v > 0.001 { lastLit = v; apply(from: v, steps: step); return }
        if ask(suppressedQ) { apply(from: lastLit, steps: step); return }    // bright room
        if !ask(dimmedQ) { apply(from: 0, steps: step); return }             // really off
        waitingSteps = step
        var tries = 0
        func attempt() {
            let v = reading
            tries += 1
            if v > 0.001 || tries > 8 || !ask(dimmedQ) {
                let steps = waitingSteps ?? step
                waitingSteps = nil
                if v > 0.001 { lastLit = v }
                apply(from: v > 0.001 ? v : lastLit, steps: steps)
                return
            }
            queue.asyncAfter(deadline: .now() + 0.05) { attempt() }
        }
        queue.asyncAfter(deadline: .now() + 0.05) { attempt() }
    }
}

