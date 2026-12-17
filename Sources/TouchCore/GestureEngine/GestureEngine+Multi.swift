import Foundation

/// Two- to five-finger gestures (spec §8.3, §8.4).
extension GestureEngine {
    func oneToMulti(_ t: Double) {
        switch state {
        case .onePending: cancelMayBegin()
        case .oneScrolling: endScroll(t, momentum: false)
        default: break
        }
        beginMulti(t)
    }

    func beginMulti(_ t: Double) {
        multiFingers = touching.count
        multiLifting = false
        maxMove = 0
        pinching = false
        rotating = false
        baseline()
        state = .multiPending
    }

    /// Centroid, mean span and the angle between the two lowest-ID fingers.
    func measure() -> (cx: Double, cy: Double, span: Double, angle: Double) {
        let n = touching.count
        var cx = 0.0, cy = 0.0
        for i in 0..<n { cx += touching[i].x; cy += touching[i].y }
        cx /= Double(n); cy /= Double(n)
        var span = 0.0
        for i in 0..<n {
            let dx = touching[i].x - cx, dy = touching[i].y - cy
            span += (dx * dx + dy * dy).squareRoot()
        }
        span /= Double(n)
        var a = -1, b = -1
        for i in 0..<n {
            if a < 0 || touching[i].id < touching[a].id { b = a; a = i }
            else if b < 0 || touching[i].id < touching[b].id { b = i }
        }
        var angle = 0.0
        if a >= 0 && b >= 0 {
            let p = touching[a], q = touching[b]
            let (lo, hi) = p.id < q.id ? (p, q) : (q, p)
            angle = atan2(hi.y - lo.y, hi.x - lo.x) * 180 / .pi
        }
        return (cx, cy, span, angle)
    }

    func baseline() {
        let m = measure()
        c0x = m.cx; c0y = m.cy; s0 = m.span; a0 = m.angle
        lcx = m.cx; lcy = m.cy; ls = m.span; la = m.angle
    }

    @inline(__always) func angleDiff(_ a: Double, _ b: Double) -> Double {
        var d = a - b
        while d > 180 { d -= 360 }
        while d < -180 { d += 360 }
        return d
    }

    func updateMulti(_ t: Double, _ n: Int) {
        if n != multiFingers {
            if state == .multiPending {
                if n > multiFingers && !multiLifting {
                    multiFingers = n
                    baseline()
                } else {
                    multiLifting = true // fingers lifting: only a tap is still possible
                }
                return
            }
            // A finger count change ends the gesture in progress.
            switch state {
            case .multiScroll: endScroll(t, momentum: n < multiFingers)
            case .multiPinchRotate: endPinchRotate()
            case .multiDrag: up(lastX, lastY)
            default: break
            }
            state = .waitAllUp
            return
        }
        if multiLifting { return }

        let m = measure()
        let tx = m.cx - c0x, ty = m.cy - c0y
        let translation = (tx * tx + ty * ty).squareRoot()
        let scale = s0 > 1 ? m.span / s0 : 1
        let dAngle = angleDiff(m.angle, a0)
        let relScale = ls > 1 ? m.span / ls - 1 : 0
        maxMove = max(maxMove, translation, abs(m.span - s0))

        switch state {
        case .multiPending:
            if multiFingers == 2 {
                let pan = translation / tuning.twoFingerPanThreshold
                let pin = abs(scale - 1) / tuning.pinchThreshold
                let rot = abs(dAngle) / tuning.rotateThreshold
                if max(pan, pin, rot) >= 1 {
                    if pan >= pin && pan >= rot {
                        state = .multiScroll
                        velocity.reset()
                        velocity.add(t, m.cx, m.cy)
                        scrollEmit(.began, m.cx - lcx, m.cy - lcy)
                    } else {
                        state = .multiPinchRotate
                        if pin >= rot {
                            pinching = true; magnifyOpen = true
                            emit(.magnify(.began, delta: relScale, x: m.cx, y: m.cy))
                        } else {
                            rotating = true; rotateOpen = true
                            emit(.rotate(.began, degrees: angleDiff(m.angle, la), x: m.cx, y: m.cy))
                        }
                    }
                }
            } else if multiFingers == 3 && tuning.threeFingerDrag {
                if translation >= tuning.tapSlop {
                    state = .multiDrag
                    lastX = m.cx; lastY = m.cy
                    emit(.move(x: m.cx, y: m.cy))
                    down(.left, m.cx, m.cy, 1)
                }
            } else if multiFingers >= 4 && abs(scale - 1) >= tuning.multiFingerPinchThreshold
                        && abs(scale - 1) / tuning.multiFingerPinchThreshold >= translation / tuning.swipeThreshold {
                emit(.system(.pinch(fingers: min(multiFingers, 5), spread: scale > 1), x: m.cx, y: m.cy))
                state = .waitAllUp
            } else if multiFingers >= 3 && translation >= tuning.swipeThreshold {
                emit(.system(.swipe(fingers: min(multiFingers, 5), dx: tx, dy: ty), x: m.cx, y: m.cy))
                state = .waitAllUp
            }

        case .multiScroll:
            velocity.add(t, m.cx, m.cy)
            scrollEmit(.changed, m.cx - lcx, m.cy - lcy)

        case .multiPinchRotate:
            if pinching {
                emit(.magnify(.changed, delta: relScale, x: m.cx, y: m.cy))
            } else if abs(scale - 1) >= tuning.pinchThreshold * 2 {
                pinching = true; magnifyOpen = true
                emit(.magnify(.began, delta: relScale, x: m.cx, y: m.cy))
            }
            if rotating {
                emit(.rotate(.changed, degrees: angleDiff(m.angle, la), x: m.cx, y: m.cy))
            } else if abs(dAngle) >= tuning.rotateThreshold * 1.5 {
                rotating = true; rotateOpen = true
                emit(.rotate(.began, degrees: angleDiff(m.angle, la), x: m.cx, y: m.cy))
            }

        case .multiDrag:
            lastX = m.cx; lastY = m.cy
            emit(.mouseDragged(.left, x: m.cx, y: m.cy, clicks: 1))

        default:
            break
        }
        lcx = m.cx; lcy = m.cy; ls = m.span; la = m.angle
    }

    func endMulti(_ t: Double) {
        switch state {
        case .multiPending:
            if !suppressTap && seqMaxFingers == 2 && t - seqStart <= tuning.tapMaxDuration * 1.5
                && maxMove < tuning.twoFingerTapMaxMovement {
                if t - lastTwoTapTime <= tuning.multiTapInterval + tuning.tapMaxDuration {
                    emit(.smartMagnify(x: c0x, y: c0y))
                    lastTwoTapTime = -10
                } else {
                    emit(.move(x: c0x, y: c0y))
                    emit(.mouseDown(.right, x: c0x, y: c0y, clicks: 1))
                    emit(.mouseUp(.right, x: c0x, y: c0y, clicks: 1))
                    lastTwoTapTime = t
                }
            }
        case .multiScroll:
            endScroll(t, momentum: true)
        case .multiPinchRotate:
            endPinchRotate()
        case .multiDrag:
            up(lastX, lastY)
        default:
            break
        }
        state = .idle
    }

    func endPinchRotate() {
        if magnifyOpen { emit(.magnify(.ended, delta: 0, x: lcx, y: lcy)); magnifyOpen = false }
        if rotateOpen { emit(.rotate(.ended, degrees: 0, x: lcx, y: lcy)); rotateOpen = false }
        pinching = false
        rotating = false
    }
}
