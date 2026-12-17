import AppKit
import ApplicationServices
import IOKit.hid

/// The two TCC permissions Touchy needs. Both are tied to the app's code signature,
/// so a re-signed build with a different identity asks again.
enum Permissions {
    /// Input Monitoring: read the touch panel's HID reports.
    static var inputMonitoring: Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted || CGPreflightListenEventAccess()
    }

    /// Accessibility: post mouse, scroll and key events.
    static var accessibility: Bool {
        AXIsProcessTrusted() || CGPreflightPostEventAccess()
    }

    static var allGranted: Bool { inputMonitoring && accessibility }

    /// Makes macOS add Touchy to the Input Monitoring list and show its prompt.
    ///
    /// IOHIDRequestAccess alone is not reliable: on recent macOS it can return without
    /// registering the app, and the list only gains an entry once the app actually tries to
    /// read input. So we use every path that registers it: both request APIs, and a
    /// short-lived attempt to open the keyboard HID devices (which goes through the same
    /// Input Monitoring check as the touch panel). Nothing is read; the manager is closed at once.
    static func requestInputMonitoring() {
        guard !inputMonitoring else { return }
        _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        _ = CGRequestListenEventAccess()
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let match: [String: Any] = [kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
                                    kIOHIDDeviceUsageKey: kHIDUsage_GD_Keyboard]
        IOHIDManagerSetDeviceMatching(manager, match as CFDictionary)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    /// Shows the running app in Finder, for dragging it into the Settings list with "+"
    /// if macOS still doesn't list it on its own.
    static func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    static func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        _ = CGRequestPostEventAccess()
    }

    static func openInputMonitoringSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
    }

    static func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    private static func open(_ s: String) {
        if let url = URL(string: s) { NSWorkspace.shared.open(url) }
    }
}
