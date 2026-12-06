import SwiftUI
import AppKit

@main
struct PawPauseApp: App {
    @StateObject private var controller = GuardController()

    var body: some Scene {
        MenuBarExtra {
            MenuView(c: controller)
        } label: {
            Image(nsImage: MenuBarIcon.image(for: controller.status))
                .accessibilityLabel("Paw Pause: \(controller.statusText)")
        }
        .menuBarExtraStyle(.window)
    }
}

/// Menu bar icon. Red while the keyboard is paused, so it's obvious at a glance.
enum MenuBarIcon {
    static func image(for status: GuardController.Status) -> NSImage {
        let name: String
        var color: NSColor?
        switch status {
        case .blocking: name = "pawprint.fill"; color = .systemRed
        case .armed, .away: name = "pawprint.fill"
        case .needsSetup: name = "pawprint"; color = .systemOrange
        case .off, .pausedForApp: name = "pawprint"
        }
        let base = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        let config = color.map { base.applying(NSImage.SymbolConfiguration(paletteColors: [$0])) } ?? base
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Paw Pause")?
            .withSymbolConfiguration(config) ?? NSImage()
        image.isTemplate = (color == nil)   // template = follows the menu bar's light/dark look
        return image
    }
}

struct MenuView: View {
    @ObservedObject var c: GuardController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if c.isBlocking { pausedBanner }

            Divider()

            Toggle("Cat Mode", isOn: Binding(get: { c.userArmed || c.armedForAway },
                                             set: { c.setArmed($0) }))
                .toggleStyle(.switch)

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("Sensitivity").font(.callout)
                    Spacer()
                    Text(c.sensitivityLabel).font(.caption).foregroundStyle(.secondary)
                }
                Slider(value: $c.sensitivity, in: GuardController.thresholdRange) {
                    EmptyView()
                } minimumValueLabel: {
                    Image(systemName: "tortoise").font(.caption2)
                } maximumValueLabel: {
                    Image(systemName: "hare").font(.caption2)
                }
                .help("Right catches cats sooner. Left gives very fast typists more room.")
            }

            Toggle("Stay paused until I unlock", isOn: $c.stayLocked)
                .font(.callout)

            warnings

            if c.walksBlocked > 0 {
                Text(statsLine).font(.caption).foregroundStyle(.secondary)
            }

            Divider()

            HStack {
                Button("Settings…") { WindowPresenter.shared.showSettings(controller: c) }
                    .keyboardShortcut(",")
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(14)
        .frame(width: 290)
    }

    private var header: some View {
        HStack(spacing: 9) {
            Image(systemName: c.isBlocking || c.isArmed ? "pawprint.fill" : "pawprint")
                .font(.title2)
                .foregroundStyle(c.isBlocking ? Color.red : Color.primary)
            VStack(alignment: .leading, spacing: 1) {
                Text("Paw Pause").font(.headline)
                Text(c.statusText).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Circle().fill(c.statusColor).frame(width: 9, height: 9)
                .accessibilityHidden(true)
        }
    }

    private var pausedBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Keyboard paused", systemImage: "lock.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.red)
            Button {
                c.manualUnlock()
            } label: {
                Label("Unlock keyboard", systemImage: "lock.open").frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            Text("Or press Esc on its own.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(10)
        .background(Color.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private var warnings: some View {
        if !c.hasPermissions || c.needsRestart {
            Notice(icon: "exclamationmark.triangle.fill", color: .orange,
                   text: c.needsRestart
                       ? "Permissions are on, but macOS wants Paw Pause restarted."
                       : "Paw Pause needs two permissions before it can watch.") {
                if c.needsRestart {
                    Button("Restart Paw Pause") { c.restartApp() }
                } else {
                    Button("Set Up…") { WindowPresenter.shared.showOnboarding(controller: c) }
                }
            }
        } else if c.secureInputOn && c.isArmed {
            Notice(icon: "lock.shield", color: .orange,
                   text: "Secure Input is on (a password field or Terminal's Secure Keyboard Entry). macOS hides keys from Paw Pause until it's off.") {
                EmptyView()
            }
        }
    }

    private var statsLine: String {
        let walks = c.walksBlocked == 1 ? "1 pause" : "\(c.walksBlocked) pauses"
        let keys = c.keysBlocked == 1 ? "1 keystroke" : "\(c.keysBlocked) keystrokes"
        return "\(walks) so far, \(keys) stopped"
    }
}

struct Notice<Actions: View>: View {
    let icon: String
    let color: Color
    let text: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(text).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: icon).foregroundStyle(color)
            }
            .font(.caption)
            actions
        }
    }
}

/// Opens the onboarding and settings windows. A menu-bar-only app has no window scene
/// SwiftUI reliably opens on macOS 13, so these are plain AppKit windows.
@MainActor
final class WindowPresenter {
    static let shared = WindowPresenter()
    private var windows: [String: NSWindow] = [:]

    func showOnboarding(controller: GuardController) {
        show(id: "onboarding", title: "Welcome to Paw Pause") {
            OnboardingView(c: controller) { [weak self] in self?.close("onboarding") }
        }
    }

    func showSettings(controller: GuardController) {
        show(id: "settings", title: "Paw Pause Settings") { SettingsView(c: controller) }
    }

    func close(_ id: String) { windows[id]?.close() }

    private func show<V: View>(id: String, title: String, content: () -> V) {
        let window: NSWindow
        if let existing = windows[id] {
            window = existing
        } else {
            window = NSWindow(contentViewController: NSHostingController(rootView: content()))
            window.title = title
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.center()
            windows[id] = window
        }
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        window.makeKeyAndOrderFront(nil)
    }
}
