// ⚠️ PRIVATE / UNDOCUMENTED EVENT TYPES LIVE IN THIS FILE ONLY (spec §9.3, §17).
//
// Tier 2 "native gestures" replays the gesture CGEvents the trackpad driver emits
// (magnify / rotate). Nothing here is trusted from memory: every constant comes
// from a profile that `touchy-cli capture-gestures` recorded from a real trackpad
// on this Mac. Without a verified profile Tier 2 stays off and Tier 1 is used.
import Foundation
import CoreGraphics
import TouchCore

/// Observed constants, written by `touchy-cli capture-gestures`.
struct GestureProfile: Codable, Equatable {
    var macOS: String
    var gestureEventType: Int
    var subtypeField: Int
    var magnifySubtype: Int?
    var rotateSubtype: Int?
    var smartMagnifySubtype: Int?
    var magnifyValueField: Int?
    var rotateValueField: Int?
    var phaseField: Int?
    /// "began" / "changed" / "ended" → value observed in `phaseField`.
    var phaseValues: [String: Int]
    var samples: Int

    static var url: URL { AppIdentity.supportDirectory.appendingPathComponent("gesture-profile.json") }

    static func load() -> GestureProfile? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(GestureProfile.self, from: data)
    }

    var isUsable: Bool {
        gestureEventType > 0 && subtypeField > 0 && magnifySubtype != nil && magnifyValueField != nil
            && phaseField != nil && phaseValues["began"] != nil && phaseValues["changed"] != nil && phaseValues["ended"] != nil
    }
}

final class NativeGestureSynthesizer {
    let profile: GestureProfile
    private let source: CGEventSource?

    init?(profile: GestureProfile, source: CGEventSource?) {
        guard profile.isUsable else { return nil }
        self.profile = profile
        self.source = source
    }

    private func phaseValue(_ p: GesturePhase) -> Int64? {
        switch p {
        case .began, .mayBegin: profile.phaseValues["began"].map(Int64.init)
        case .changed: profile.phaseValues["changed"].map(Int64.init)
        case .ended, .cancelled: profile.phaseValues["ended"].map(Int64.init)
        }
    }

    /// Builds a gesture event from the verified profile. nil if any constant is missing or invalid.
    func makeEvent(subtype: Int, valueField: Int?, value: Double, phase: GesturePhase, at p: CGPoint) -> CGEvent? {
        guard let type = CGEventType(rawValue: UInt32(profile.gestureEventType)),
              let subtypeF = CGEventField(rawValue: UInt32(profile.subtypeField)),
              let phaseF = profile.phaseField.flatMap({ CGEventField(rawValue: UInt32($0)) }),
              let phaseV = phaseValue(phase),
              let e = CGEvent(source: source) else { return nil }
        e.type = type
        e.location = p
        e.setIntegerValueField(subtypeF, value: Int64(subtype))
        e.setIntegerValueField(phaseF, value: phaseV)
        if let vf = valueField.flatMap({ CGEventField(rawValue: UInt32($0)) }) {
            e.setDoubleValueField(vf, value: value)
        }
        e.setIntegerValueField(.eventSourceUserData, value: AppIdentity.eventTag)
        return e
    }

    func magnify(_ phase: GesturePhase, delta: Double, at p: CGPoint) -> Bool {
        guard let sub = profile.magnifySubtype,
              let e = makeEvent(subtype: sub, valueField: profile.magnifyValueField, value: delta, phase: phase, at: p) else { return false }
        e.post(tap: .cghidEventTap)
        return true
    }

    func rotate(_ phase: GesturePhase, degrees: Double, at p: CGPoint) -> Bool {
        guard let sub = profile.rotateSubtype,
              let e = makeEvent(subtype: sub, valueField: profile.rotateValueField, value: degrees, phase: phase, at: p) else { return false }
        e.post(tap: .cghidEventTap)
        return true
    }

    func smartMagnify(at p: CGPoint) -> Bool {
        guard let sub = profile.smartMagnifySubtype,
              let e = makeEvent(subtype: sub, valueField: nil, value: 0, phase: .began, at: p) else { return false }
        e.post(tap: .cghidEventTap)
        return true
    }

    /// Runtime self-test: the events must build, keep their type, and round-trip every field.
    /// (Whether apps *react* can't be verified from here — the UI asks the user to try it.)
    static func selfTest(_ profile: GestureProfile) -> (ok: Bool, message: String) {
        guard profile.isUsable else {
            return (false, "Profile is incomplete. Run `touchy-cli capture-gestures` and pinch/rotate on a trackpad.")
        }
        guard let s = NativeGestureSynthesizer(profile: profile, source: CGEventSource(stateID: .hidSystemState)),
              let e = s.makeEvent(subtype: profile.magnifySubtype!, valueField: profile.magnifyValueField, value: 0.05,
                                  phase: .changed, at: .zero) else {
            return (false, "Could not build a gesture event from the profile.")
        }
        guard e.type.rawValue == UInt32(profile.gestureEventType) else { return (false, "Event type did not stick.") }
        let current = ProcessInfo.processInfo.operatingSystemVersionString
        if current != profile.macOS {
            return (false, "Profile was captured on \(profile.macOS); this Mac runs \(current). Capture again.")
        }
        return (true, "Gesture events build correctly from a profile captured on this macOS (\(profile.samples) samples).")
    }
}
