import Foundation

/// Deterministic gesture state machine (spec §8). Input: touch frames in global points.
/// Output: an ordered list of `SynthAction`s in `out`, refilled by every call.
///
/// Invariants (checked by the property tests): every mouse down gets a matching up,
/// every scroll that began ends, every momentum that began ends, and `cancelAll()`
/// always leaves nothing open.
public final class GestureEngine {
    enum State { case idle, onePending, oneScrolling, onePressing, oneDirect, multiPending, multiScroll, multiPinchRotate, multiDrag, waitAllUp }

    public var tuning: GestureTuning
    /// Pointer mode for the next touch sequence (per-app overrides land here).
    public var mode: PointerMode
    public let out = FixedBuffer<SynthAction>(capacity: 64, filler: .placeholder)

    var state = State.idle
    let touching = FixedBuffer<TouchPoint>(capacity: 20, filler: .zero)
    var activeMode: PointerMode = .iosStyle

    // Sequence (first finger down → all fingers up)
    var seqStart = 0.0
    var seqMaxFingers = 0
    var suppressTap = false
    var momentumInterrupted = false
    var lastTouchCount = 0

    // One finger
    var primaryID: UInt32 = 0
    var startX = 0.0, startY = 0.0, lastX = 0.0, lastY = 0.0
    let velocity = VelocityTracker()

    // Click counting
    var lastTapTime = -10.0, lastTapX = 0.0, lastTapY = 0.0, clickCount = 0
    var lastTwoTapTime = -10.0

    // What we have emitted and must terminate
    var mayBeginOpen = false, scrollOpen = false, magnifyOpen = false, rotateOpen = false
    var buttonDown: MouseButton? = nil
    var buttonClicks = 1

    // Momentum
    var momentumActive = false, momentumBegan = false
    var mvx = 0.0, mvy = 0.0, lastTick = 0.0

    // Multi-finger
    var multiFingers = 0, multiLifting = false
    var c0x = 0.0, c0y = 0.0, s0 = 0.0, a0 = 0.0
    var lcx = 0.0, lcy = 0.0, ls = 0.0, la = 0.0
    var maxMove = 0.0
    var pinching = false, rotating = false

    public init(tuning: GestureTuning = GestureTuning()) {
        self.tuning = tuning
        self.mode = tuning.mode
    }

    /// True while the engine needs `tick` calls (momentum running or a long-press pending).
    public var needsTicks: Bool { momentumActive || state == .onePending }
    public var isIdle: Bool { state == .idle && !momentumActive }
    public var hasOpenInteraction: Bool {
        buttonDown != nil || scrollOpen || mayBeginOpen || magnifyOpen || rotateOpen || momentumActive
    }

    @inline(__always) func emit(_ a: SynthAction) { out.append(a) }

    // MARK: - Frame input

    public func process(_ frame: TouchFrame) {
        out.removeAll()
        let t = Double(frame.timestamp) / 1e9
        touching.removeAll()
        var anyBegan = false
        let pts = frame.points
        for i in 0..<pts.count {
            let p = pts[i]
            if p.phase.isTouching { touching.append(p) }
            if p.phase == .began { anyBegan = true }
        }
        let n = touching.count
        lastTouchCount = n
        if anyBegan && momentumActive {
            // iOS: a touch during a fling stops it and doesn't click.
            stopMomentum()
            momentumInterrupted = true
        }

        switch state {
        case .idle:
            guard n > 0 else { return }
            seqStart = t
            seqMaxFingers = n
            suppressTap = momentumInterrupted
            momentumInterrupted = false
            if n == 1 { beginOne(touching[0], t) } else { beginMulti(t) }

        case .onePending, .oneScrolling, .onePressing, .oneDirect:
            var primaryIndex = -1
            for i in 0..<n where touching[i].id == primaryID { primaryIndex = i; break }
            if primaryIndex < 0 {
                var cancelled = false
                for i in 0..<pts.count where pts[i].id == primaryID { cancelled = pts[i].phase == .cancelled }
                endOne(t, cancelled: cancelled)
                if n > 0 { state = .waitAllUp }
            } else if n >= 2 && (state == .onePending || state == .oneScrolling) {
                oneToMulti(t)
            } else {
                moveOne(touching[primaryIndex], t)
            }

        case .multiPending, .multiScroll, .multiPinchRotate, .multiDrag:
            if n == 0 { endMulti(t) } else { updateMulti(t, n) }

        case .waitAllUp:
            if n == 0 { state = .idle; momentumInterrupted = false }
        }
        if n > seqMaxFingers { seqMaxFingers = n }
    }

