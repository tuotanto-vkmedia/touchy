import Foundation

public enum PointerMode: String, Codable, Sendable, CaseIterable {
    /// Drag scrolls, tap clicks, long-press then drag = mouse drag.
    case iosStyle
    /// Touch-down = mouse down immediately, drag = mouse drag (drawing apps, DAWs, consoles).
    case directPress
}

/// Every gesture threshold in one place (spec §8.1). All distances in points, times in seconds.
public struct GestureTuning: Codable, Sendable, Equatable {
    public var mode: PointerMode = .iosStyle
    public var tapSlop: Double = 8
    public var tapMaxDuration: Double = 0.30
    public var multiTapInterval: Double = 0.30
    public var multiTapDistance: Double = 24
    public var longPressDelay: Double = 0.45
    public var longPressIsRightClick = false
    public var scrollSpeed: Double = 1.0
    public var invertScroll = false
    public var momentumEnabled = true
    /// iOS-style exponential decay per millisecond.
    public var momentumDecelerationPerMs: Double = 0.998
    public var momentumMinVelocity: Double = 10
    public var momentumStartVelocity: Double = 60
    public var momentumMaxVelocity: Double = 9000
    public var velocityWindow: Double = 0.05
    public var twoFingerPanThreshold: Double = 10
    public var pinchThreshold: Double = 0.06
    public var rotateThreshold: Double = 10
    public var twoFingerTapMaxMovement: Double = 16
    public var swipeThreshold: Double = 60
    public var multiFingerPinchThreshold: Double = 0.25
    public var threeFingerDrag = false
    public var palmSizeFraction: Double = 0.12
    public var bottomRejectMM: Double = 30

    public init() {}

    /// Decodes tolerantly: missing keys keep their defaults (settings survive upgrades).
    public static func decodeLenient(_ data: Data) -> GestureTuning {
        let base = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(GestureTuning()))) as? [String: Any] ?? [:]
        let saved = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let merged = base.merging(saved) { _, new in new }
        guard let mergedData = try? JSONSerialization.data(withJSONObject: merged),
              let t = try? JSONDecoder().decode(GestureTuning.self, from: mergedData) else { return GestureTuning() }
        return t
    }
}

public enum MouseButton: UInt8, Sendable { case left, right }

/// Mirrors the trackpad scroll phases (CGScrollPhase / NSEvent.Phase).
public enum GesturePhase: UInt8, Sendable { case mayBegin, began, changed, ended, cancelled }

public enum MomentumPhase: UInt8, Sendable { case begin, `continue`, end }

/// Multi-finger system gestures. What each one does is user-remappable in the app.
public enum SystemGesture: String, Codable, Sendable, CaseIterable {
    case threeSwipeUp, threeSwipeDown, threeSwipeLeft, threeSwipeRight
    case fourSwipeUp, fourSwipeDown, fourSwipeLeft, fourSwipeRight, fourPinch, fourSpread
    case fiveSwipeUp, fiveSwipeDown, fiveSwipeLeft, fiveSwipeRight, fivePinch, fiveSpread

    public var title: String {
        switch self {
        case .threeSwipeUp: "3-finger swipe up"
        case .threeSwipeDown: "3-finger swipe down"
        case .threeSwipeLeft: "3-finger swipe left"
        case .threeSwipeRight: "3-finger swipe right"
        case .fourSwipeUp: "4-finger swipe up"
        case .fourSwipeDown: "4-finger swipe down"
        case .fourSwipeLeft: "4-finger swipe left"
        case .fourSwipeRight: "4-finger swipe right"
        case .fourPinch: "4-finger pinch in"
        case .fourSpread: "4-finger spread"
        case .fiveSwipeUp: "5-finger swipe up"
        case .fiveSwipeDown: "5-finger swipe down"
        case .fiveSwipeLeft: "5-finger swipe left"
        case .fiveSwipeRight: "5-finger swipe right"
        case .fivePinch: "5-finger pinch in"
        case .fiveSpread: "5-finger spread"
        }
    }

