import Foundation

/// Generates realistic report streams from scripted finger motion, for tests, the bench
/// and `touchy-cli replay --synthetic`.
public struct SyntheticStream {
    public let layout: ReportLayout
    public var reportIntervalNs: UInt64 = 8_333_333 // 120 Hz
    public private(set) var reports: [TTrace.Report] = []
    public private(set) var time: UInt64 = 1_000_000_000

    public init(layout: ReportLayout) { self.layout = layout }

    /// Appends one frame (split into hybrid reports as the layout requires).
    public mutating func frame(_ contacts: [RawContact]) {
        for r in ReportEncoder.encodeFrame(layout: layout, contacts: contacts, scanTime: Int64(time / 100_000 % 65536)) {
            reports.append(.init(time: time, bytes: r))
        }
        time += reportIntervalNs
    }

    public mutating func idle(seconds: Double) {
        time += UInt64(seconds * 1e9)
    }

    /// Fingers given as normalized positions over `steps` frames; lift after.
    public mutating func move(ids: [UInt32], from: [(Double, Double)], to: [(Double, Double)], steps: Int, lift: Bool = true) {
        for s in 0...steps {
            let f = steps == 0 ? 1 : Double(s) / Double(steps)
            frame(ids.indices.map { i in
                RawContact(id: ids[i], tip: true, confident: true,
                           x: from[i].0 + (to[i].0 - from[i].0) * f,
                           y: from[i].1 + (to[i].1 - from[i].1) * f)
            })
        }
        if lift { liftAll(ids: ids, at: to) }
    }

    public mutating func liftAll(ids: [UInt32], at: [(Double, Double)]) {
        frame(ids.indices.map { RawContact(id: ids[$0], tip: false, confident: true, x: at[$0].0, y: at[$0].1) })
        frame([])
    }

    public mutating func tap(at p: (Double, Double), id: UInt32 = 1) {
        move(ids: [id], from: [p], to: [p], steps: 6)
    }

    /// Ten fingers moving in circles — the latency-bench workload.
    public mutating func tenFingerCircles(frames: Int) {
        for f in 0..<frames {
            let phase = Double(f) * 0.05
            frame((0..<10).map { i in
                let a = phase + Double(i) * 0.628
                return RawContact(id: UInt32(i + 1), tip: true, confident: true,
                                  x: 0.5 + 0.3 * cos(a), y: 0.5 + 0.3 * sin(a), width: 0.02, height: 0.02)
            })
        }
    }

    public func trace(name: String = "synthetic") -> TTrace {
        TTrace(name: name, vendorID: 0, productID: 0, descriptor: [], reports: reports)
    }
}
