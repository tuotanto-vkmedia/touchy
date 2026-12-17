import SwiftUI
import AppKit
import TouchCore

// MARK: - Gestures

struct GesturesTab: View {
    @ObservedObject var settings: AppSettings
    @State private var recordingFor: SystemGesture?
    @State private var monitor: Any?

    var body: some View {
        Form {
            Section {
                GestureTestPad().frame(height: 110)
            } header: {
                Text("Test area")
            } footer: {
                Text("Touch here to see what \(AppIdentity.name) sends: taps, scrolls (with phase), pinches and clicks.")
            }
            Section("One and two fingers") {
                Toggle("Momentum after a flick", isOn: $settings.tuning.momentumEnabled)
                Toggle("Invert scroll direction", isOn: $settings.tuning.invertScroll)
                Toggle("Three-finger drag (instead of 3-finger swipes)", isOn: $settings.tuning.threeFingerDrag)
            }
            Section("Multi-finger actions") {
                ForEach(SystemGesture.allCases, id: \.self) { g in
                    HStack {
                        Text(g.title).frame(width: 170, alignment: .leading)
                        Spacer()
                        if recordingFor == g {
                            Text("Press a key combination…").foregroundStyle(.tint)
                            Button("Cancel") { stopRecording() }
                        } else {
                            Menu(settings.action(for: g).title) {
                                ForEach(GestureAction.presets, id: \.self) { a in
                                    Button(a.title) { settings.actions[g.rawValue] = a }
                                }
                                Divider()
                                Button("Key combination…") { startRecording(g) }
                                Button("Open app…") { chooseApp(g) }
                                Button("Run Shortcut…") { askShortcut(g) }
                            }
                            .frame(width: 230)
                        }
                    }
                }
                Button("Restore defaults") {
                    settings.actions = Dictionary(uniqueKeysWithValues: GestureAction.defaults.map { ($0.key.rawValue, $0.value) })
                }
            }
            Section {
                ShortcutsStatus()
            } header: {
                Text("System shortcuts")
            }
        }
        .formStyle(.grouped)
    }

    private func startRecording(_ g: SystemGesture) {
        stopRecording()
        recordingFor = g
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            let flags = e.modifierFlags.intersection([.command, .option, .control, .shift, .function])
            var label = ""
            if flags.contains(.control) { label += "⌃" }
            if flags.contains(.option) { label += "⌥" }
            if flags.contains(.shift) { label += "⇧" }
            if flags.contains(.command) { label += "⌘" }
            label += (e.charactersIgnoringModifiers ?? "?").uppercased()
            settings.actions[g.rawValue] = .keyChord(keyCode: Int(e.keyCode), flags: UInt64(flags.rawValue), label: label)
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        recordingFor = nil
    }

    private func chooseApp(_ g: SystemGesture) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        if panel.runModal() == .OK, let url = panel.url { settings.actions[g.rawValue] = .launchApp(path: url.path) }
    }

    private func askShortcut(_ g: SystemGesture) {
        let alert = NSAlert()
        alert.messageText = "Run which Shortcut?"
        alert.informativeText = "Type the exact name from the Shortcuts app."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty {
            settings.actions[g.rawValue] = .shortcut(name: field.stringValue)
        }
    }
}

struct ShortcutsStatus: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            row("Mission Control (⌃↑)", SymbolicHotkeys.isEnabled(.missionControl))
            row("Application windows (⌃↓)", SymbolicHotkeys.isEnabled(.appWindows))
            row("Move left a space (⌃←)", SymbolicHotkeys.isEnabled(.spaceLeft))
            row("Move right a space (⌃→)", SymbolicHotkeys.isEnabled(.spaceRight))
            if !SymbolicHotkeys.isEnabled(.spaceLeft) || !SymbolicHotkeys.isEnabled(.spaceRight) {
                Button("Open Keyboard Shortcuts…") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension?Shortcuts")!)
                }
                Text("Turn on Mission Control → “Move left/right a space” so 3-finger swipes can switch Spaces.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    private func row(_ title: String, _ on: Bool) -> some View {
        HStack {
            Image(systemName: on ? "checkmark.circle.fill" : "xmark.circle").foregroundStyle(on ? .green : .orange)
            Text(title)
        }
    }
}

/// A view that shows the events it receives — the gesture "live preview" area.
struct GestureTestPad: NSViewRepresentable {
    final class PadView: NSView {
        let label = NSTextField(labelWithString: "Touch me")
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.cornerRadius = 10
            layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
            label.font = .monospacedSystemFont(ofSize: 13, weight: .medium)
            label.alignment = .center
            label.translatesAutoresizingMaskIntoConstraints = false
            addSubview(label)
            NSLayoutConstraint.activate([label.centerXAnchor.constraint(equalTo: centerXAnchor), label.centerYAnchor.constraint(equalTo: centerYAnchor)])
        }
        required init?(coder: NSCoder) { fatalError() }
        private func show(_ s: String) { label.stringValue = s }
        override func mouseDown(with e: NSEvent) { show("left click ×\(e.clickCount)") }
        override func mouseDragged(with e: NSEvent) { show("left drag") }
        override func rightMouseDown(with e: NSEvent) { show("right click") }
        override func scrollWheel(with e: NSEvent) {
            let phase = e.momentumPhase != [] ? "momentum" : (e.phase.contains(.began) ? "began" : e.phase.contains(.ended) ? "ended" : "changed")
            show(String(format: "scroll %@ %.0f, %.0f%@", phase, e.scrollingDeltaX, e.scrollingDeltaY, e.hasPreciseScrollingDeltas ? " (precise)" : ""))
        }
        override func magnify(with e: NSEvent) { show(String(format: "magnify %.3f", e.magnification)) }
        override func rotate(with e: NSEvent) { show(String(format: "rotate %.1f°", e.rotation)) }
        override func smartMagnify(with e: NSEvent) { show("smart magnify") }
    }
    func makeNSView(context: Context) -> PadView { PadView() }
    func updateNSView(_ v: PadView, context: Context) {}
}