    /// Time-driven work: long-press detection and momentum. Call at display refresh rate.
    public func tick(now: UInt64) {
        out.removeAll()
        let t = Double(now) / 1e9
        if state == .onePending { checkLongPress(t) }
        guard momentumActive else { return }
        var dt = t - lastTick
        guard dt > 0 else { return }
        if dt > 0.05 { dt = 0.05 }
        lastTick = t
        let decel = tuning.momentumDecelerationPerMs
        let decay = pow(decel, dt * 1000)
        // Exact distance travelled under exponential decay during dt.
        let lnPerSecond = log(decel) * 1000
        let factor = abs(lnPerSecond) > 1e-9 ? (decay - 1) / lnPerSecond : dt
        let dx = mvx * factor, dy = mvy * factor
        mvx *= decay
        mvy *= decay
        emit(.momentum(momentumBegan ? .continue : .begin, dx: dx, dy: dy))
        momentumBegan = true
        if (mvx * mvx + mvy * mvy).squareRoot() < tuning.momentumMinVelocity {
            emit(.momentum(.end, dx: 0, dy: 0))
            momentumActive = false
            momentumBegan = false
        }
    }

    /// Terminates everything that is open (pointer ownership change, pause, display lost).
    public func cancelAll() {
        out.removeAll()
        cancelMayBegin()
        if scrollOpen { emit(.scroll(.cancelled, dx: 0, dy: 0)); scrollOpen = false }
        stopMomentum()
        endPinchRotate()
        up(lastX, lastY)
        state = lastTouchCount > 0 ? .waitAllUp : .idle
    }

    // MARK: - One finger

    func beginOne(_ p: TouchPoint, _ t: Double) {
        activeMode = mode
        primaryID = p.id
        startX = p.x; startY = p.y; lastX = p.x; lastY = p.y
        velocity.reset()
        velocity.add(t, p.x, p.y)
        emit(.move(x: p.x, y: p.y)) // the cursor warps to the finger on the first frame
        if activeMode == .directPress {
            down(.left, p.x, p.y, countClick(p.x, p.y, t))
            state = .oneDirect
        } else {
            emit(.scroll(.mayBegin, dx: 0, dy: 0))
            mayBeginOpen = true
            state = .onePending
        }
    }

    func moveOne(_ p: TouchPoint, _ t: Double) {
        velocity.add(t, p.x, p.y)
        let dx = p.x - lastX, dy = p.y - lastY
        switch state {
        case .onePending:
            let dist = ((p.x - startX) * (p.x - startX) + (p.y - startY) * (p.y - startY)).squareRoot()
            if dist >= tuning.tapSlop && t - seqStart < tuning.longPressDelay {
                mayBeginOpen = false // MayBegin → Began
                state = .oneScrolling
                scrollEmit(.began, dx, dy)
            } else {
                checkLongPress(t)
            }
        case .oneScrolling:
            scrollEmit(.changed, dx, dy)
        case .onePressing, .oneDirect:
            emit(.mouseDragged(buttonDown ?? .left, x: p.x, y: p.y, clicks: buttonClicks))
        default:
            break
        }
        lastX = p.x
        lastY = p.y
    }

