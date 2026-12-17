/// Turns decoded reports into complete touch frames.
///
/// Parallel mode: one report carries every contact. Hybrid mode (common on 10-point
/// panels): a frame is split across reports; only the first has a non-zero Contact Count.
/// Contacts are tracked by Contact Identifier, and a contact that silently disappears
/// is reported as lifted (some firmware never sends the Tip Switch = 0 report).

public enum ContactPhase: UInt8, Sendable {
    case began, moved, ended, cancelled
    @inline(__always) public var isTouching: Bool { self == .began || self == .moved }
}

public struct TouchPoint: Sendable, Equatable {
    public var id: UInt32
    public var phase: ContactPhase
    /// Normalized panel coordinates (0…1, native orientation).
    public var nx: Double
    public var ny: Double
    /// Global display coordinates in points (filled by `DisplayGeometry`).
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var pressure: Double

    public static let zero = TouchPoint(id: 0, phase: .ended, nx: 0, ny: 0, x: 0, y: 0, width: -1, height: -1, pressure: -1)
    public init(id: UInt32, phase: ContactPhase, nx: Double, ny: Double, x: Double = 0, y: Double = 0,
                width: Double = -1, height: Double = -1, pressure: Double = -1) {
        self.id = id; self.phase = phase; self.nx = nx; self.ny = ny; self.x = x; self.y = y
        self.width = width; self.height = height; self.pressure = pressure
    }
}

/// A reusable frame. Owned by the device pipeline, refilled for every frame.
public final class TouchFrame {
    /// Host time in nanoseconds.
    public var timestamp: UInt64 = 0
    /// True when the frame was emitted by the timeout before all contacts arrived.
    public var partial = false
    public let points: FixedBuffer<TouchPoint>

    public init(capacity: Int = 20) {
        points = FixedBuffer(capacity: capacity, filler: .zero)
    }

    public var touchingCount: Int {
        var n = 0
        for i in 0..<points.count where points[i].phase.isTouching { n += 1 }
        return n
    }
}

public final class FrameAssembler {
    struct Tracked { var id: UInt32; var seen: Bool; var last: TouchPoint }

    private let pending: FixedBuffer<RawContact>
    private let active: FixedBuffer<Tracked>
    private var expected = 0
    private var inProgress = false
    private var lastReportTime: UInt64 = 0
    /// Exponential moving average of the report interval (ns).
    public private(set) var reportIntervalNs: Double = 0
    public private(set) var partialFrames = 0
    public private(set) var completeFrames = 0
    public var extraTimeoutNs: UInt64 = 0
    public let capacity: Int

    public init(maxContacts: Int = 20) {
        capacity = min(max(maxContacts, 10), 20)
        pending = FixedBuffer(capacity: capacity, filler: .zero)
        active = FixedBuffer(capacity: capacity, filler: Tracked(id: 0, seen: false, last: .zero))
    }

    public var hasActiveContacts: Bool { !active.isEmpty }
    public var hasFrameInProgress: Bool { inProgress }

    /// Measured report rate in Hz (0 until enough reports were seen).
    public var reportRateHz: Double { reportIntervalNs > 0 ? 1e9 / reportIntervalNs : 0 }

    /// Feeds one decoded report. Returns true when `frame` now holds a complete frame.
    @inline(__always)
    public func ingest(contacts: FixedBuffer<RawContact>, contactCount: Int, timestamp: UInt64, into frame: TouchFrame) -> Bool {
        if lastReportTime > 0 && timestamp > lastReportTime {
            let dt = Double(timestamp - lastReportTime)
            if dt < 100_000_000 { reportIntervalNs = reportIntervalNs == 0 ? dt : reportIntervalNs * 0.9 + dt * 0.1 }
        }
        lastReportTime = timestamp

        if contactCount < 0 {
            // No Contact Count field: every report is a whole frame.
            pending.removeAll()
            for i in 0..<contacts.count { pending.append(contacts[i]) }
            build(into: frame, timestamp: timestamp, partial: false)
            return true
        }

        if contactCount > 0 {
            if inProgress { partialFrames += 1 } // superseded; the new frame carries every contact again
            pending.removeAll()
            expected = min(contactCount, capacity)
            inProgress = true
            take(contacts)
        } else if inProgress {
            take(contacts)
        } else {
            // Count 0 outside a frame: nothing is touching.
            pending.removeAll()
            build(into: frame, timestamp: timestamp, partial: false)
            return true
        }

        if pending.count >= expected {
            inProgress = false
            build(into: frame, timestamp: timestamp, partial: false)
            return true
        }
        return false
    }

    @inline(__always) private func take(_ contacts: FixedBuffer<RawContact>) {
        var i = 0
        while i < contacts.count && pending.count < expected {
            pending.append(contacts[i])
            i += 1
        }
    }

    /// Emits an incomplete frame if the rest didn't arrive within 2× the report interval.
    public func flushIfStale(now: UInt64, into frame: TouchFrame) -> Bool {
        guard inProgress, now > lastReportTime else { return false }
        let limit = UInt64(max(reportIntervalNs * 2, 4_000_000)) + extraTimeoutNs
        guard now - lastReportTime > limit else { return false }
        inProgress = false
        partialFrames += 1
        build(into: frame, timestamp: now, partial: true)
        return true
    }

    /// Lifts every active contact as cancelled (device removed, paused, display lost).
    public func reset(into frame: TouchFrame, timestamp: UInt64) -> Bool {
        inProgress = false
        pending.removeAll()
        frame.points.removeAll()
        frame.timestamp = timestamp
        frame.partial = false
        for i in 0..<active.count {
            var p = active[i].last
            p.phase = .cancelled
            frame.points.append(p)
        }
        active.removeAll()
        return !frame.points.isEmpty
    }

    @inline(__always)
    private func build(into frame: TouchFrame, timestamp: UInt64, partial: Bool) {
        completeFrames &+= 1
        frame.points.removeAll()
        frame.timestamp = timestamp
        frame.partial = partial
        for i in 0..<active.count { active[i].seen = false }

        for i in 0..<pending.count {
            let c = pending[i]
            var idx = -1
            for j in 0..<active.count where active[j].id == c.id { idx = j; break }
            if idx >= 0 && active[idx].seen { continue } // duplicate id within a frame
            if c.tip && c.confident {
                let p = TouchPoint(id: c.id, phase: idx >= 0 ? .moved : .began, nx: c.x, ny: c.y,
                                   width: c.width, height: c.height, pressure: c.pressure)
                if idx >= 0 {
                    active[idx].seen = true
                    active[idx].last = p
                } else if !active.append(Tracked(id: c.id, seen: true, last: p)) {
                    continue // more contacts than capacity: ignore the extra one
                }
                frame.points.append(p)
            } else if idx >= 0 {
                var p = active[idx].last
                p.phase = c.confident ? .ended : .cancelled
                if c.tip == false && c.confident { p.nx = c.x; p.ny = c.y }
                frame.points.append(p)
                active.swapRemove(at: idx)
            }
        }
        // Contacts that vanished without a lift report.
        var j = 0
        while j < active.count {
            if !active[j].seen {
                var p = active[j].last
                p.phase = .ended
                frame.points.append(p)
                active.swapRemove(at: j)
            } else {
                j += 1
            }
        }
    }
}
