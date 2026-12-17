import Foundation
import Testing
@testable import TouchCore

@Suite struct OneFingerTests {
    @Test func tapClicksOnLift() {
        let h = Harness()
        var s = h.stream()
        s.tap(at: (0.5, 0.5))
        h.run(s)
        #expect(h.downs.count == 1 && h.ups.count == 1)
        if case let .mouseDown(b, x, y, clicks) = h.downs[0] {
            #expect(b == .left && clicks == 1)
            #expect(abs(x - 500) < 1 && abs(y - 500) < 1)
        }
        #expect(h.scrolls(.began).isEmpty)
        // The cursor moves on the very first frame.
        if case let .move(x, y) = h.actions.first { #expect(abs(x - 500) < 1 && abs(y - 500) < 1) } else { Issue.record("first action must be a move") }
        #expect(balanceViolation(h.actions) == nil)
    }

    @Test func doubleAndTripleTap() {
        let h = Harness()
        var s = h.stream()
        s.tap(at: (0.5, 0.5)); s.idle(seconds: 0.1)
        s.tap(at: (0.501, 0.5)); s.idle(seconds: 0.1)
        s.tap(at: (0.5, 0.501))
        h.run(s)
        let clicks = h.downs.compactMap { if case let .mouseDown(_, _, _, c) = $0 { return c }; return nil }
        #expect(clicks == [1, 2, 3])
    }

    @Test func dragScrollsWithMomentum() {
        let h = Harness()
        var s = h.stream()
        s.move(ids: [1], from: [(0.5, 0.8)], to: [(0.5, 0.3)], steps: 10)
        h.run(s)
        #expect(h.downs.isEmpty, "a drag never clicks")
        #expect(h.scrolls(.began).count == 1)
        #expect(h.scrolls(.ended).count == 1)
        let dy = h.scrolls(.changed).compactMap { if case let .scroll(_, _, dy) = $0 { return dy }; return nil }
        #expect(!dy.isEmpty && dy.allSatisfy { $0 < 0 }, "finger moves up → content moves up")
        #expect(h.momentum(.begin).count == 1)
        #expect(h.momentum(.end).count == 1)
        #expect(balanceViolation(h.actions) == nil)
    }

    @Test func slowDragHasNoMomentum() {
        let h = Harness()
        var s = h.stream()
        s.move(ids: [1], from: [(0.5, 0.5)], to: [(0.5, 0.45)], steps: 10, lift: false)
        // Hold still for 200 ms before lifting.
        s.move(ids: [1], from: [(0.5, 0.45)], to: [(0.5, 0.45)], steps: 24)
        h.run(s)
        #expect(h.scrolls(.began).count == 1)
        #expect(h.momentum(.begin).isEmpty)
    }

    @Test func longPressThenDrag() {
        let h = Harness()
        var s = h.stream()
        s.move(ids: [1], from: [(0.3, 0.3)], to: [(0.3, 0.3)], steps: 70, lift: false) // ~580 ms
        s.move(ids: [1], from: [(0.3, 0.3)], to: [(0.6, 0.6)], steps: 20)
        h.run(s)
        #expect(h.downs.count == 1 && h.ups.count == 1)
        #expect(h.drags > 10)
        #expect(h.scrolls(.began).isEmpty)
        #expect(balanceViolation(h.actions) == nil)
    }

    @Test func longPressAsRightClick() {
        var t = GestureTuning(); t.longPressIsRightClick = true
        let h = Harness(tuning: t)
        var s = h.stream()
        s.move(ids: [1], from: [(0.3, 0.3)], to: [(0.3, 0.3)], steps: 70)
        h.run(s)
        #expect(h.downs.count == 1)
        if case let .mouseDown(b, _, _, _) = h.downs[0] { #expect(b == .right) }
    }

    @Test func touchDuringMomentumStopsItWithoutClicking() {
        let h = Harness()
        var s = h.stream()
        s.move(ids: [1], from: [(0.5, 0.9)], to: [(0.5, 0.2)], steps: 8)
        s.idle(seconds: 0.08)
        s.tap(at: (0.5, 0.5), id: 2)
        h.run(s)
        #expect(h.momentum(.begin).count == 1)
        #expect(h.downs.isEmpty, "the stopping touch is consumed")
        #expect(balanceViolation(h.actions) == nil)
    }

    @Test func directPressMode() {
        var t = GestureTuning(); t.mode = .directPress
        let h = Harness(tuning: t)
        var s = h.stream()
        s.move(ids: [1], from: [(0.2, 0.2)], to: [(0.4, 0.4)], steps: 10)
        h.run(s)
        #expect(h.downs.count == 1 && h.ups.count == 1)
        #expect(h.drags >= 10)
        #expect(h.scrolls(.mayBegin).isEmpty)
        // Down arrives with the first frame, not on lift.
        let firstDown = h.actions.firstIndex { if case .mouseDown = $0 { return true }; return false }
        #expect(firstDown == 1)
    }
}

@Suite struct MultiFingerTests {
    @Test func twoFingerTapRightClicks() {
        let h = Harness()
        var s = h.stream()
        s.move(ids: [1, 2], from: [(0.4, 0.5), (0.6, 0.5)], to: [(0.4, 0.5), (0.6, 0.5)], steps: 5)
        h.run(s)
        #expect(h.downs.count == 1)
        if case let .mouseDown(b, x, _, _) = h.downs[0] {
            #expect(b == .right)
            #expect(abs(x - 500) < 1)
        }
    }

    @Test func twoFingerScroll() {
        let h = Harness()
        var s = h.stream()
        s.move(ids: [1, 2], from: [(0.4, 0.3), (0.6, 0.3)], to: [(0.4, 0.7), (0.6, 0.7)], steps: 10)
        h.run(s)
        #expect(h.scrolls(.began).count == 1)
        #expect(h.downs.isEmpty)
        #expect(balanceViolation(h.actions) == nil)
    }

    @Test func pinchMagnifies() {
        let h = Harness()
        var s = h.stream()
        s.move(ids: [1, 2], from: [(0.45, 0.5), (0.55, 0.5)], to: [(0.2, 0.5), (0.8, 0.5)], steps: 15)
        h.run(s)
        #expect(!h.magnifies.isEmpty)
        let total = h.magnifies.reduce(0.0) { acc, a in if case let .magnify(_, d, _, _) = a { return acc + d }; return acc }
        #expect(total > 1, "spread → zoom in")
        #expect(h.scrolls(.began).isEmpty)
        #expect(balanceViolation(h.actions) == nil)
    }

    @Test func rotateGesture() {
        let h = Harness()
        var s = h.stream()
        // Rotate two fingers 60° around the centre, keeping their distance.
        for k in 0...15 {
            let a = Double(k) / 15 * (Double.pi / 3)
            s.frame([RawContact(id: 1, tip: true, confident: true, x: 0.5 - 0.1 * cos(a), y: 0.5 - 0.1 * sin(a)),
                     RawContact(id: 2, tip: true, confident: true, x: 0.5 + 0.1 * cos(a), y: 0.5 + 0.1 * sin(a))])
        }
        s.liftAll(ids: [1, 2], at: [(0.45, 0.41), (0.55, 0.59)])
        h.run(s)
        #expect(!h.rotates.isEmpty)
        #expect(h.magnifies.isEmpty)
        #expect(balanceViolation(h.actions) == nil)
    }

    @Test func threeFingerSwipes() {
        for (dy, dx, expected) in [(-0.3, 0.0, SystemGesture.threeSwipeUp), (0.3, 0.0, .threeSwipeDown),
                                   (0.0, -0.3, .threeSwipeLeft), (0.0, 0.3, .threeSwipeRight)] {
            let h = Harness()
            var s = h.stream()
            let from = [(0.4, 0.5), (0.5, 0.5), (0.6, 0.5)]
            s.move(ids: [1, 2, 3], from: from, to: from.map { ($0.0 + dx, $0.1 + dy) }, steps: 10)
            h.run(s)
            #expect(h.systems == [expected])
        }
    }

    @Test func fourFingerPinchAndSpread() {
        let h = Harness()
        var s = h.stream()
        let wide = [(0.3, 0.3), (0.7, 0.3), (0.3, 0.7), (0.7, 0.7)]
        let narrow = [(0.45, 0.45), (0.55, 0.45), (0.45, 0.55), (0.55, 0.55)]
        s.move(ids: [1, 2, 3, 4], from: wide, to: narrow, steps: 10)
        s.idle(seconds: 0.3)
        s.move(ids: [5, 6, 7, 8], from: narrow, to: wide, steps: 10)
        h.run(s)
        #expect(h.systems == [.fourPinch, .fourSpread])
    }

    @Test func threeFingerDragOption() {
        var t = GestureTuning(); t.threeFingerDrag = true
        let h = Harness(tuning: t)
        var s = h.stream()
        let from = [(0.4, 0.5), (0.5, 0.5), (0.6, 0.5)]
        s.move(ids: [1, 2, 3], from: from, to: from.map { ($0.0 + 0.2, $0.1) }, steps: 10)
        h.run(s)
        #expect(h.downs.count == 1 && h.ups.count == 1 && h.drags > 3)
        #expect(h.systems.isEmpty)
    }

    @Test func cancelAllClosesEverything() {
        let h = Harness()
        var s = h.stream()
        s.move(ids: [1], from: [(0.3, 0.3)], to: [(0.3, 0.3)], steps: 70, lift: false)
        h.run(s, settle: 0)
        #expect(h.downs.count == 1)
        h.pipeline.cancel(now: 99_000_000_000)
        #expect(balanceViolation(h.actions) == nil)
    }
}

@Suite struct PropertyTests {
    /// Random contact streams must never leave a button down or a phase unterminated.
    @Test(arguments: 0..<40) func randomStreamsStayBalanced(seed: Int) {
        var rng = SplitMix(state: UInt64(seed) &* 7919 &+ 1)
        var t = GestureTuning()
        t.mode = Bool.random(using: &rng) ? .iosStyle : .directPress
        t.threeFingerDrag = Bool.random(using: &rng)
        let h = Harness(descriptor: Bool.random(using: &rng) ? SyntheticDescriptors.hybrid2 : SyntheticDescriptors.parallel10, tuning: t)
        var s = h.stream()
        var fingers: [UInt32: (Double, Double)] = [:]
        var nextID: UInt32 = 1
        for _ in 0..<400 {
            let r = Int.random(in: 0..<100, using: &rng)
            if r < 6 && fingers.count < 6 {
                fingers[nextID] = (Double.random(in: 0...1, using: &rng), Double.random(in: 0...1, using: &rng))
                nextID += 1
            } else if r < 11, let k = fingers.keys.randomElement(using: &rng) {
                fingers[k] = nil
            } else if r < 13 {
                s.idle(seconds: Double.random(in: 0...0.6, using: &rng))
            }
            for k in fingers.keys {
                let p = fingers[k]!
                fingers[k] = (min(max(p.0 + Double.random(in: -0.02...0.02, using: &rng), 0), 1),
                              min(max(p.1 + Double.random(in: -0.02...0.02, using: &rng), 0), 1))
            }
            // Sometimes drop the lift report entirely (firmware bug simulation): just omit the finger.
            s.frame(fingers.sorted { $0.key < $1.key }.map { RawContact(id: $0.key, tip: true, confident: true, x: $0.value.0, y: $0.value.1) })
        }
        s.frame([])
        h.run(s, settle: 6)
        #expect(balanceViolation(h.actions) == nil, "seed \(seed)")
    }
}