    func endOne(_ t: Double, cancelled: Bool) {
        switch state {
        case .onePending:
            cancelMayBegin()
            if !cancelled && !suppressTap && t - seqStart <= tuning.tapMaxDuration {
                let clicks = countClick(startX, startY, seqStart)
                emit(.move(x: startX, y: startY))
                emit(.mouseDown(.left, x: startX, y: startY, clicks: clicks))
                emit(.mouseUp(.left, x: startX, y: startY, clicks: clicks))
                lastTapTime = t
            }
        case .oneScrolling:
            endScroll(t, momentum: !cancelled)
        case .onePressing, .oneDirect:
            up(lastX, lastY)
            lastTapTime = t
        default:
            break
        }
        state = .idle
    }

    func checkLongPress(_ t: Double) {
        guard state == .onePending, t - seqStart >= tuning.longPressDelay else { return }
        cancelMayBegin()
        if tuning.longPressIsRightClick {
            emit(.move(x: lastX, y: lastY))
            emit(.mouseDown(.right, x: lastX, y: lastY, clicks: 1))
            emit(.mouseUp(.right, x: lastX, y: lastY, clicks: 1))
            state = .waitAllUp
        } else {
            down(.left, lastX, lastY, 1)
            state = .onePressing
        }
    }

    // MARK: - Helpers shared with the multi-finger code

    /// Click count for a press starting at `downTime` (double / triple tap).
    func countClick(_ x: Double, _ y: Double, _ downTime: Double) -> Int {
        let dist = ((x - lastTapX) * (x - lastTapX) + (y - lastTapY) * (y - lastTapY)).squareRoot()
        if downTime - lastTapTime <= tuning.multiTapInterval && dist <= tuning.multiTapDistance {
            clickCount = min(clickCount + 1, 3)
        } else {
            clickCount = 1
        }
        lastTapX = x
        lastTapY = y
        return clickCount
    }

    func down(_ b: MouseButton, _ x: Double, _ y: Double, _ clicks: Int) {
        if buttonDown != nil { up(x, y) }
        emit(.mouseDown(b, x: x, y: y, clicks: clicks))
        buttonDown = b
        buttonClicks = clicks
    }

    func up(_ x: Double, _ y: Double) {
        guard let b = buttonDown else { return }
        emit(.mouseUp(b, x: x, y: y, clicks: buttonClicks))
        buttonDown = nil
    }

    func cancelMayBegin() {
        if mayBeginOpen { emit(.scroll(.cancelled, dx: 0, dy: 0)); mayBeginOpen = false }
    }

    @inline(__always) func scrollEmit(_ phase: GesturePhase, _ dx: Double, _ dy: Double) {
        let k = tuning.scrollSpeed * (tuning.invertScroll ? -1 : 1)
        emit(.scroll(phase, dx: dx * k, dy: dy * k))
        if phase == .began { scrollOpen = true }
    }

    func endScroll(_ t: Double, momentum: Bool) {
        if scrollOpen { emit(.scroll(.ended, dx: 0, dy: 0)); scrollOpen = false }
        guard momentum, tuning.momentumEnabled else { return }
        var (vx, vy) = velocity.velocity(now: t, window: tuning.velocityWindow)
        let k = tuning.scrollSpeed * (tuning.invertScroll ? -1 : 1)
        vx *= k
        vy *= k
        let speed = (vx * vx + vy * vy).squareRoot()
        guard speed >= tuning.momentumStartVelocity else { return }
        if speed > tuning.momentumMaxVelocity {
            vx *= tuning.momentumMaxVelocity / speed
            vy *= tuning.momentumMaxVelocity / speed
        }
        momentumActive = true
        momentumBegan = false
        mvx = vx
        mvy = vy
        lastTick = t
    }

    func stopMomentum() {
        guard momentumActive else { return }
        if momentumBegan { emit(.momentum(.end, dx: 0, dy: 0)) }
        momentumActive = false
        momentumBegan = false
    }
}
