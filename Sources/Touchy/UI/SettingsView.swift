import SwiftUI
import AppKit
import TouchyHID
import TouchCore

struct SettingsView: View {
    @ObservedObject var app: AppController
    var body: some View {
        TabView {
            DevicesTab(app: app, settings: app.settings).tabItem { Label("Devices", systemImage: "display.2") }
            GesturesTab(settings: app.settings).tabItem { Label("Gestures", systemImage: "hand.draw") }
            AppsTab(settings: app.settings).tabItem { Label("Apps", systemImage: "app.badge") }
            AdvancedTab(settings: app.settings).tabItem { Label("Advanced", systemImage: "slider.horizontal.3") }
            DiagnosticsTab(app: app, diagnostics: app.diagnostics, settings: app.settings).tabItem { Label("Diagnostics", systemImage: "stethoscope") }
            GeneralTab(app: app, settings: app.settings).tabItem { Label("General", systemImage: "gearshape") }
        }
        .frame(width: 720, height: 560)
    }
}

// MARK: - Devices

struct DevicesTab: View {
    @ObservedObject var app: AppController
    @ObservedObject var settings: AppSettings
    @State private var candidates: [HIDDeviceInfo] = []

    var body: some View {
        Form {
            Section {
                if app.statuses.isEmpty {
                    Text(settings.paused ? "Paused." : "No touch monitor found. Plug in the panel's USB cable (video alone isn't enough).")
                        .foregroundStyle(.secondary)
                }
                ForEach(app.statuses) { s in deviceRow(s) }
            } header: {
                HStack {
                    Text("Touch devices")
                    Spacer()
                    Button("Identify Displays…") { app.startIdentify() }
                }
            }
            Section("Displays") {
                ForEach(app.displays.displays) { d in
                    Text(d.summary + (d.isBuiltin ? " (built-in)" : "")).font(.callout)
                }
            }
            Section {
                ForEach(candidates, id: \.registryID) { c in
                    HStack {
                        Text("\(c.displayName) [\(c.vidpid)]")
                        Spacer()
                        if settings.userDevices.contains(c.key) {
                            Button("Stop using") { settings.userDevices.removeAll { $0 == c.key } }
                        } else {
                            Button("Use as touch screen") { settings.userDevices.append(c.key) }
                        }
                    }
                }
                if candidates.isEmpty { Text("None found.").foregroundStyle(.secondary) }
            } header: {
                Text("Other absolute pointing devices")
            } footer: {
                Text("Some panels only offer mouse emulation. Only enable a device here if it is a touch screen — a real mouse would stop working normally.")
            }
        }
        .formStyle(.grouped)
        .onAppear { scanCandidates() }
    }

    private func deviceRow(_ s: DeviceStatus) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Image(systemName: s.opened ? (s.seized ? "checkmark.seal.fill" : "exclamationmark.triangle.fill") : "xmark.octagon.fill")
                    .foregroundStyle(s.opened ? (s.seized ? .green : .orange) : .red)
                Text(s.name).font(.headline)
                Text(s.vidpid).font(.caption.monospaced()).foregroundStyle(.secondary)
                Spacer()
                Text(s.kind).font(.caption).padding(.horizontal, 6).padding(.vertical, 2).background(.quaternary, in: Capsule())
            }
            Text("→ \(app.bindingName(for: s) ?? "not bound")" + (settings.bindings[s.key]?.tentative == true ? " (guessed)" : "")
                 + (settings.bindings[s.key]?.calibration.isIdentity == false ? " · calibrated" : ""))
            Text("Contacts: \(s.contactMax.map(String.init) ?? "?") · \(Int(s.reportRate.rounded())) Hz · \(s.seized ? "seized" : (s.opened ? "shared with macOS" : String(format: "open failed 0x%08x", UInt32(bitPattern: s.openError)))) · \(s.inputMode)")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Calibrate…") { app.startCalibration(s) }.disabled(settings.bindings[s.key] == nil)
                Button("Reset calibration") { app.resetCalibration(s) }.disabled(settings.bindings[s.key]?.calibration.isIdentity ?? true)
                Button("Unbind") { app.unbind(s) }.disabled(settings.bindings[s.key] == nil)
            }
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }

    private func scanCandidates() {
        let inUse = Set(app.statuses.map(\.id))
        candidates = HIDMatching.copyDevices([[kIOHIDDeviceUsagePageKey: 0x01, kIOHIDDeviceUsageKey: 0x02]])
            .map(HIDDeviceInfo.init)
            .filter { info in
                guard !inUse.contains(info.registryID), !info.descriptor.isEmpty,
                      let d = try? DescriptorParser.parse(info.descriptor) else { return false }
                return ReportLayout.build(from: d).hasAbsoluteMouseReports
            }
    }
}

