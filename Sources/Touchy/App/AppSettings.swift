import Foundation
import Combine
import TouchCore

/// The app's name lives here and only here (spec §0). Rename = change this + Scripts/config.sh.
enum AppIdentity {
    static let name = "Touchy"
    static let defaultBundleID = "fi.vkmedia.touchy"
    static var bundleID: String { Bundle.main.bundleIdentifier ?? defaultBundleID }
    static var version: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "dev"
    }
    /// Stamped into eventSourceUserData of every event we post.
    static let eventTag: Int64 = 0x54434859 // "TCHY"
    static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

/// What a multi-finger gesture does. User-remappable in Settings → Gestures.
enum GestureAction: Codable, Hashable {
    case none
    case missionControl
    case appExpose
    case launchpad
    case showDesktop
    case spaceLeft
    case spaceRight
    case keyChord(keyCode: Int, flags: UInt64, label: String)
    case launchApp(path: String)
    case shortcut(name: String)

    var title: String {
        switch self {
        case .none: "Nothing"
        case .missionControl: "Mission Control"
        case .appExpose: "App Exposé"
        case .launchpad: "Launchpad / Apps"
        case .showDesktop: "Show Desktop"
        case .spaceLeft: "Move left a space"
        case .spaceRight: "Move right a space"
        case .keyChord(_, _, let label): "Keys: \(label)"
        case .launchApp(let path): "Open \(URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent)"
        case .shortcut(let name): "Shortcut: \(name)"
        }
    }

    static let presets: [GestureAction] = [.none, .missionControl, .appExpose, .launchpad, .showDesktop, .spaceLeft, .spaceRight]

    static let defaults: [SystemGesture: GestureAction] = [
        .threeSwipeUp: .missionControl, .threeSwipeDown: .appExpose,
        .threeSwipeLeft: .spaceRight, .threeSwipeRight: .spaceLeft, // fingers left → the space on the right slides in
        .fourSwipeUp: .missionControl, .fourSwipeDown: .appExpose,
        .fourSwipeLeft: .spaceRight, .fourSwipeRight: .spaceLeft,
        .fourPinch: .launchpad, .fourSpread: .showDesktop,
    ]
}

/// Persisted binding of one touch device to one display (by EDID identity, never CGDirectDisplayID).
struct DisplayBinding: Codable, Equatable {
    var display: DisplayKey
    var calibration: Affine2D = .identity
    var tentative = false
}

struct DisplayKey: Codable, Hashable {
    var vendor: UInt32
    var model: UInt32
    var serial: UInt32
    var uuid: String
    var name: String
}

final class AppSettings: ObservableObject {
    private let defaults = UserDefaults.standard

    @Published var tuning: GestureTuning { didSet { save(tuning, "tuning") } }
    @Published var appModes: [String: PointerMode] { didSet { save(appModes, "appModes") } }
    @Published var actions: [String: GestureAction] { didSet { save(actions, "actions") } }
    @Published var bindings: [String: DisplayBinding] { didSet { save(bindings, "bindings") } }
    @Published var userDevices: [String] { didSet { save(userDevices, "userDevices") } }
    @Published var nativeGestures: Bool { didSet { defaults.set(nativeGestures, forKey: "nativeGestures") } }
    @Published var visualizer: Bool { didSet { defaults.set(visualizer, forKey: "visualizer") } }
    @Published var perfHUD: Bool { didSet { defaults.set(perfHUD, forKey: "perfHUD") } }
    @Published var onboardingDone: Bool { didSet { defaults.set(onboardingDone, forKey: "onboardingDone") } }
    // Transient
    @Published var paused = false
    @Published var recording = false

    init() {
        tuning = defaults.data(forKey: "tuning").map(GestureTuning.decodeLenient) ?? GestureTuning()
        appModes = Self.load("appModes", defaults) ?? [
            "com.apple.logic10": .directPress,
            "com.blackmagic-design.DaVinciResolve": .directPress,
        ]
        actions = Self.load("actions", defaults) ?? Dictionary(uniqueKeysWithValues: GestureAction.defaults.map { ($0.key.rawValue, $0.value) })
        bindings = Self.load("bindings", defaults) ?? [:]
        userDevices = Self.load("userDevices", defaults) ?? []
        nativeGestures = defaults.bool(forKey: "nativeGestures")
        visualizer = defaults.bool(forKey: "visualizer")
        perfHUD = defaults.bool(forKey: "perfHUD")
        onboardingDone = defaults.bool(forKey: "onboardingDone")
    }

    func action(for g: SystemGesture) -> GestureAction { actions[g.rawValue] ?? GestureAction.defaults[g] ?? .none }

    var actionMap: [SystemGesture: GestureAction] {
        Dictionary(uniqueKeysWithValues: SystemGesture.allCases.map { ($0, action(for: $0)) })
    }

    func resetTuning() { tuning = GestureTuning() }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }
    private static func load<T: Decodable>(_ key: String, _ d: UserDefaults) -> T? {
        guard let data = d.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    /// Snapshot for diagnostics export.
    func exportJSON() -> Data {
        let dict: [String: Any] = [
            "tuning": (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(tuning))) ?? [:],
            "appModes": appModes.mapValues(\.rawValue),
            "bindings": bindings.mapValues { "\($0.display.name) v\($0.display.vendor) m\($0.display.model) s\($0.display.serial) cal=\(!$0.calibration.isIdentity)" },
            "nativeGestures": nativeGestures,
        ]
        return (try? JSONSerialization.data(withJSONObject: dict, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }
}
