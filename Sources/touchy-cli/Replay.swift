import Foundation
import TouchyHID
import TouchCore

enum Replay {
    /// Runs reports through the full pipeline with a simulated 120 Hz tick and prints actions.
    static func run(layout: ReportLayout, reports: [TTrace.Report], width: Double, height: Double, direct: Bool, quiet: Bool = false) -> [SynthAction] {
        var tuning = GestureTuning()
        if direct { tuning.mode = .directPress }
        let p = TouchPipeline(layout: layout, tuning: tuning)
        p.geometry = DisplayGeometry(originX: 0, originY: 0, width: width, height: height)
        var out: [SynthAction] = []
        var now: UInt64 = 0
        p.sink = { a in
            out.append(a)
            if !quiet { print(String(format: "%9.3f ms  ", Double(now) / 1e6) + a.description) }
        }
        guard let first = reports.first else { return out }
        var tick = first.time
        for r in reports {
            while tick < r.time { now = tick; p.tick(now: tick); tick += 8_333_333 }
            now = r.time
            r.bytes.withUnsafeBytes { _ = p.handleReport($0, timestamp: r.time) }
        }
        let end = (reports.last?.time ?? 0) + 5_000_000_000
        while tick < end { now = tick; p.tick(now: tick); tick += 8_333_333 }
        if !quiet {
            print("— \(reports.count) reports, \(p.assembler.completeFrames) frames, \(p.assembler.partialFrames) incomplete, \(out.count) actions")
        }
        return out
    }

    static func file(_ path: String, width: Double, height: Double, direct: Bool) {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { fail("can't read \(path)") }
        let t: TTrace
        do { t = try TTrace.parse(text) } catch { fail("bad .ttrace: \(error)") }
        guard let parsed = try? DescriptorParser.parse(t.descriptor) else { fail("descriptor unreadable") }
        let layout = ReportLayout.build(from: parsed)
        print("\(t.name) — \(t.reports.count) reports\n\(layout)\n")
        _ = run(layout: layout, reports: t.reports, width: width, height: height, direct: direct)
    }

    static func synthetic(_ name: String, width: Double, height: Double, direct: Bool) {
        let layout = ReportLayout.build(from: try! DescriptorParser.parse(SyntheticDescriptors.hybrid2))
        let names = name == "all" ? ["tap", "doubletap", "scroll", "longpress", "pinch", "rotate", "swipe3"] : [name]
        for n in names {
            var s = SyntheticStream(layout: layout)
            switch n {
            case "tap": s.tap(at: (0.5, 0.5))
            case "doubletap": s.tap(at: (0.5, 0.5)); s.idle(seconds: 0.1); s.tap(at: (0.5, 0.5))
            case "scroll": s.move(ids: [1], from: [(0.5, 0.8)], to: [(0.5, 0.3)], steps: 10)
            case "longpress":
                s.move(ids: [1], from: [(0.3, 0.3)], to: [(0.3, 0.3)], steps: 70, lift: false)
                s.move(ids: [1], from: [(0.3, 0.3)], to: [(0.6, 0.5)], steps: 10)
            case "pinch": s.move(ids: [1, 2], from: [(0.45, 0.5), (0.55, 0.5)], to: [(0.25, 0.5), (0.75, 0.5)], steps: 12)
            case "rotate":
                for k in 0...12 {
                    let a = Double(k) / 12 * .pi / 3
                    s.frame([RawContact(id: 1, tip: true, confident: true, x: 0.5 - 0.1 * cos(a), y: 0.5 - 0.1 * sin(a)),
                             RawContact(id: 2, tip: true, confident: true, x: 0.5 + 0.1 * cos(a), y: 0.5 + 0.1 * sin(a))])
                }
                s.liftAll(ids: [1, 2], at: [(0.45, 0.41), (0.55, 0.59)])
            case "swipe3":
                let from = [(0.4, 0.6), (0.5, 0.6), (0.6, 0.6)]
                s.move(ids: [1, 2, 3], from: from, to: from.map { ($0.0, $0.1 - 0.3) }, steps: 10)
            default: fail("unknown synthetic gesture \(n)")
            }
            print("=== \(n) ===")
            _ = run(layout: layout, reports: s.reports, width: width, height: height, direct: direct)
            print("")
        }
    }
}

