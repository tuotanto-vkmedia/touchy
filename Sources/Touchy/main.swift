import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: AppController!
    private var menu: StatusMenu!
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller = AppController()
        menu = StatusMenu(app: controller)
        menu.openSettings = { [weak self] in self?.showSettings() }
        menu.openOnboarding = { [weak self] in self?.showOnboarding() }
        controller.onStateChange = { [weak self] in self?.menu.refreshIcon() }

        installSignalHandlers()
        // Register with Input Monitoring right away, so Touchy is already in the
        // Settings list (switched off) when the user gets there.
        Permissions.requestInputMonitoring()
        controller.startIfPossible()
        if !Permissions.allGranted || !controller.settings.onboardingDone {
            showOnboarding()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.shutdown() // release seized devices
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    /// SIGTERM / SIGINT / SIGHUP → orderly quit, so the seize is released. (If the process
    /// crashes outright, the kernel closes our IOHIDDevice handles and the panel reverts.)
    private func installSignalHandlers() {
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { NSApp.terminate(nil) }
            src.resume()
            signalSources.append(src)
        }
        atexit { /* devices are closed in applicationWillTerminate; the kernel covers abnormal exits */ }
    }

    private func showSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
                             styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "\(AppIdentity.name) Settings"
            w.contentView = NSHostingView(rootView: SettingsView(app: controller))
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    private func showOnboarding() {
        if onboardingWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 420),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = AppIdentity.name
            w.contentView = NSHostingView(rootView: OnboardingView(app: controller) { [weak self] in
                self?.controller.settings.onboardingDone = true
                self?.onboardingWindow?.close()
            })
            w.isReleasedWhenClosed = false
            w.center()
            onboardingWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        onboardingWindow?.makeKeyAndOrderFront(nil)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
