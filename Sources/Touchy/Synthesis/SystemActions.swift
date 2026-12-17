import AppKit
import Carbon.HIToolbox
import CoreGraphics

/// Tier 1 system actions: public APIs only (spec §9.3).
enum SystemActions {
    /// Called on the HID thread. Key chords are posted directly; app launches hop to main.
    static func perform(_ action: GestureAction, synth: EventSynthesizer) {
        switch action {
        case .none:
            return
        case .missionControl:
            if let c = SymbolicHotkeys.chord(.missionControl) { synth.key(c.code, flags: c.flags) }
            else { runMissionControl(nil) }
        case .appExpose:
            if let c = SymbolicHotkeys.chord(.appWindows) { synth.key(c.code, flags: c.flags) }
            else { runMissionControl("2") }
        case .showDesktop:
            if let c = SymbolicHotkeys.chord(.showDesktop) { synth.key(c.code, flags: c.flags) }
            else { runMissionControl("1") }
        case .launchpad:
            DispatchQueue.main.async {
                let candidates = ["/System/Applications/Apps.app", "/System/Applications/Launchpad.app"]
                if let path = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) {
                    NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init())
                }
            }
        case .spaceLeft:
            let c = SymbolicHotkeys.chord(.spaceLeft) ?? SymbolicHotkeys.fallback[.spaceLeft]!
            synth.key(c.code, flags: c.flags)
        case .spaceRight:
            let c = SymbolicHotkeys.chord(.spaceRight) ?? SymbolicHotkeys.fallback[.spaceRight]!
            synth.key(c.code, flags: c.flags)
        case let .keyChord(code, flags, _):
            synth.key(CGKeyCode(code), flags: CGEventFlags(rawValue: flags))
        case let .launchApp(path):
            DispatchQueue.main.async {
                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: .init())
            }
        case let .shortcut(name):
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
                p.arguments = ["run", name]
                try? p.run()
            }
        }
    }

    /// `Mission Control.app` accepts 1 = show desktop, 2 = application windows.
    private static func runMissionControl(_ arg: String?) {
        DispatchQueue.global(qos: .userInitiated).async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/System/Applications/Mission Control.app/Contents/MacOS/Mission Control")
            p.arguments = arg.map { [$0] } ?? []
            try? p.run()
        }
    }
}

/// Reads the user's real keyboard shortcuts from System Settings → Keyboard → Shortcuts.
enum SymbolicHotkeys {
    enum ID: Int {
        case missionControl = 32, appWindows = 33, showDesktop = 36, spaceLeft = 79, spaceRight = 81
    }
    struct Chord { var code: CGKeyCode; var flags: CGEventFlags }

    static let fallback: [ID: Chord] = [
        .missionControl: Chord(code: 126, flags: [.maskControl, .maskSecondaryFn]),
        .appWindows: Chord(code: 125, flags: [.maskControl, .maskSecondaryFn]),
        .showDesktop: Chord(code: 103, flags: [.maskSecondaryFn]),
        .spaceLeft: Chord(code: 123, flags: [.maskControl, .maskSecondaryFn]),
        .spaceRight: Chord(code: 124, flags: [.maskControl, .maskSecondaryFn]),
    ]

    private static func entry(_ id: ID) -> [String: Any]? {
        let dict = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys")
        return dict?[String(id.rawValue)] as? [String: Any]
    }

    /// The chord bound to `id`, or nil if the user disabled that shortcut.
    static func chord(_ id: ID) -> Chord? {
        guard let e = entry(id) else { return fallback[id] } // never customized: macOS default applies
        let enabled = (e["enabled"] as? NSNumber)?.boolValue ?? true
        guard enabled else { return nil }
        guard let value = e["value"] as? [String: Any], let params = value["parameters"] as? [NSNumber], params.count >= 3,
              params[1].intValue != 65535 else { return fallback[id] }
        // The plist's modifier bits are the same as CGEventFlags'.
        return Chord(code: CGKeyCode(params[1].intValue), flags: CGEventFlags(rawValue: params[2].uint64Value))
    }

    static func isEnabled(_ id: ID) -> Bool { chord(id) != nil }
}

/// Finds layout-correct key codes (⌘+ is a different physical key on Finnish and US layouts).
/// Text Input Sources must be used on the main thread.
enum KeyLookup {
    static func keyCode(for string: String) -> CGKeyCode? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
        return data.withUnsafeBytes { raw -> CGKeyCode? in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return nil }
            for code in 0..<128 {
                var dead: UInt32 = 0
                var chars = [UniChar](repeating: 0, count: 4)
                var length = 0
                let r = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                       OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &chars)
                if r == noErr, length > 0, String(utf16CodeUnits: chars, count: length) == string { return CGKeyCode(code) }
            }
            return nil
        }
    }

    static func zoomKeys() -> ZoomKeys {
        ZoomKeys(zoomIn: keyCode(for: "=") ?? keyCode(for: "+") ?? 24,
                 zoomOut: keyCode(for: "-") ?? 27)
    }
}