enum Bench {
    /// Replays a 10-finger stream `iterations` reports long through decode + assemble + map +
    /// filter + gesture engine and checks p99 against the budget (spec §10).
    static func run(file: String?, iterations: Int, budgetMicros: Double) -> Bool {
        let layout: ReportLayout
        var reports: [TTrace.Report]
        if let file {
            guard let text = try? String(contentsOfFile: file, encoding: .utf8), let t = try? TTrace.parse(text),
                  let parsed = try? DescriptorParser.parse(t.descriptor) else { fail("can't load \(file)") }
            layout = ReportLayout.build(from: parsed)
            reports = t.reports
        } else {
            layout = ReportLayout.build(from: try! DescriptorParser.parse(SyntheticDescriptors.hybrid2))
            var s = SyntheticStream(layout: layout)
            s.tenFingerCircles(frames: 2000)
            reports = s.reports
        }
        guard !reports.isEmpty else { fail("no reports") }
        print("Bench: \(iterations) reports, \(layout.maxSlotsPerReport) slot(s)/report, source: \(file ?? "synthetic 10-finger hybrid")")

        // Stage 1: decode + assemble only.
        let decoder = ReportDecoder(layout: layout)
        let assembler = FrameAssembler(maxContacts: 20)
        let contacts = FixedBuffer(capacity: 20, filler: RawContact.zero)
        let frame = TouchFrame(capacity: 20)
        var header = DecodedHeader()
        var stage1 = [UInt64](repeating: 0, count: iterations)
        var full = [UInt64](repeating: 0, count: iterations)
        let span = (reports.last!.time - reports.first!.time) + 8_333_333
        for i in 0..<iterations {
            let r = reports[i % reports.count]
            let ts = r.time + UInt64(i / reports.count) * span
            let t0 = mach_absolute_time()
            r.bytes.withUnsafeBytes { p in
                _ = decoder.decode(p, into: contacts, header: &header)
                _ = assembler.ingest(contacts: contacts, contactCount: header.contactCount, timestamp: ts, into: frame)
            }
            stage1[i] = mach_absolute_time() - t0
        }

        // Stage 2: the whole pipeline the HID callback runs (minus CGEventPost).
        let p = TouchPipeline(layout: layout)
        p.geometry = DisplayGeometry(originX: -1920, originY: 1080, width: 1920, height: 1080)
        var actions = 0
        p.sink = { _ in actions &+= 1 }
        for i in 0..<iterations {
            let r = reports[i % reports.count]
            let ts = r.time + UInt64(i / reports.count) * span
            let t0 = mach_absolute_time()
            r.bytes.withUnsafeBytes { _ = p.handleReport($0, timestamp: ts) }
            if i % 4 == 0 { p.tick(now: ts) }
            full[i] = mach_absolute_time() - t0
        }

        func stats(_ v: [UInt64]) -> (Double, Double, Double) {
            let s = v.map { Double(HostClock.nanos($0)) / 1000 }.sorted()
            return (s[s.count / 2], s[Int(Double(s.count) * 0.99)], s.last!)
        }
        let (a50, a99, amax) = stats(stage1)
        let (b50, b99, bmax) = stats(full)
        print(String(format: "decode+assemble     p50 %6.2f µs   p99 %6.2f µs   max %7.2f µs   (budget p99 50 µs)", a50, a99, amax))
        print(String(format: "full pipeline       p50 %6.2f µs   p99 %6.2f µs   max %7.2f µs   (budget p99 %.0f µs)", b50, b99, bmax, budgetMicros))
        print("actions produced: \(actions)")
        let ok = a99 <= 50 && b99 <= budgetMicros
        print(ok ? "PASS" : "FAIL: over budget")
        return ok
    }
}
