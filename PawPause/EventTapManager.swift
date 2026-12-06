import Foundation
import CoreGraphics
import ApplicationServices

/// Owns the global CGEvent tap. Routes keyboard events through CatDetector and swallows
/// them system-wide while clamped.
///
/// The tap runs on its own thread with its own run loop, so a busy main thread (SwiftUI
/// redrawing, a settings window opening) can never make macOS time the tap out. All
/// state is guarded by `lock`; the main thread talks to it through the public methods.
final class EventTapManager: @unchecked Sendable {

    /// Fired on the main thread when the keyboard gets paused.
    var onClampStart: (@MainActor () -> Void)?
    /// Fired on the main thread when the pause lifts, with the number of key presses stopped.
    var onClampEnd: (@MainActor (_ keysStopped: Int) -> Void)?

    private let lock = NSLock()
    private let detector = CatDetector()

    private var tap: CFMachPort?
    private var generation = 0          // bumps on every stop, ends the old tap thread
    private var suspended = false       // frontmost app is on the "don't watch" list
    private var keysStopped = 0         // fresh presses swallowed during the current clamp
    private var keyPressesSeen = 0      // for the diagnostics panel
    private var lastStartFailed = false

    // What each app has seen, so presses and releases always come in pairs.
    private var deliveredKeys = Set<Int64>()
    private var swallowedKeys = Set<Int64>()
    private var deliveredMods = Set<Int64>()
    private var swallowedMods = Set<Int64>()

    private enum Change { case none, started, ended(Int) }

    /// NX_SYSDEFINED: media, brightness, volume, Mission Control and other special keys.
    private static let systemDefinedType: UInt32 = 14

    /// Device-dependent modifier bits (IOLLEvent.h), so left and right keys are told apart.
    private static let modifierMasks: [Int64: UInt64] = [
        59: 0x0000_0001, 62: 0x0000_2000,   // left / right control
        56: 0x0000_0002, 60: 0x0000_0004,   // left / right shift
        55: 0x0000_0008, 54: 0x0000_0010,   // left / right command
        58: 0x0000_0020, 61: 0x0000_0040,   // left / right option
        63: 0x0080_0000,                    // fn
    ]

    static func isKeyPhysicallyDown(_ code: Int64) -> Bool {
        CGEventSource.keyState(.hidSystemState, key: CGKeyCode(truncatingIfNeeded: code))
    }

    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: Permissions