// MARK: - Apps

struct AppsTab: View {
    @ObservedObject var settings: AppSettings
    var body: some View {
        Form {
            Section {
                ForEach(settings.appModes.keys.sorted(), id: \.self) { id in
                    HStack {
                        Text(appName(id)).frame(minWidth: 180, alignment: .leading)
                        Text(id).font(.caption.monospaced()).foregroundStyle(.secondary)
                        Spacer()
                        Picker("", selection: Binding(get: { settings.appModes[id] ?? .directPress },
                                                      set: { settings.appModes[id] = $0 })) {
                            Text("iOS-style").tag(PointerMode.iosStyle)
                            Text("Direct press").tag(PointerMode.directPress)
                        }
                        .labelsHidden().frame(width: 140)
                        Button { settings.appModes[id] = nil } label: { Image(systemName: "minus.circle") }.buttonStyle(.borderless)
                    }
                }
                HStack {
                    Menu("Add running app") {
                        ForEach(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }, id: \.processIdentifier) { a in
                            Button(a.localizedName ?? a.bundleIdentifier!) { settings.appModes[a.bundleIdentifier!] = .directPress }
                        }
                    }
                    Button("Choose app…") { chooseApp() }
                }
            } header: {
                Text("Per-app pointer mode")
            } footer: {
                Text("Direct press sends mouse-down on touch and drags like a mouse — best for drawing apps, DAWs, lighting consoles and video timelines. The mode switches when the app comes to the front.")
            }
        }
        .formStyle(.grouped)
    }

    private func appName(_ id: String) -> String {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return id
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier {
            settings.appModes[id] = .directPress
        }
    }
}

// MARK: - General

struct GeneralTab: View {
    @ObservedObject var app: AppController
    @ObservedObject var settings: AppSettings
    var body: some View {
        Form {
            Section("Behaviour") {
                Picker("Default mode", selection: $settings.tuning.mode) {
                    Text("iOS-style — drag scrolls, long-press then drag = mouse drag").tag(PointerMode.iosStyle)
                    Text("Direct press — touch = mouse down, drag = mouse drag").tag(PointerMode.directPress)
                }
                Toggle("Long-press = right-click", isOn: $settings.tuning.longPressIsRightClick)
                Toggle("Show touch indicators (visualizer)", isOn: $settings.visualizer)
                Toggle("Launch at login", isOn: Binding(get: { app.launchAtLogin }, set: { app.setLaunchAtLogin($0) }))
            }
            Section("Permissions") {
                LabeledContent("Input Monitoring", value: Permissions.inputMonitoring ? "Granted" : "Not granted")
                LabeledContent("Accessibility", value: Permissions.accessibility ? "Granted" : "Not granted")
                HStack {
                    Button("Input Monitoring Settings…") { Permissions.requestInputMonitoring(); Permissions.openInputMonitoringSettings() }
                    Button("Accessibility Settings…") { Permissions.openAccessibilitySettings() }
                }
            }
            Section("About") {
                LabeledContent("Version", value: AppIdentity.version)
                LabeledContent("HID thread", value: app.service.isRealtime ? "real-time (time-constraint)" : "user-interactive")
                HStack {
                    Spacer()
                    Button("Uninstall \(AppIdentity.name)…", role: .destructive) { app.uninstall() }
                }
            }
        }
        .formStyle(.grouped)
    }
}
