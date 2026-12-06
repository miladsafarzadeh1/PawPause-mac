import SwiftUI
import AppKit
import Carbon
import Combine
import CoreGraphics
import IOKit
import ServiceManagement
import UserNotifications

/// App state and policy: when to watch, what to remember, how to tell the user.
@MainActor
final class GuardController: ObservableObject {

    // MARK: Live state

    /// The tap is running and scoring keystrokes.
    @Published private(set) var isArmed = false
    /// Armed automatically because the Mac was left alone (Away mode).
    @Published private(set) var armedForAway = false
    @Published private(set) var isBlocking = false
    @Published private(set) var hasAccessibility = false
    @Published private(set) var hasInputMonitoring = false
    /// Accessibility is on but macOS still refused the event tap. Usually fixed by also
    /// allowing Input Monitoring, or by a relaunch. Retried every second.
    @Published private(set) var tapFailed = false
    /// Another app turned on Secure Input, which hides keystrokes from every event tap.
    @Published private(set) var secureInputOn = false
    /// Name of the frontmost app when it is on the "don't watch" list.
    @Published private(set) var pausedForApp: String?
    @Published private(set) var launchAtLogin = false
    @Published var launchAtLoginError: String?

    // MARK: Settings (saved)

    /// The user's choice: Cat Mode on. Kept across launches.
    @Published private(set) var userArmed: Bool
    @Published var stayLocked: Bool {
        didSet { save(stayLocked, Keys.stayLocked); tap.setStayLocked(stayLocked) }
    }
    /// Score needed to pause. Lower = more sensitive.
    @Published var threshold: Double {
        didSet { save(threshold, Keys.threshold); tap.setThreshold(threshold) }
    }
    @Published var notifyOnClamp: Bool {
        didSet { save(notifyOnClamp, Keys.notify); if notifyOnClamp { requestNotificationAuth() } }
    }
    @Published var soundOnClamp: Bool { didSet { save(soundOnClamp, Keys.sound) } }
    @Published var awayModeEnabled: Bool { didSet { save(awayModeEnabled, Keys.awayMode); applyArming() } }
    @Published var awayMinutes: Int { didSet { save(awayMinutes, Keys.awayMinutes) } }
    @Published private(set) var excludedApps: [String] {
        didSet { save(excludedApps, Keys.excluded); updateFrontmostApp() }
    }

    // MARK: Stats (saved)

    @Published private(set) var walksBlocked: Int
    @Published private(set) var keysBlocked: Int

    static let thresholdRange: ClosedRange<Double> = 0.7...1.5
    static let awayChoices = [1, 2, 5, 10, 15, 30]

    private let tap = EventTapManager()
    private let defaults = UserDefaults.standard
    private let notifDelegate = NotifDelegate()
    private var housekeepingTimer: Timer?
    private var workspaceObserver: NSObjectProtocol?
    private var frontmostBundleID: String?
    private var lastNotification = Date.distantPast
    private var lastSound = Date.distantPast
    private var askedForNotifications = false
    private var askedForInputMonitoring = false
    private var lastMouseLocation = NSEvent.mouseLocation

    private enum Keys {
        static let armed = "armed", stayLocked = "stayLocked", threshold = "threshold"
        static let notify = "notifyOnClamp", sound = "soundOnClamp"
        static let awayMode = "awayMode", awayMinutes = "awayMinutes", excluded = "excludedApps"
        static let walks = "statWalksBlocked", keys = "statKeysBlocked"
        static let onboarded = "onboardingDone"
    }