    static func hasInputMonitoring() -> Bool { CGPreflightListenEventAccess() }
    static func requestInputMonitoring() { _ = CGRequestListenEventAccess() }
    static func hasAccessibility() -> Bool { AXIsProcessTrusted() }
    static func requestAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(opts as CFDictionary)
    }

    // MARK: Settings (callable from any thread)

    func setThreshold(_ value: Double) { locked { detector.threshold = value } }
    func setStayLocked(_ value: Bool) { locked { detector.stayLocked = value } }

    var isRunning: Bool { locked { tap != nil } }

    /// Whether macOS answers "is this key down?" truthfully, which it only does with
    /// Input Monitoring. Without it the detector relies on key events alone.
    func setCanReadKeyState(_ value: Bool) {
        let check: ((Int64) -> Bool)? = value ? { Self.isKeyPhysicallyDown($0) } : nil
        lock.lock()
        detector.isKeyDown = check
        lock.unlock()
    }

    struct Diagnostics {
        var running = false
        var enabled = false
        var lastStartFailed = false
        var keyPressesSeen = 0
        var readsKeyState = false
    }

    func diagnostics() -> Diagnostics {
        let (port, d): (CFMachPort?, Diagnostics) = locked {
            (tap, Diagnostics(running: tap != nil, enabled: false, lastStartFailed: lastStartFailed,
                              keyPressesSeen: keyPressesSeen, readsKeyState: detector.isKeyDown != nil))
        }
        var result = d
        if let port { result.enabled = CGEvent.tapIsEnabled(tap: port) }
        return result
    }

    /// Pause watching (and lift any clamp) while an excluded app is in front.
    func setSuspended(_ value: Bool) {
        let change: Change = locked {
            suspended = value
            return value && detector.blocking ? release() : .none
        }
        post(change)
    }

    func manualUnlock() {
        let change: Change = locked { detector.blocking ? release() : .none }
        post(change)
    }

    func snapshot() -> DetectorSnapshot { locked { detector.snapshot() } }

    // MARK: Lifecycle

    @discardableResult
    func start() -> Bool {
        if isRunning { return true }

        var mask: CGEventMask = 0
        for type in [CGEventType.keyDown, .keyUp, .flagsChanged] { mask |= 1 << CGEventMask(type.rawValue) }
        mask |= 1 << CGEventMask(Self.systemDefinedType)

        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,           // active tap: may swallow events
            eventsOfInterest: mask,
            callback: tapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            locked { lastStartFailed = true }
            return false
        }

        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else {
            CFMachPortInvalidate(port)
            return false
        }

        let gen: Int = locked {
            tap = port
            lastStartFailed = false
            resetState()
            return generation
        }

        nonisolated(unsafe) let src = source
        let thread = Thread { [self] in
            let loop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(loop, src, .commonModes)
            // Drives auto-release for a cat parked on the keys (no key-up ever arrives).
            let timer = CFRunLoopTimerCreateWithHandler(
                kCFAllocatorDefault, CFAbsoluteTimeGetCurrent() + 0.2, 0.2, 0, 0
            ) { [weak self] _ in self?.tick() }
            CFRunLoopAddTimer(loop, timer, .commonModes)
            while self.locked({ self.generation == gen }) {
                _ = CFRunLoopRunInMode(.defaultMode, 0.5, false)
            }
            CFRunLoopTimerInvalidate(timer)
            CFRunLoopRemoveSource(loop, src, .commonModes)
        }
        thread.name = "PawPause.EventTap"
        thread.qualityOfService = .userInteractive
        thread.start()

        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    func stop() {
        let (port, change): (CFMachPort?, Change) = locked {
            let oldTap = tap
            tap = nil
            generation += 1
            let ending: Change = detector.blocking ? .ended(keysStopped) : .none
            resetState()
            return (oldTap, ending)
        }
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        post(change)
    }

    /// macOS can switch a tap off without telling us; switch it back on.
    func ensureEnabled() {
        guard let port = locked({ tap }) else { return }
        if !CGEvent.tapIsEnabled(tap: port) { CGEvent.tapEnable(tap: port, enable: true) }
    }

    // MARK: Event handling (tap thread)

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let (pass, change) = locked { process(type, event) }
        post(change)
        return pass ? Unmanaged.passUnretained(event) : nil
    }

    private func tick() {
        let change: Change = locked {
            detector.tickAutoRelease(at: Self.now()) ? finishClamp() : .none
        }
        post(change)
    }

    /// Decides whether one event reaches apps. Called with `lock` held.
    private func process(_ type: CGEventType, _ event: CGEvent) -> (Bool, Change) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            // Key-ups may have been missed while the tap was off.
            if detector.isKeyDown != nil {
                detector.resyncHeldKeys(at: Self.now())
                deliveredKeys = deliveredKeys.filter(Self.isKeyPhysicallyDown)
                swallowedKeys = swallowedKeys.filter(Self.isKeyPhysicallyDown)
                deliveredMods = deliveredMods.filter(Self.isKeyPhysicallyDown)
                swallowedMods = swallowedMods.filter(Self.isKeyPhysicallyDown)
            } else {
                detector.forgetHeldKeys()
            }
            return (true, .none)
        }

        if suspended { return (true, .none) }

        let blocking = detector.blocking
        let code = event.getIntegerValueField(.keyboardEventKeycode)

        switch type {
        case .keyDown:
            let repeating = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            if !repeating { keyPressesSeen += 1 }

            // Escape on its own is the human override. A cat standing on Esc together
            // with other keys does not count.
            if code == CatDetector.escapeKey && blocking && !repeating {
                detector.resyncHeldKeys(keeping: code, at: Self.now())
                if detector.heldKeys(excluding: code).isEmpty {
                    swallowedKeys.insert(code)      // its key-up must not reach apps either
                    return (false, release())
                }
            }

            if detector.feedDown(code, repeating: repeating, at: Self.now()) {
                if !repeating { keysStopped += 1 }
                // A key whose press already got through keeps its release (see keyUp).
                if !deliveredKeys.contains(code) { swallowedKeys.insert(code) }
                return (false, blocking ? .none : .started)
            }
            deliveredKeys.insert(code)
            swallowedKeys.remove(code)
            return (true, .none)

        case .keyUp:
            detector.feedUp(code, at: Self.now())
            let change: Change = detector.tickAutoRelease(at: Self.now()) ? finishClamp() : .none
            // An app that saw a key go down must see it come up, or it thinks it's stuck.
            if deliveredKeys.remove(code) != nil { return (true, change) }
            if swallowedKeys.remove(code) != nil { return (false, change) }
            return (!blocking, change)

        case .flagsChanged:
            guard let mask = Self.modifierMasks[code] else {
                return (!blocking, .none)            // caps lock and friends
            }
            let isDown = event.flags.rawValue & mask != 0
            if isDown {
                if blocking { swallowedMods.insert(code); return (false, .none) }
                deliveredMods.insert(code)
                return (true, .none)
            }
            if deliveredMods.remove(code) != nil { return (true, .none) }
            if swallowedMods.remove(code) != nil { return (false, .none) }
            return (true, .none)

        default:
            if type.rawValue == Self.systemDefinedType { return (!blocking, .none) }
            return (true, .none)
        }
    }

    /// Lift the clamp now. Called with `lock` held.
    private func release() -> Change {
        detector.unlock(at: Self.now())
        return finishClamp()
    }

    /// Bookkeeping once the detector has stopped blocking. Called with `lock` held.
    private func finishClamp() -> Change {
        let stopped = keysStopped
        keysStopped = 0
        return .ended(stopped)
    }

    /// Called with `lock` held.
    private func resetState() {
        detector.reset(at: Self.now())
        keysStopped = 0
        deliveredKeys.removeAll()
        swallowedKeys.removeAll()
        deliveredMods.removeAll()
        swallowedMods.removeAll()
    }

    private func post(_ change: Change) {
        switch change {
        case .none:
            return
        case .started:
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.onClampStart?() }
            }
        case .ended(let n):
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.onClampEnd?(n) }
            }
        }
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}

private func tapCallback(proxy: CGEventTapProxy, type: CGEventType,
                         event: CGEvent, userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let manager = Unmanaged<EventTapManager>.fromOpaque(userInfo).takeUnretainedValue()
    return manager.handle(type, event)
}
