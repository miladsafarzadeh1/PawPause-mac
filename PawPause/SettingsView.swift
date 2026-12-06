import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct SettingsView: View {
    @ObservedObject var c: GuardController

    var body: some View {
        TabView {
            GeneralSettings(c: c)
                .tabItem { Label("General", systemImage: "gearshape") }
            DetectionSettings(c: c)
                .tabItem { Label("Detection", systemImage: "pawprint") }
            AppsSettings(c: c)
                .tabItem { Label("Apps", systemImage: "square.grid.2x2") }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 20)
        .frame(width: 560, height: 580)
    }
}

// MARK: General

private struct GeneralSettings: View {
    @ObservedObject var c: GuardController

    var body: some View {
        Form {
            Section {
                Toggle("Open Paw Pause when I log in",
                       isOn: Binding(get: { c.launchAtLogin }, set: { c.setLaunchAtLogin($0) }))
                if let error = c.launchAtLoginError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }

            Section {
                Toggle("Arm automatically when I'm away", isOn: $c.awayModeEnabled)
                Picker("After", selection: $c.awayMinutes) {
                    ForEach(GuardController.awayChoices, id: \.self) { m in
                        Text(m == 1 ? "1 minute" : "\(m) minutes").tag(m)
                    }
                }
                .disabled(!c.awayModeEnabled)
            } header: {
                Text("Away mode")
            } footer: {
                Text("Arms when the Mac has had no input for a while, and turns off again when you move the mouse or trackpad. With Cat Mode switched on in the menu, Paw Pause watches all the time instead.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Show a notification", isOn: $c.notifyOnClamp)
                Toggle("Play a sound", isOn: $c.soundOnClamp)
                Toggle("Stay paused until I unlock", isOn: $c.stayLocked)
            } header: {
                Text("When a cat is detected")
            } footer: {
                Text("Pressing Esc on its own always releases the keyboard. Otherwise it releases about a second after the cat steps off.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Permissions") {
                PermissionRow(title: "Accessibility",
                              detail: "Hold back keystrokes while a cat is detected.",
                              granted: c.hasAccessibility, action: { c.requestAccessibility() })
                if c.tapFailed {
                    PermissionRow(title: "Input Monitoring",
                                  detail: "Only needed when macOS refuses Accessibility alone.",
                                  granted: c.hasInputMonitoring, action: { c.requestInputMonitoring() })
                }
                if c.tapFailed && c.hasInputMonitoring {
                    Button("Restart Paw Pause to apply permissions") { c.restartApp() }
                }
            }

            Section {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(c.diagnosticsText())
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(c.diagnosticsText(), forType: .string)
                    }
                    Button("Reset Accessibility Permission") { c.resetAccessibilityPermission() }
                }
            } header: {
                Text("Troubleshooting")
            } footer: {
                Text("If Paw Pause doesn't react, copy this and include it in your report. Reset clears Paw Pause's entry in Accessibility so you can switch it on again.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Stats") {
                LabeledContent("Times paused", value: "\(c.walksBlocked)")
                LabeledContent("Keystrokes stopped", value: "\(c.keysBlocked)")
                Button("Reset Stats") { c.resetStats() }
                    .disabled(c.walksBlocked == 0 && c.keysBlocked == 0)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: Detection

private struct DetectionSettings: View {
    @ObservedObject var c: GuardController

    var body: some View {
        Form {
            Section {
                Slider(value: $c.sensitivity, in: GuardController.thresholdRange) {
                    Text("Sensitivity")
                } minimumValueLabel: {
                    Text("Relaxed").font(.caption)
                } maximumValueLabel: {
                    Text("Sensitive").font(.caption)
                }
                LabeledContent("Current", value: "\(c.sensitivityLabel) (pauses at score \(String(format: "%.1f", c.threshold)))")
            } footer: {
                Text("Higher catches cats a keystroke or two sooner. If you type very fast and Paw Pause ever pauses you, move it towards Relaxed.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                if c.isArmed {
                    TimelineView(.periodic(from: .now, by: 0.1)) { _ in
                        LiveMeter(snapshot: c.liveSnapshot())
                    }
                } else {
                    Text("Turn on Cat Mode to try the live meter.")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Live test")
            } footer: {
                Text("Type normally and the bar should stay low. Press A S D F together and it should jump past the line. Nothing is recorded.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

private struct LiveMeter: View {
    let snapshot: DetectorSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(String(format: "Score %.1f", snapshot.score)).monospacedDigit()
                Spacer()
                if snapshot.blocking {
                    Label("Paused", systemImage: "lock.fill").foregroundStyle(.red)
                } else {
                    Text("\(snapshot.heldKeys) held").foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .font(.callout)

            GeometryReader { geo in
                let maxScore = 2.0
                let fill = min(snapshot.score / maxScore, 1)
                let mark = min(snapshot.threshold / maxScore, 1)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.15))
                    Capsule()
                        .fill(snapshot.score >= snapshot.threshold ? Color.red : Color.accentColor)
                        .frame(width: geo.size.width * fill)
                    Rectangle().fill(Color.primary)
                        .frame(width: 2)
                        .offset(x: geo.size.width * mark - 1)
                }
            }
            .frame(height: 10)
            .accessibilityElement()
            .accessibilityLabel("Score \(String(format: "%.1f", snapshot.score)) of \(String(format: "%.1f", snapshot.threshold))")

            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading),
                                GridItem(.flexible(), alignment: .leading)], spacing: 6) {
                ForEach(CatSignal.allCases) { signal in
                    let on = snapshot.firing.contains(signal)
                    HStack(spacing: 6) {
                        Circle().fill(on ? Color.red : Color.secondary.opacity(0.3))
                            .frame(width: 7, height: 7)
                        Text(signal.title)
                            .font(.caption)
                            .foregroundStyle(on ? Color.primary : Color.secondary)
                        Text(String(format: "+%.1f", signal.weight))
                            .font(.caption2).foregroundStyle(.tertiary)
                    }
                    .help(signal.detail)
                }
            }
        }
    }
}

// MARK: Apps

private struct AppsSettings: View {
    @ObservedObject var c: GuardController

    var body: some View {
        Form {
            Section {
                if c.excludedApps.isEmpty {
                    Text("No apps yet.").foregroundStyle(.secondary)
                }
                ForEach(c.excludedApps, id: \.self) { id in
                    HStack {
                        Image(nsImage: Self.icon(for: id))
                            .resizable().frame(width: 20, height: 20)
                        Text(GuardController.appName(for: id))
                        Spacer()
                        Button {
                            c.removeExcludedApp(bundleID: id)
                        } label: {
                            Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove \(GuardController.appName(for: id))")
                    }
                }
                Button("Add App…") { addApp() }
            } header: {
                Text("Don't watch in these apps")
            } footer: {
                Text("Paw Pause steps aside while one of these is in front. Handy for games that use many keys at once, or stenography software.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = true
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier { c.addExcludedApp(bundleID: id) }
        }
    }

    private static func icon(for bundleID: String) -> NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
    }
}
