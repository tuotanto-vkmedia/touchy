/// Palm and accidental-touch rejection (spec §8.5). Runs after coordinate mapping,
/// removes rejected contacts from the frame in place, and remembers them until they lift.
public final class ContactFilter {
    private let rejected: FixedBuffer<UInt32>
    private var touching = 0

    /// Contacts wider or taller than this fraction of the panel are palms.
    public var palmSizeFraction: Double = 0.12
    /// New contacts whose global y is below this line are ignored while another contact is active.
    public var bottomRejectY: Double = .infinity

    public init(capacity: Int = 20) {
        rejected = FixedBuffer(capacity: capacity * 2, filler: 0)
    }

    @inline(__always) private func isRejected(_ id: UInt32) -> Int {
        for i in 0..<rejected.count where rejected[i] == id { return i }
        return -1
    }

    @inline(__always)
    public func apply(_ frame: TouchFrame) {
        let pts = frame.points
        var activeAccepted = touching
        var i = 0
        while i < pts.count {
            let p = pts[i]
            let r = isRejected(p.id)
            if r >= 0 {
                if !p.phase.isTouching { rejected.swapRemove(at: r) }
                pts.remove(at: i)
                continue
            }
            let palm = (p.width >= 0 && p.width > palmSizeFraction) || (p.height >= 0 && p.height > palmSizeFraction)
            if p.phase == .began && (palm || (p.y > bottomRejectY && activeAccepted > 0)) {
                rejected.append(p.id)
                pts.remove(at: i)
                continue
            }
            if p.phase == .moved && palm {
                // Grew into a palm: cancel it once, then ignore it.
                rejected.append(p.id)
                pts[i].phase = .cancelled
            }
            if p.phase == .began { activeAccepted += 1 }
            i += 1
        }
        touching = frame.touchingCount
    }

    public func reset() { rejected.removeAll(); touching = 0 }
}
