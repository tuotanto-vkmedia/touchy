import AppKit
import TouchCore

/// Menu-bar icon + menu (spec §12). ⌥-click the icon toggles pause.
final class StatusMenu: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()
    private unowned let app: AppController
    var openSettings: () -> Void = {}
    var openOnboarding: () -> Void = {}

    init(app: AppController) {
        self.app = app
        super.init()
        menu.delegate = self
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        refreshIcon()
    }

    func refreshIcon() {
        let (symbol, alpha, tip): (String, CGFloat, String)
        if !app.permissionsOK {
            (symbol, alpha, tip) = ("exclamationmark.triangle", 1, "\(AppIdentity.name): needs permission")
        } else if app.settings.paused {
            (symbol, alpha, tip) = ("hand.point.up.left", 0.4, "\(AppIdentity.name): paused")
        } else if app.statuses.isEmpty {
            (symbol, alpha, tip) = ("hand.point.up.left", 0.7, "\(AppIdentity.name): no touch device")
        } else {
            (symbol, alpha, tip) = ("hand.point.up.left.fill", 1, "\(AppIdentity.name): active")
        }
        let img = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
        img?.isTemplate = true
        item.button?.image = img
        item.button?.alphaValue = alpha
        item.button?.toolTip = tip
    }

    @objc private func clicked() {
        if NSEvent.modifierFlags.contains(.option) {
            app.setPaused(!app.settings.paused)
            return
        }
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if !app.permissionsOK {
            add("Grant Permissions…", #selector(onboarding))
            menu.addItem(.separator())
        }
        if app.statuses.isEmpty && app.ignoredDevices.isEmpty {
            menu.addItem(disabled(app.settings.paused ? "Paused" : "No touch monitor connected"))
            if !app.settings.paused { menu.addItem(disabled("    Is the monitor's touch USB cable plugged in?")) }
        }
        var seen = Set<String>()
        for s in app.statuses where !seen.contains(s.key) {
            seen.insert(s.key)
            let target = app.bindingName(for: s)
            let mark = !s.opened ? " ⚠︎ not opened" : (target == nil ? " — not bound" : " ✓")
            menu.addItem(disabled("\(s.name) → \(target ?? "?")\(mark)"))
            if s.opened && !s.seized { menu.addItem(disabled("    Not seized: macOS also reads this panel")) }
            menu.addItem(disabled("    " + Self.dataStatus(app.statuses.filter { $0.key == s.key })))
        }
        for d in app.ignoredDevices {
            menu.addItem(disabled("Found, not used: \(d.name) [\(d.vidpid)]"))
            menu.addItem(disabled("    Because \(d.reason)"))
            if d.canUse {
                let mi = add("    Use \(d.name) as Touchscreen", #selector(useDevice(_:)))
                mi.representedObject = d.key
            }
        }
        if !app.statuses.isEmpty {
            menu.addItem(disabled("Latency: \(app.diagnostics.latencySummary)"))
        }
        menu.addItem(.separator())
        let pause = add(app.settings.paused ? "Resume Touch" : "Pause Touch", #selector(togglePause))
        pause.toolTip = "⌥-click the menu-bar icon to toggle"
        menu.addItem(.separator())
        add("Identify Displays…", #selector(identify))
        let calib = NSMenuItem(title: "Calibrate…", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for s in app.statuses where app.settings.bindings[s.key] != nil && !s.kind.contains("mouse") {
            let mi = NSMenuItem(title: s.name, action: #selector(calibrate(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = s.key
            sub.addItem(mi)
        }
        if sub.items.isEmpty { sub.addItem(disabled("Bind a device first")) }
        calib.submenu = sub
        menu.addItem(calib)
        let viz = add("Touch Visualizer", #selector(toggleVisualizer))
        viz.state = app.settings.visualizer ? .on : .off
        menu.addItem(.separator())
        menu.addItem(disabled("Mode" + (app.settings.appModes[app.frontmostBundleID] != nil ? " (app override active)" : "")))
        let ios = add("iOS-style (drag scrolls)", #selector(modeIOS))
        ios.state = app.settings.tuning.mode == .iosStyle ? .on : .off
        let direct = add("Direct press (drag = mouse drag)", #selector(modeDirect))
        direct.state = app.settings.tuning.mode == .directPress ? .on : .off
        menu.addItem(.separator())
        add("Settings…", #selector(settings), key: ",")
        add("Quit \(AppIdentity.name)", #selector(quit), key: "q")
    }

    @discardableResult
    private func add(_ title: String, _ sel: Selector, key: String = "") -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        mi.target = self
        menu.addItem(mi)
        return mi
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        mi.isEnabled = false
        return mi
    }

    @objc private func togglePause() { app.setPaused(!app.settings.paused) }
    @objc private func identify() { app.startIdentify() }
    @objc private func useDevice(_ sender: NSMenuItem) {
        if let key = sender.representedObject as? String { app.useAsTouchscreen(key) }
    }

    /// Where the chain stops, in plain words: no data → undecodable data → touches arriving.
    static func dataStatus(_ interfaces: [DeviceStatus]) -> String {
        guard let first = interfaces.first else { return "" }
        guard let opened = interfaces.first(where: \.opened) else {
            return String(format: "Couldn't open the device (error 0x%08x)", UInt32(bitPattern: first.openError))
        }
        var s = opened
        s.reports = interfaces.reduce(0) { $0 + $1.reports }
        s.decoded = interfaces.reduce(0) { $0 + $1.decoded }
        s.frames = interfaces.reduce(0) { $0 + $1.frames }
        if s.reports == 0 { return "No data from the panel yet. Touch the screen." }
        if s.decoded == 0 { return "Panel sends \(s.reports) reports, but none are touch data Touchy understands" }
        if s.frames == 0 { return "Reports arrive (\(s.decoded)), but no finger has been detected yet" }
        return "Receiving touches ✓ (\(s.frames) frames)"
    }
    @objc private func calibrate(_ sender: NSMenuItem) {
        if let key = sender.representedObject as? String, let s = app.statuses.first(where: { $0.key == key }) {
            app.startCalibration(s)
        }
    }
    @objc private func toggleVisualizer() { app.settings.visualizer.toggle() }
    @objc private func modeIOS() { app.settings.tuning.mode = .iosStyle }
    @objc private func modeDirect() { app.settings.tuning.mode = .directPress }
    @objc private func settings() { openSettings() }
    @objc private func onboarding() { openOnboarding() }
    @objc private func quit() { NSApp.terminate(nil) }
}