// MARK: - Advanced

struct AdvancedTab: View {
    @ObservedObject var settings: AppSettings
    @State private var selfTest = ""

    var body: some View {
        Form {
            Section("Taps and presses") {
                slider("Tap slop", $settings.tuning.tapSlop, 2...30, "pt")
                slider("Max tap duration", $settings.tuning.tapMaxDuration, 0.1...0.6, "s")
                slider("Double-tap interval", $settings.tuning.multiTapInterval, 0.15...0.6, "s")
                slider("Double-tap distance", $settings.tuning.multiTapDistance, 8...60, "pt")
                slider("Long-press delay", $settings.tuning.longPressDelay, 0.2...1.2, "s")
            }
            Section("Scrolling and momentum") {
                slider("Scroll speed", $settings.tuning.scrollSpeed, 0.3...3, "×")
                slider("Deceleration per ms", $settings.tuning.momentumDecelerationPerMs, 0.990...0.9995, "", digits: 4)
                slider("Momentum start velocity", $settings.tuning.momentumStartVelocity, 10...400, "pt/s")
                slider("Velocity window", $settings.tuning.velocityWindow, 0.02...0.15, "s")
            }
            Section("Multi-finger") {
                slider("Two-finger pan threshold", $settings.tuning.twoFingerPanThreshold, 4...40, "pt")
                slider("Pinch threshold", $settings.tuning.pinchThreshold, 0.02...0.3, "", digits: 2)
                slider("Rotate threshold", $settings.tuning.rotateThreshold, 3...40, "°")
                slider("Swipe threshold", $settings.tuning.swipeThreshold, 20...200, "pt")
            }
            Section("Palm rejection") {
                slider("Palm size (fraction of panel)", $settings.tuning.palmSizeFraction, 0.03...0.5, "", digits: 2)
                slider("Ignore new touches near the bottom", $settings.tuning.bottomRejectMM, 0...60, "mm")
            }
            Section {
                Toggle("Native gestures (experimental)", isOn: $settings.nativeGestures)
                Text(selfTest).font(.caption).foregroundStyle(.secondary)
                Button("Run self-test") { runSelfTest() }
            } header: {
                Text("Tier 2 gestures")
            } footer: {
                Text("Smooth pinch-zoom and rotate using undocumented macOS gesture events, replayed from a profile captured on this Mac. Capture one in Terminal:\n\(Bundle.main.bundlePath)/Contents/MacOS/touchy-cli capture-gestures\nthen pinch and rotate on a Mac trackpad. Without a valid profile, pinch uses ⌘+ / ⌘−.")
            }
            Button("Reset all tuning to defaults") { settings.resetTuning() }
        }
        .formStyle(.grouped)
        .onAppear { runSelfTest() }
    }

    private func runSelfTest() {
        guard let p = GestureProfile.load() else { selfTest = "No gesture profile captured yet."; return }
        selfTest = NativeGestureSynthesizer.selfTest(p).message
    }

    private func slider(_ title: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ unit: String, digits: Int = 2) -> some View {
        HStack {
            Text(title).frame(width: 230, alignment: .leading)
            Slider(value: value, in: range)
            Text(String(format: "%.\(digits)f", value.wrappedValue) + (unit.isEmpty ? "" : " \(unit)"))
                .font(.caption.monospacedDigit()).frame(width: 80, alignment: .trailing)
        }
    }
}

// MARK: - Diagnostics

struct DiagnosticsTab: View {
    @ObservedObject var app: AppController
    @ObservedObject var diagnostics: Diagnostics
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            Section("Performance (our code, per HID report)") {
                LabeledContent("p50", value: String(format: "%.0f µs", diagnostics.p50))
                LabeledContent("p99", value: String(format: "%.0f µs", diagnostics.p99))
                LabeledContent("max", value: String(format: "%.0f µs", diagnostics.maxLatency))
                ForEach(app.statuses) { s in
                    LabeledContent(s.name, value: "\(Int(s.reportRate.rounded())) Hz, \(s.partialFrames) incomplete frames")
                }
            }
            Section("Bug reports") {
                Toggle("Record session (raw reports)", isOn: Binding(get: { settings.recording }, set: { app.setRecording($0) }))
                HStack {
                    Button("Export diagnostics…") { app.exportDiagnostics() }
                    Button("Open recordings folder") {
                        let dir = AppIdentity.supportDirectory.appendingPathComponent("Recordings")
                        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(dir)
                    }
                }
                Text("Export writes a .zip to your Desktop with the log, device descriptors, settings and recent recordings.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Log") {
                ScrollView {
                    Text(diagnostics.logLines.suffix(200).joined(separator: "\n"))
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 160)
            }
        }
        .formStyle(.grouped)
    }
}
