import Foundation
import CoreGraphics
import TouchCore

struct ZoomKeys: Equatable {
    var zoomIn: CGKeyCode
    var zoomOut: CGKeyCode
}

/// Turns SynthActions into CGEvents posted at the HID event tap. HID thread only.
final class EventSynthesizer {
    private let source = CGEventSource(stateID: .hidSystemState)
    var actionMap: [SystemGesture: GestureAction] = [:]
    var zoomKeys = ZoomKeys(zoomIn: 24, zoomOut: 27)
    private var native: NativeGestureSynthesizer?

    // Fractional scroll carried between events so slow scrolls aren't quantized.
    private var accX = 0.0, accY = 0.0
    // Tier-1 pinch: accumulated log-scale, rate-limited key chords.
    private var pinchLog = 0.0
    private var lastChord: UInt64 = 0
    private var cursor = CGPoint.zero

    init() {
        // Our own events shouldn't be delayed by the "local events suppression" interval.
        source?.localEventsSuppressionInterval = 0
    }

    func setNativeProfile(_ p: GestureProfile?) {
        if let p {
            if native?.profile != p { native = NativeGestureSynthesizer(profile: p, source: source) }
        } else {
            native = nil
        }
    }

    var nativeActive: Bool { native != nil }

    func resetAccumulators() {
        accX = 0; accY = 0; pinchLog = 0
    }

    // MARK: Dispatch

    @inline(__always)
    func post(_ a: SynthAction) {
        switch a {
        case let .move(x, y):
            mouse(.mouseMoved, x, y, .left, 0)
        case let .mouseDown(b, x, y, clicks):
            mouse(.mouseMoved, x, y, .left, 0) // hover-sensitive UI sees the pointer first
            mouse(b == .left ? .leftMouseDown : .rightMouseDown, x, y, b == .left ? .left : .right, clicks)
        case let .mouseDragged(b, x, y, clicks):
            mouse(b == .left ? .leftMouseDragged : .rightMouseDragged, x, y, b == .left ? .left : .right, clicks)
        case let .mouseUp(b, x, y, clicks):
            mouse(b == .left ? .leftMouseUp : .rightMouseUp, x, y, b == .left ? .left : .right, clicks)
        case let .scroll(phase, dx, dy):
            if phase == .began || phase == .mayBegin { accX = 0; accY = 0 }
            scroll(dx, dy, scrollPhase: Self.scrollPhase(phase), momentumPhase: 0)
        case let .momentum(phase, dx, dy):
            scroll(dx, dy, scrollPhase: 0, momentumPhase: phase == .begin ? 1 : (phase == .continue ? 2 : 3))
        case let .magnify(phase, delta, x, y):
            if let n = native, n.magnify(phase, delta: delta, at: CGPoint(x: x, y: y)) { return }
            tier1Magnify(phase, delta)
        case let .rotate(phase, degrees, x, y):
            if let n = native { _ = n.rotate(phase, degrees: degrees, at: CGPoint(x: x, y: y)) }
        case let .smartMagnify(x, y):
            if let n = native { _ = n.smartMagnify(at: CGPoint(x: x, y: y)) }
        case let .system(g, _, _):
            SystemActions.perform(actionMap[g] ?? .none, synth: self)
        }
    }

    static func scrollPhase(_ p: GesturePhase) -> Int64 {
        switch p {
        case .mayBegin: 128
        case .began: 1
        case .changed: 2
        case .ended: 4
        case .cancelled: 8
        }
    }

    // MARK: Primitives

    @inline(__always)
    private func mouse(_ type: CGEventType, _ x: Double, _ y: Double, _ button: CGMouseButton, _ clicks: Int) {
        let p = CGPoint(x: x, y: y)
        cursor = p
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: button) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: Int64(max(clicks, type == .mouseMoved ? 0 : 1)))
        e.setIntegerValueField(.eventSourceUserData, value: AppIdentity.eventTag)
        e.post(tap: .cghidEventTap)
    }

    @inline(__always)
    private func scroll(_ dx: Double, _ dy: Double, scrollPhase: Int64, momentumPhase: Int64) {
        accX += dx
        accY += dy
        let ix = Int32(accX.rounded(.towardZero))
        let iy = Int32(accY.rounded(.towardZero))
        accX -= Double(ix)
        accY -= Double(iy)
        guard let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: iy, wheel2: ix, wheel3: 0) else { return }
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        e.setIntegerValueField(.scrollWheelEventScrollPhase, value: scrollPhase)
        e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentumPhase)
        e.setIntegerValueField(.eventSourceUserData, value: AppIdentity.eventTag)
        e.post(tap: .cghidEventTap)
    }

    func key(_ code: CGKeyCode, flags: CGEventFlags) {
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
            e.flags = flags
            e.setIntegerValueField(.eventSourceUserData, value: AppIdentity.eventTag)
            e.post(tap: .cghidEventTap)
        }
    }

    /// Tier 1 pinch: stepped ⌘+ / ⌘− at an accumulated scale threshold, rate-limited.
    private func tier1Magnify(_ phase: GesturePhase, _ delta: Double) {
        switch phase {
        case .began, .mayBegin: pinchLog = log1p(max(delta, -0.9))
        case .changed: pinchLog += log1p(max(delta, -0.9))
        case .ended, .cancelled: pinchLog = 0; return
        }
        let step = 0.18
        let now = DispatchTime.now().uptimeNanoseconds
        guard now &- lastChord > 70_000_000, abs(pinchLog) >= step else { return }
        lastChord = now
        if pinchLog > 0 {
            key(zoomKeys.zoomIn, flags: .maskCommand); pinchLog -= step
        } else {
            key(zoomKeys.zoomOut, flags: .maskCommand); pinchLog += step
        }
    }
}
