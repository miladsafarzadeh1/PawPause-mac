import SwiftUI
import AppKit

/// First-run window: explains the two permissions, shows their live status, and arms
/// Paw Pause once both are granted. Reopened from the menu whenever a permission is missing.
struct OnboardingView: View {
    @ObservedObject var c: GuardController
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 64, height: 64)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Welcome to Paw Pause").font(.title2.bold())
                    Text("Paw Pause pauses your keyboard when your cat walks on it. To do that, macOS needs you to allow it in System Settings.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(spacing: 10) {
                PermissionRow(
                    title: "Accessibility",
                    detail: "Lets Paw Pause hold back keystrokes while a cat is on the keyboard.",
                    granted: c.hasAccessibility,
                    action: { c.requestAccessibility() })
                if c.tapFailed {
                    PermissionRow(
                        title: "Input Monitoring",
                        detail: "This Mac also wants this one. Paw Pause is already in the list: switch it on.",
                        granted: c.hasInputMonitoring,
                        action: { c.requestInputMonitoring() })
                }
            }

            if !c.hasAccessibility {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Click Allow, then switch Paw Pause on in the list that opens. This window updates by itself.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 4) {
                        Text("Not in the list? Click + under the list and pick Paw Pause, or drag it in.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Show in Finder") { c.revealAppInFinder() }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                    if !c.isInApplicationsFolder {
                        Text("Tip: move Paw Pause to your Applications folder first. macOS handles permissions more reliably there.")
                            .font(.caption2).foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 4) {
                        Text("Already switched on and it still says not allowed?")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Reset Permission") { c.resetAccessibilityPermission() }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                    Text("That clears Paw Pause's old entry so you can switch it on again.")
                        .font(.caption2).foregroundStyle(.tertiary)
                }
            }

            Label("Nothing you type is stored or sent anywhere. Paw Pause only looks at which keys are down and when, for the last 1.5 seconds.",
                  systemImage: "lock.shield")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if c.tapFailed && c.hasInputMonitoring {
                Notice(icon: "arrow.clockwise.circle", color: .secondary,
                       text: "The permissions are on, but macOS only applies them after a restart.") {
                    Button("Restart Paw Pause") { c.restartApp() }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Toggle("Open Paw Pause when I log in",
                       isOn: Binding(get: { c.launchAtLogin }, set: { c.setLaunchAtLogin($0) }))
                Toggle("Only watch when I'm away from the Mac", isOn: $c.awayModeEnabled)
                Text(c.awayModeEnabled
                     ? "Arms after \(c.awayMinutes) minutes without mouse or keyboard input, and turns off when you move the mouse."
                     : "Cat Mode stays on all the time. Normal typing passes straight through.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Text("Try it: press four neighbouring keys at once, like A S D F. Press Esc on its own to release.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Button(c.hasPermissions ? "Start Watching" : "Waiting for Permission…") {
                    c.completeOnboarding()
                    if c.isArmed || c.awayModeEnabled { close() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!c.hasPermissions)
            }
        }
        .padding(24)
        .frame(width: 500)
    }
}

struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
                .font(.title2)
                .foregroundStyle(granted ? Color.green : Color.secondary)
                .accessibilityLabel(granted ? "Allowed" : "Not allowed yet")
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if granted {
                Text("Allowed").font(.callout).foregroundStyle(.secondary)
            } else {
                Button("Allow…", action: action)
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}
