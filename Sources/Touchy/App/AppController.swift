import AppKit
import Combine
import ServiceManagement
import TouchCore

/// Central coordinator on the main thread: settings + displays + permissions → service config.
final class AppController: ObservableObject {
    let settings = AppSettings()
    let displays = DisplayManager()
    let service = TouchService()
    lazy var diagnostics = Diagnostics(ring: service.ring)

    @Published private(set) var statuses: [DeviceStatus] = []
    /// Devices seen but not used, with the reason (shown in the menu and Settings).
    @Published private(set) var ignoredDevices: [IgnoredDevice] = []
    @Published private(set) var permissionsOK = Permissions.allGranted
    @Published private(set) var frontmostBundleID = ""
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled

    private let identify = IdentifyController()
    private let calibration = CalibrationController()
    private let visualizer = VisualizerController()
    private var calibratingKey: String?
    private var promptedIdentify = Set<String>()
    private var running = false
    private var bag = Set<AnyCancellable>()
    private var statusTimer: Timer?
    private var zoomKeys = ZoomKeys(zoomIn: 24, zoomOut: 27)
    var onStateChange: (() -> Void)?

    init() {
        zoomKeys = KeyLookup.zoomKeys()
        service.onStatus = { [weak self] in self?.received($0) }
        service.onIgnored = { [weak self] list in
            guard let self, list != self.ignoredDevices else { return }
            self.ignoredDevices = list
            self.onStateChange?()
        }
        service.onLog = { [weak self] in self?.diagnostics.log($0) }
        displays.onChange = { [weak self] in
            self?.diagnostics.log("Display configuration changed: \(self?.displays.displays.map(\.name).joined(separator: ", ") ?? "")")
            self?.rebuildConfig()
        }
        diagnostics.onTouchDown = { [weak self] serial, nx, ny in
            self?.identify.touchDown(device: serial)
            self?.calibration.touchDown(device: serial, nx: nx, ny: ny)
        }
        diagnostics.onTouchesChanged = { [weak self] in self?.visualizer.update($0) }
        identify.onBind = { [weak self] serial, display in self?.bind(serial: serial, to: display) }
        identify.onFinish = { [weak self] in self?.rebuildConfig() }
        calibration.onDone = { [weak self] affine in self?.finishCalibration(affine) }

        // Any settings change → new snapshot for the HID thread.
        settings.objectWillChange
            .debounce(for: .milliseconds(50), scheduler: RunLoop.main)
            .sink { [weak self] in self?.rebuildConfig() }
            .store(in: &bag)

        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.frontmostBundleID = app?.bundleIdentifier ?? ""
            self?.rebuildConfig()
        }
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in self?.suspend("sleep") }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in self?.resume("wake") }
        ws.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.suspend("user switched out") }
        ws.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in self?.resume("user switched in") }
        frontmostBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        _ = diagnostics
    }

    // MARK: Lifecycle

    func startIfPossible() {
        permissionsOK = Permissions.allGranted
        guard Permissions.inputMonitoring, !settings.paused, !running else { onStateChange?(); return }
        running = true
        rebuildConfig()
        service.start()
        statusTimer?.invalidate()
        statusTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.service.requestStatus() }
        diagnostics.log("\(AppIdentity.name) \(AppIdentity.version) started")
        onStateChange?()
    }

    func shutdown() {
        statusTimer?.invalidate()
        service.stop() // releases every seized device
        running = false
    }

    private func suspend(_ why: String) {
        guard running else { return }
        diagnostics.log("Releasing devices (\(why))")
        shutdown()
        diagnostics.clearTouches()
    }

    private func resume(_ why: String) {
        guard !running, !settings.paused else { return }
        diagnostics.log("Re-opening devices (\(why))")
        // Give USB a moment to re-enumerate after wake.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.displays.refresh()
            self?.startIfPossible()
        }
    }

    func setPaused(_ paused: Bool) {
        settings.paused = paused
        if paused {
            suspend("paused — the panel is handed back to macOS")
        } else {
            startIfPossible()
        }
        onStateChange?()
    }

    func permissionsChanged() {
        let was = permissionsOK
        permissionsOK = Permissions.allGranted
        if permissionsOK && !was { diagnostics.log("Permissions granted") }
        if Permissions.inputMonitoring && !running { startIfPossible() }
        onStateChange?()
    }

    // MARK: Config

    var effectiveMode: PointerMode { settings.appModes[frontmostBundleID] ?? settings.tuning.mode }

    func rebuildConfig() {
        var c = ServiceConfig()
        c.tuning = settings.tuning
        c.modeOverride = settings.appModes[frontmostBundleID]
        c.captureRaw = identify.isActive || calibration.isActive
        c.visualizer = settings.visualizer
        c.recording = settings.recording
        c.actionMap = settings.actionMap
        c.userDevices = Set(settings.userDevices)
        c.quirks = QuirksTable.load()
        c.zoomKeys = zoomKeys
        if settings.nativeGestures, let p = GestureProfile.load(), NativeGestureSynthesizer.selfTest(p).ok {
            c.nativeProfile = p
        }
        for (key, binding) in settings.bindings {
            if let (g, rejectY, d) = displays.geometry(for: binding, bottomRejectMM: settings.tuning.bottomRejectMM) {
                c.devices[key] = DeviceConfig(geometry: g, bottomRejectY: rejectY, displayID: d.id)
            }
        }
        service.apply(c)
        if settings.visualizer != visualizer.isVisible {
            settings.visualizer ? visualizer.show() : visualizer.hide()
        }
        onStateChange?()
    }

    // MARK: Devices & bindings

    private func received(_ list: [DeviceStatus]) {
        let changed = list.map(\.key) != statuses.map(\.key) || list.map(\.bound) != statuses.map(\.bound)
            || list.map(\.seized) != statuses.map(\.seized)
        statuses = list
        for s in list {
            diagnostics.deviceHeaders[s.serial] = TTrace(name: s.name, vendorID: Int(s.vidpid.prefix(4), radix: 16) ?? 0,
                                                        productID: Int(s.vidpid.suffix(4), radix: 16) ?? 0,
                                                        descriptor: TTrace.bytes(fromHex: Substring(s.descriptorHex)) ?? [])
            guard settings.bindings[s.key] == nil else { continue }
            if let guess = displays.guess(manufacturer: s.manufacturer, product: s.product) {
                settings.bindings[s.key] = DisplayBinding(display: guess.key, tentative: true)
                diagnostics.log("Tentatively bound \(s.name) → \(guess.name). Use “Identify Displays…” if that's wrong.")
            } else if !promptedIdentify.contains(s.key) && !identify.isActive {
                promptedIdentify.insert(s.key)
                diagnostics.log("\(s.name) isn't bound to a display yet — starting Identify.")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.startIdentify() }
            }
        }
        if changed { onStateChange?() }
    }

    func bindingName(for s: DeviceStatus) -> String? {
        guard let b = settings.bindings[s.key] else { return nil }
        return displays.resolve(b.display)?.name ?? "\(b.display.name) (disconnected)"
    }

    private func bind(serial: UInt32, to display: DisplayInfo) {
        guard let s = statuses.first(where: { $0.serial == serial }) else { return }
        var b = settings.bindings[s.key] ?? DisplayBinding(display: display.key)
        if b.display != display.key { b.calibration = .identity }
        b.display = display.key
        b.tentative = false
        settings.bindings[s.key] = b
        diagnostics.log("Bound \(s.name) → \(display.name)")
    }

    func startIdentify() {
        guard !statuses.isEmpty else {
            diagnostics.log("Identify: no touch device connected")
            return
        }
        var devices: [UInt32: String] = [:]
        // Mouse-emulation siblings share the key with their digitizer: bind one per key.
        var seen = Set<String>()
        for s in statuses where !seen.contains(s.key) { seen.insert(s.key); devices[s.serial] = s.name }
        identify.start(displays: displays.displays, devices: devices)
        rebuildConfig()
    }

    func startCalibration(_ s: DeviceStatus) {
        guard let b = settings.bindings[s.key], let d = displays.resolve(b.display) else { return }
        calibratingKey = s.key
        settings.bindings[s.key]?.calibration = .identity
        calibration.start(device: s.serial, display: d)
        rebuildConfig()
    }

    private func finishCalibration(_ affine: Affine2D?) {
        if let key = calibratingKey, let affine {
            settings.bindings[key]?.calibration = affine
            diagnostics.log("Calibration saved")
        }
        calibratingKey = nil
        rebuildConfig()
    }

    func resetCalibration(_ s: DeviceStatus) { settings.bindings[s.key]?.calibration = .identity }
    /// The user confirms an unrecognised device is a touch screen.
    func useAsTouchscreen(_ key: String) {
        guard !settings.userDevices.contains(key) else { return }
        settings.userDevices.append(key)
        diagnostics.log("Using \(ignoredDevices.first { $0.key == key }?.name ?? key) as a touch screen (user choice)")
    }

    func unbind(_ s: DeviceStatus) { settings.bindings[s.key] = nil; promptedIdentify.insert(s.key) }

    // MARK: Recording / export / login item / uninstall

    func setRecording(_ on: Bool) {
        if on {
            diagnostics.startRecording()
            settings.recording = true
        } else {
            settings.recording = false
            let dir = AppIdentity.supportDirectory.appendingPathComponent("Recordings")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                let files = self?.diagnostics.stopRecording(into: dir) ?? []
                self?.diagnostics.log("Saved \(files.count) recording(s) to \(dir.path)")
                if !files.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(files) }
            }
        }
    }

    func exportDiagnostics() {
        if let zip = diagnostics.exportBundle(statuses: statuses, settings: settings, displays: displays.displays) {
            NSWorkspace.shared.activateFileViewerSelecting([zip])
        }
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            diagnostics.log("Login item: \(error.localizedDescription)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func relaunch() {
        let path = Bundle.main.bundlePath
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 0.7; /usr/bin/open \"\(path)\""]
        try? p.run()
        NSApp.terminate(nil)
    }

    func uninstall() {
        let alert = NSAlert()
        alert.messageText = "Uninstall \(AppIdentity.name)?"
        alert.informativeText = "This releases the touch panel, removes the login item, deletes \(AppIdentity.name)'s settings and recordings, resets its permissions and moves the app to the Trash."
        alert.addButton(withTitle: "Uninstall")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        shutdown()
        try? SMAppService.mainApp.unregister()
        UserDefaults.standard.removePersistentDomain(forName: AppIdentity.bundleID)
        try? FileManager.default.removeItem(at: AppIdentity.supportDirectory)
        for service in ["Accessibility", "ListenEvent", "PostEvent"] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            p.arguments = ["reset", service, AppIdentity.bundleID]
            try? p.run()
            p.waitUntilExit()
        }
        NSWorkspace.shared.recycle([Bundle.main.bundleURL]) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

/// Data-driven per-device overrides (spec §6.6). Bundled file + optional user file.
enum QuirksTable {
    struct File: Codable { var devices: [DeviceQuirks] }
    static var userURL: URL { AppIdentity.supportDirectory.appendingPathComponent("quirks.json") }

    static func load() -> [DeviceQuirks] {
        var out: [DeviceQuirks] = []
        for url in [Bundle.main.url(forResource: "quirks", withExtension: "json"), userURL].compactMap({ $0 }) {
            if let data = try? Data(contentsOf: url), let f = try? JSONDecoder().decode(File.self, from: data) {
                out += f.devices
            }
        }
        return out
    }
}