    init() {
        let d = UserDefaults.standard
        d.register(defaults: [
            Keys.armed: true, Keys.stayLocked: false, Keys.threshold: 1.0,
            Keys.notify: true, Keys.sound: true, Keys.awayMode: false, Keys.awayMinutes: 5,
        ])
        userArmed = d.bool(forKey: Keys.armed)
        stayLocked = d.bool(forKey: Keys.stayLocked)
        threshold = min(max(d.double(forKey: Keys.threshold), Self.thresholdRange.lowerBound),
                        Self.thresholdRange.upperBound)
        notifyOnClamp = d.bool(forKey: Keys.notify)
        soundOnClamp = d.bool(forKey: Keys.sound)
        awayModeEnabled = d.bool(forKey: Keys.awayMode)
        awayMinutes = d.integer(forKey: Keys.awayMinutes)
        excludedApps = d.stringArray(forKey: Keys.excluded) ?? []
        walksBlocked = d.integer(forKey: Keys.walks)
        keysBlocked = d.integer(forKey: Keys.keys)

        tap.setThreshold(threshold)
        tap.setStayLocked(stayLocked)
        tap.onClampStart = { [weak self] in self?.clampStarted() }
        tap.onClampEnd = { [weak self] keys in self?.clampEnded(keysStopped: keys) }

        UNUserNotificationCenter.current().delegate = notifDelegate
        observeFrontmostApp()
        refreshLaunchAtLogin()
        housekeeping()
        housekeepingTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.housekeeping() }
        }

        if !hasPermissions || !defaults.bool(forKey: Keys.onboarded) {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    WindowPresenter.shared.showOnboarding(controller: self)
                }
            }
        }
    }

    // MARK: Derived UI state

    /// An active (key-blocking) event tap needs Accessibility. Input Monitoring is only a
    /// fallback, requested if macOS refuses the tap anyway.
    var hasPermissions: Bool { hasAccessibility }

    enum Status { case needsSetup, off, armed, away, pausedForApp, blocking }

    var status: Status {
        if isBlocking { return .blocking }
        if !hasPermissions || tapFailed { return .needsSetup }
        if !isArmed { return .off }
        if pausedForApp != nil { return .pausedForApp }
        return armedForAway ? .away : .armed
    }

    var statusText: String {
        switch status {
        case .blocking: return "Paused: cat detected"
        case .needsSetup: return tapFailed ? "Couldn't start watching" : "Accessibility permission needed"
        case .off:
            return awayModeEnabled ? "Off. Arms after \(awayMinutes) min away" : "Off"
        case .pausedForApp: return "Not watching in \(pausedForApp ?? "this app")"
        case .away: return "Away mode: watching"
        case .armed: return "Armed: watching"
        }
    }

    var statusColor: Color {
        switch status {
        case .blocking: return .red
        case .needsSetup: return .orange
        case .armed, .away: return .green
        case .off, .pausedForApp: return .secondary
        }
    }

    var sensitivityLabel: String {
        switch threshold {
        case ..<0.85: return "Sensitive"
        case ..<1.25: return "Balanced"
        default: return "Relaxed"
        }
    }

    /// Slider value where right = more sensitive (the threshold runs the other way).
    var sensitivity: Double {
        get { Self.thresholdRange.lowerBound + Self.thresholdRange.upperBound - threshold }
        set {
            let t = Self.thresholdRange.lowerBound + Self.thresholdRange.upperBound - newValue
            threshold = (t * 10).rounded() / 10
        }
    }

    // MARK: Actions

    /// Cat Mode toggle.
    func setArmed(_ on: Bool) {
        userArmed = on
        save(on, Keys.armed)
        if !on { armedForAway = false }
        if on && !hasPermissions {
            WindowPresenter.shared.showOnboarding(controller: self)
        }
        applyArming()
    }

    func manualUnlock() { tap.manualUnlock() }

    func liveSnapshot() -> DetectorSnapshot { tap.snapshot() }

    /// "Start Watching": always-on Cat Mode, unless the user chose Away mode instead.
    func completeOnboarding() {
        defaults.set(true, forKey: Keys.onboarded)
        setArmed(!awayModeEnabled)
    }

    func requestAccessibility() {
        // Asking registers Paw Pause in the Accessibility list. Give macOS a moment to do
        // that before opening System Settings, or the list can load without it.
        EventTapManager.requestAccessibility()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            MainActor.assumeIsolated { self?.openPrivacyPane("Privacy_Accessibility") }
        }
    }

    /// Selects Paw Pause in Finder, so it can be dragged into the Accessibility list or
    /// found from that list's + button.
    func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    var isInApplicationsFolder: Bool {
        Bundle.main.bundlePath.hasPrefix("/Applications/")
    }

    /// Fixes the common "switched on in System Settings, but macOS still says no" case:
    /// the list entry belongs to an older build with a different signature. Clearing
    /// Paw Pause's entry and asking again creates a fresh one.
    func resetAccessibilityPermission() {
        let tccutil = Process()
        tccutil.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        tccutil.arguments = ["reset", "Accessibility", Bundle.main.bundleIdentifier ?? "com.milad.PawPause"]
        do {
            try tccutil.run()
            tccutil.waitUntilExit()
        } catch {
            // Couldn't run it: asking again still helps in most cases.
        }
        requestAccessibility()
    }

    /// Plain-text status for the Troubleshooting section, easy to copy into a bug report.
    func diagnosticsText() -> String {
        let d = tap.diagnostics()
        let info = Bundle.main.infoDictionary
        let version = "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
        let watcher: String
        if d.running {
            watcher = d.enabled ? "running" : "running, but switched off by macOS"
        } else if d.lastStartFailed {
            watcher = "macOS refused to start it"
        } else {
            watcher = "off"
        }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        return [
            "Paw Pause \(version), macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            "App: \(Bundle.main.bundlePath)",
            "Accessibility: \(hasAccessibility ? "allowed" : "not allowed")",
            "Input Monitoring: \(hasInputMonitoring ? "allowed" : "not allowed")",
            "Cat Mode: \(userArmed ? "on" : "off")\(armedForAway ? " (away)" : "")",
            "Keyboard watcher: \(watcher)",
            "Key presses seen: \(d.keyPressesSeen)",
            "Checks real key state: \(d.readsKeyState ? "yes" : "no")",
            "Secure Input: \(secureInputOn ? "on" : "off")",
            String(format: "Idle for: %.0f s", secondsSinceAnyInput()),
        ].joined(separator: "\n")
    }

    func requestInputMonitoring() {
        EventTapManager.requestInputMonitoring()
        openPrivacyPane("Privacy_ListenEvent")
    }

    /// Relaunch the app: the reliable way to pick up newly granted permissions.
    func restartApp() {
        let url = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchAtLoginError = nil
        } catch {
            launchAtLoginError = "Couldn't change the login item: \(error.localizedDescription)"
        }
        refreshLaunchAtLogin()
    }

    func addExcludedApp(bundleID: String) {
        guard !excludedApps.contains(bundleID) else { return }
        excludedApps.append(bundleID)
    }

    func removeExcludedApp(bundleID: String) {
        excludedApps.removeAll { $0 == bundleID }
    }

    func resetStats() {
        walksBlocked = 0
        keysBlocked = 0
        save(0, Keys.walks)
        save(0, Keys.keys)
    }

    // MARK: Arming

    /// Start or stop the tap to match what the user asked for and what macOS allows.
    private func applyArming() {
        if !awayModeEnabled { armedForAway = false }
        let want = (userArmed || armedForAway) && hasPermissions
        if want && !tap.isRunning {
            if tap.start() {
                tapFailed = false
                if notifyOnClamp { requestNotificationAuth() }
            } else {
                tapFailed = true
                // Some macOS setups also want Input Monitoring. Asking once puts Paw Pause
                // in that list so the user only has to flip the switch.
                if !hasInputMonitoring && !askedForInputMonitoring {
                    askedForInputMonitoring = true
                    EventTapManager.requestInputMonitoring()
                }
            }
        } else if !want {
            if tap.isRunning { tap.stop() }
            if tapFailed { tapFailed = false }   // nothing to start, so nothing failed
        }
        let running = tap.isRunning
        if running != isArmed { isArmed = running }
        if !isArmed && isBlocking { isBlocking = false }
    }

    /// Once a second: permissions, Secure Input, Away mode, tap health.
    private func housekeeping() {
        let hadPermissions = hasPermissions
        let wasArmed = isArmed
        // Only publish real changes, so open menus and windows don't redraw every second.
        let accessibility = EventTapManager.hasAccessibility()
        if accessibility != hasAccessibility { hasAccessibility = accessibility }
        let inputMonitoring = EventTapManager.hasInputMonitoring()
        if inputMonitoring != hasInputMonitoring {
            hasInputMonitoring = inputMonitoring
            tap.setCanReadKeyState(inputMonitoring)
        }
        let secure = IsSecureEventInputEnabled()
        if secure != secureInputOn { secureInputOn = secure }

        let mouse = NSEvent.mouseLocation
        let pointerMoved = mouse != lastMouseLocation
        lastMouseLocation = mouse

        if awayModeEnabled && !userArmed && hasPermissions {
            if !armedForAway && secondsSinceAnyInput() >= Double(awayMinutes * 60) {
                armedForAway = true
            } else if armedForAway && !isBlocking && pointerMoved {
                armedForAway = false     // someone moved the mouse: the human is back
            }
        }

        if hasPermissions != hadPermissions || isArmed != tap.isRunning
            || (userArmed || armedForAway) != isArmed {
            applyArming()
        }
        if isArmed { tap.ensureEnabled() }

        // The user just flipped a switch in System Settings: bring the setup window back
        // in front so it doesn't look like it vanished behind other windows.
        if (hasPermissions && !hadPermissions) || (isArmed && !wasArmed) {
            WindowPresenter.shared.bringToFrontIfOpen("onboarding")
        }
    }

    /// Seconds since any keyboard, mouse or trackpad input, from the system's HID idle
    /// timer, which needs no permission.
    private func secondsSinceAnyInput() -> Double {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"),
                                           &iterator) == KERN_SUCCESS else { return 0 }
        defer { IOObjectRelease(iterator) }
        let entry = IOIteratorNext(iterator)
        guard entry != 0 else { return 0 }
        defer { IOObjectRelease(entry) }
        guard let value = IORegistryEntryCreateCFProperty(entry, "HIDIdleTime" as CFString,
                                                          kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? NSNumber else { return 0 }
        return value.doubleValue / 1_000_000_000   // nanoseconds
    }

    // MARK: Excluded apps

    private func observeFrontmostApp() {
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let id = app?.bundleIdentifier
            MainActor.assumeIsolated {
                guard let self else { return }
                // Opening our own menu or settings must not count as switching apps.
                if id == Bundle.main.bundleIdentifier { return }
                self.frontmostBundleID = id
                self.updateFrontmostApp()
            }
        }
        frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        updateFrontmostApp()
    }

    private func updateFrontmostApp() {
        if let id = frontmostBundleID, excludedApps.contains(id) {
            pausedForApp = Self.appName(for: id)
            tap.setSuspended(true)
        } else {
            pausedForApp = nil
            tap.setSuspended(false)
        }
    }

    static func appName(for bundleID: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return FileManager.default.displayName(atPath: url.path)
                .replacingOccurrences(of: ".app", with: "")
        }
        return bundleID
    }

    // MARK: Clamp feedback

    private func clampStarted() {
        guard isArmed else { return }
        isBlocking = true
        walksBlocked += 1
        save(walksBlocked, Keys.walks)

        let now = Date()
        // A cat pacing back and forth shouldn't turn the Mac into a pinball machine.
        if soundOnClamp && now.timeIntervalSince(lastSound) > 5 {
            lastSound = now
            NSSound(named: "Funk")?.play()
        }
        if notifyOnClamp && now.timeIntervalSince(lastNotification) > 60 {
            lastNotification = now
            let content = UNMutableNotificationContent()
            content.title = "Paw Pause"
            content.body = "Cat detected. Keyboard paused. Press Esc on its own to release."
            let req = UNNotificationRequest(identifier: "clamp", content: content, trigger: nil)
            UNUserNotificationCenter.current().add(req)
        }
    }

    private func clampEnded(keysStopped: Int) {
        isBlocking = false
        if keysStopped > 0 {
            keysBlocked += keysStopped
            save(keysBlocked, Keys.keys)
        }
    }

    private func requestNotificationAuth() {
        guard !askedForNotifications else { return }
        askedForNotifications = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    // MARK: Helpers

    private func refreshLaunchAtLogin() {
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    private func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func save(_ value: Any, _ key: String) { defaults.set(value, forKey: key) }
}

final class NotifDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }
}
