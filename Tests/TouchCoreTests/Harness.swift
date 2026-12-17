@testable import TouchCore

/// Drives a full pipeline with a synthetic stream and a simulated 120 Hz display link.
final class Harness {
    let pipeline: TouchPipeline
    var actions: [SynthAction] = []
    var frames: [[TouchPoint]] = []
    private var nextTick: UInt64 = 0

    init(descriptor: [UInt8] = SyntheticDescriptors.hybrid2,
         tuning: GestureTuning = GestureTuning(),
         geometry: DisplayGeometry = DisplayGeometry(originX: 0, originY: 0, width: 1000, height: 1000)) {
        let layout = ReportLayout.build(from: try! DescriptorParser.parse(descriptor))
        pipeline = TouchPipeline(layout: layout, tuning: tuning)
        pipeline.geometry = geometry
        pipeline.sink = { [unowned self] in self.actions.append($0) }
        pipeline.frameObserver = { [unowned self] f in self.frames.append(f.points.toArray()) }
    }

    var layout: ReportLayout { pipeline.layout }
    func stream() -> SyntheticStream { SyntheticStream(layout: layout) }

    func run(_ s: SyntheticStream, settle: Double = 4) {
        guard let first = s.reports.first else { return }
        if nextTick == 0 { nextTick = first.time }
        for r in s.reports {
            tick(until: r.time)
            r.bytes.withUnsafeBytes { _ = pipeline.handleReport($0, timestamp: r.time) }
        }
        tick(until: (s.reports.last?.time ?? 0) + UInt64(settle * 1e9))
    }

    func tick(until t: UInt64) {
        while nextTick < t {
            pipeline.tick(now: nextTick)
            nextTick += 8_333_333
        }
    }

    // Queries
    var downs: [SynthAction] { actions.filter { if case .mouseDown = $0 { return true }; return false } }
    var ups: [SynthAction] { actions.filter { if case .mouseUp = $0 { return true }; return false } }
    var drags: Int { actions.filter { if case .mouseDragged = $0 { return true }; return false }.count }
    func scrolls(_ phase: GesturePhase) -> [SynthAction] {
        actions.filter { if case .scroll(let p, _, _) = $0 { return p == phase }; return false }
    }
    func momentum(_ phase: MomentumPhase) -> [SynthAction] {
        actions.filter { if case .momentum(let p, _, _) = $0 { return p == phase }; return false }
    }
    var magnifies: [SynthAction] { actions.filter { if case .magnify = $0 { return true }; return false } }
    var rotates: [SynthAction] { actions.filter { if case .rotate = $0 { return true }; return false } }
    var systems: [SystemGesture] { actions.compactMap { if case .system(let g, _, _) = $0 { return g }; return nil } }
}

/// Returns a description of the first protocol violation, or nil if the stream is balanced.
func balanceViolation(_ actions: [SynthAction]) -> String? {
    var down: MouseButton? = nil
    var mayBegin = false, scroll = false, momentum = false, magnify = false, rotate = false
    for (i, a) in actions.enumerated() {
        switch a {
        case .mouseDown(let b, _, _, _):
            if down != nil { return "#\(i) down while \(down!) down" }
            down = b
        case .mouseUp(let b, _, _, _):
            if down != b { return "#\(i) up(\(b)) without down" }
            down = nil
        case .mouseDragged:
            if down == nil { return "#\(i) drag without down" }
        case .scroll(let p, _, _):
            switch p {
            case .mayBegin:
                if scroll { return "#\(i) mayBegin during scroll" }
                mayBegin = true
            case .began:
                if scroll { return "#\(i) began twice" }
                scroll = true; mayBegin = false
            case .changed:
                if !scroll { return "#\(i) changed without began" }
            case .ended, .cancelled:
                if scroll { scroll = false } else if mayBegin { mayBegin = false } else { return "#\(i) scroll end without begin" }
            }
        case .momentum(let p, _, _):
            switch p {
            case .begin:
                if momentum || scroll { return "#\(i) momentum begin while active" }
                momentum = true
            case .continue:
                if !momentum { return "#\(i) momentum continue without begin" }
            case .end:
                if !momentum { return "#\(i) momentum end without begin" }
                momentum = false
            }
        case .magnify(let p, _, _, _):
            if p == .began { if magnify { return "#\(i) magnify began twice" }; magnify = true }
            else if p == .changed { if !magnify { return "#\(i) magnify changed without began" } }
            else { if !magnify { return "#\(i) magnify end without began" }; magnify = false }
        case .rotate(let p, _, _, _):
            if p == .began { if rotate { return "#\(i) rotate began twice" }; rotate = true }
            else if p == .changed { if !rotate { return "#\(i) rotate changed without began" } }
            else { if !rotate { return "#\(i) rotate end without began" }; rotate = false }
        default:
            break
        }
    }
    if down != nil { return "button left down" }
    if scroll || mayBegin { return "scroll left open" }
    if momentum { return "momentum left open" }
    if magnify || rotate { return "magnify/rotate left open" }
    return nil
}

/// Deterministic RNG for property tests.
struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