    static func swipe(fingers: Int, dx: Double, dy: Double) -> SystemGesture {
        let horizontal = abs(dx) > abs(dy)
        switch fingers {
        case 3: return horizontal ? (dx < 0 ? .threeSwipeLeft : .threeSwipeRight) : (dy < 0 ? .threeSwipeUp : .threeSwipeDown)
        case 4: return horizontal ? (dx < 0 ? .fourSwipeLeft : .fourSwipeRight) : (dy < 0 ? .fourSwipeUp : .fourSwipeDown)
        default: return horizontal ? (dx < 0 ? .fiveSwipeLeft : .fiveSwipeRight) : (dy < 0 ? .fiveSwipeUp : .fiveSwipeDown)
        }
    }

    static func pinch(fingers: Int, spread: Bool) -> SystemGesture {
        fingers == 4 ? (spread ? .fourSpread : .fourPinch) : (spread ? .fiveSpread : .fivePinch)
    }
}

/// The engine's output. Positions are global display points.
public enum SynthAction: Sendable, Equatable {
    case move(x: Double, y: Double)
    case mouseDown(MouseButton, x: Double, y: Double, clicks: Int)
    case mouseDragged(MouseButton, x: Double, y: Double, clicks: Int)
    case mouseUp(MouseButton, x: Double, y: Double, clicks: Int)
    /// Pixel deltas, already in "content follows the finger" direction.
    case scroll(GesturePhase, dx: Double, dy: Double)
    case momentum(MomentumPhase, dx: Double, dy: Double)
    /// `delta` is the relative scale change since the previous event (0.05 = 5 % bigger).
    case magnify(GesturePhase, delta: Double, x: Double, y: Double)
    case rotate(GesturePhase, degrees: Double, x: Double, y: Double)
    case system(SystemGesture, x: Double, y: Double)
    case smartMagnify(x: Double, y: Double)

    public static let placeholder = SynthAction.move(x: 0, y: 0)
}

extension SynthAction: CustomStringConvertible {
    public var description: String {
        func f(_ v: Double) -> String { String(format: "%.1f", v) }
        switch self {
        case let .move(x, y): return "move \(f(x)),\(f(y))"
        case let .mouseDown(b, x, y, c): return "\(b)Down \(f(x)),\(f(y)) clicks=\(c)"
        case let .mouseDragged(b, x, y, _): return "\(b)Dragged \(f(x)),\(f(y))"
        case let .mouseUp(b, x, y, c): return "\(b)Up \(f(x)),\(f(y)) clicks=\(c)"
        case let .scroll(p, dx, dy): return "scroll \(p) \(f(dx)),\(f(dy))"
        case let .momentum(p, dx, dy): return "momentum \(p) \(f(dx)),\(f(dy))"
        case let .magnify(p, d, _, _): return "magnify \(p) \(String(format: "%.4f", d))"
        case let .rotate(p, d, _, _): return "rotate \(p) \(f(d))°"
        case let .system(g, _, _): return "system \(g.rawValue)"
        case let .smartMagnify(x, y): return "smartMagnify \(f(x)),\(f(y))"
        }
    }
}

/// Finger-velocity estimate over a short window (fixed ring, no allocation).
final class VelocityTracker {
    private var t = [Double](repeating: 0, count: 32)
    private var xs = [Double](repeating: 0, count: 32)
    private var ys = [Double](repeating: 0, count: 32)
    private var head = 0
    private var count = 0

    func reset() { head = 0; count = 0 }

    @inline(__always) func add(_ time: Double, _ x: Double, _ y: Double) {
        t[head] = time; xs[head] = x; ys[head] = y
        head = (head + 1) & 31
        if count < 32 { count += 1 }
    }

    /// Velocity in points/second over the samples within `window` seconds of `now`.
    func velocity(now: Double, window: Double) -> (Double, Double) {
        guard count >= 2 else { return (0, 0) }
        let newest = (head + 31) & 31
        var oldest = newest
        var n = 1
        while n < count {
            let idx = (newest - n + 32) & 31
            if now - t[idx] > window { break }
            oldest = idx
            n += 1
        }
        guard oldest != newest, now - t[newest] <= window else { return (0, 0) }
        let dt = t[newest] - t[oldest]
        guard dt > 0.002 else { return (0, 0) }
        return ((xs[newest] - xs[oldest]) / dt, (ys[newest] - ys[oldest]) / dt)
    }
}
