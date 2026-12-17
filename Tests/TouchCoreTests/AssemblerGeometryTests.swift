import Testing
@testable import TouchCore

@Suite struct AssemblerTests {
    func setup(_ desc: [UInt8]) -> (ReportLayout, ReportDecoder, FrameAssembler, FixedBuffer<RawContact>, TouchFrame) {
        let layout = ReportLayout.build(from: try! DescriptorParser.parse(desc))
        return (layout, ReportDecoder(layout: layout), FrameAssembler(), FixedBuffer(capacity: 20, filler: .zero), TouchFrame())
    }

    func feed(_ bytes: [UInt8], _ d: ReportDecoder, _ a: FrameAssembler, _ c: FixedBuffer<RawContact>, _ f: TouchFrame, t: UInt64) -> Bool {
        var h = DecodedHeader()
        return bytes.withUnsafeBytes { p in
            _ = d.decode(p, into: c, header: &h)
            return a.ingest(contacts: c, contactCount: h.contactCount, timestamp: t, into: f)
        }
    }

    @Test func hybridFrameSpansReports() {
        let (layout, d, a, c, f) = setup(SyntheticDescriptors.hybrid2)
        let contacts = (1...5).map { RawContact(id: UInt32($0), tip: true, confident: true, x: Double($0) / 10, y: 0.5) }
        let reports = ReportEncoder.encodeFrame(layout: layout, contacts: contacts)
        #expect(reports.count == 3)
        #expect(!feed(reports[0], d, a, c, f, t: 1))
        #expect(!feed(reports[1], d, a, c, f, t: 2))
        #expect(feed(reports[2], d, a, c, f, t: 3))
        #expect(f.points.count == 5)
        #expect(f.points.toArray().allSatisfy { $0.phase == .began })
    }

    @Test func droppedLiftIsDetected() {
        let (layout, d, a, c, f) = setup(SyntheticDescriptors.hybrid2)
        let two = [RawContact(id: 1, tip: true, confident: true, x: 0.1, y: 0.1),
                   RawContact(id: 2, tip: true, confident: true, x: 0.2, y: 0.2)]
        for r in ReportEncoder.encodeFrame(layout: layout, contacts: two) { _ = feed(r, d, a, c, f, t: 1) }
        // Next frame only contains contact 2 — contact 1 vanished with no Tip Switch = 0.
        let one = [RawContact(id: 2, tip: true, confident: true, x: 0.25, y: 0.2)]
        for r in ReportEncoder.encodeFrame(layout: layout, contacts: one) { _ = feed(r, d, a, c, f, t: 2) }
        let pts = f.points.toArray()
        #expect(pts.first { $0.id == 1 }?.phase == .ended)
        #expect(pts.first { $0.id == 2 }?.phase == .moved)
    }

    @Test func lowConfidenceIsCancelled() {
        let (layout, d, a, c, f) = setup(SyntheticDescriptors.parallel10)
        _ = feed(ReportEncoder.encode(layout: layout, contacts: [RawContact(id: 7, tip: true, confident: true, x: 0.5, y: 0.5)]), d, a, c, f, t: 1)
        _ = feed(ReportEncoder.encode(layout: layout, contacts: [RawContact(id: 7, tip: true, confident: false, x: 0.5, y: 0.5)]), d, a, c, f, t: 2)
        #expect(f.points[0].phase == .cancelled)
    }

    @Test func staleFrameIsFlushed() {
        let (layout, d, a, c, f) = setup(SyntheticDescriptors.hybrid2)
        let contacts = (1...3).map { RawContact(id: UInt32($0), tip: true, confident: true, x: 0.5, y: 0.5) }
        let reports = ReportEncoder.encodeFrame(layout: layout, contacts: contacts)
        #expect(!feed(reports[0], d, a, c, f, t: 1_000_000))
        #expect(!a.flushIfStale(now: 2_000_000, into: f))
        #expect(a.flushIfStale(now: 20_000_000, into: f))
        #expect(f.partial && f.points.count == 2)
    }

    @Test func palmFilterRejectsLargeContacts() {
        let frame = TouchFrame()
        frame.points.append(TouchPoint(id: 1, phase: .began, nx: 0.5, ny: 0.5, width: 0.3, height: 0.3))
        frame.points.append(TouchPoint(id: 2, phase: .began, nx: 0.2, ny: 0.2, width: 0.01, height: 0.01))
        let filter = ContactFilter()
        filter.apply(frame)
        #expect(frame.points.toArray().map(\.id) == [2])
        frame.points.removeAll()
        frame.points.append(TouchPoint(id: 1, phase: .moved, nx: 0.5, ny: 0.5, width: 0.01, height: 0.01))
        filter.apply(frame)
        #expect(frame.points.isEmpty, "a rejected contact stays rejected until it lifts")
    }
}

@Suite struct GeometryTests {
    @Test func negativeOriginDisplay() {
        // Touch screen left of and below the main display.
        let g = DisplayGeometry(originX: -1920, originY: 1080, width: 1920, height: 1080)
        let (x, y) = g.map(nx: 0.5, ny: 0.5)
        #expect(x == -960 && y == 1620)
        let corner = g.map(nx: 0, ny: 0)
        #expect(corner.x == -1920 && corner.y == 1080)
        let far = g.map(nx: 1, ny: 1)
        #expect(far.x < 0 && far.y < 2160, "stays inside the display")
    }

    @Test(arguments: [0, 90, 180, 270]) func rotationRoundTrips(rotation: Int) {
        for (u, v) in [(0.1, 0.2), (0.9, 0.3), (0.5, 0.5)] {
            let (x, y) = DisplayGeometry.rotate(u, v, by: rotation)
            let (u2, v2) = DisplayGeometry.unrotate(x, y, by: rotation)
            #expect(abs(u - u2) < 1e-12 && abs(v - v2) < 1e-12)
        }
    }

    @Test func rotation90MapsPanelTopToScreenRight() {
        let g = DisplayGeometry(originX: 0, originY: 0, width: 1080, height: 1920, rotation: 90)
        let (x, y) = g.map(nx: 0, ny: 0) // panel's native top-left corner
        #expect(x > 1070 && y == 0)
    }

    @Test func calibrationSolverRecoversAffine() throws {
        let truth = Affine2D(a: 0.95, b: 0.02, c: -0.01, d: 1.03, tx: 0.03, ty: -0.02)
        let raw = [(0.1, 0.1), (0.9, 0.1), (0.9, 0.9), (0.1, 0.9)]
        let target = raw.map { truth.apply($0.0, $0.1) }
        let solved = try #require(CalibrationSolver.solve(raw: raw, target: target))
        for (p, t) in zip(raw, target) {
            let (u, v) = solved.apply(p.0, p.1)
            #expect(abs(u - t.0) < 1e-9 && abs(v - t.1) < 1e-9)
        }
        #expect(CalibrationSolver.solve(raw: [(0.1, 0.1), (0.2, 0.2), (0.3, 0.3)], target: [(0, 0), (1, 1), (0, 1)]) == nil)
    }

    @Test func ttraceRoundTrip() throws {
        var t = TTrace(name: "Test Panel", vendorID: 1234, productID: 42, descriptor: SyntheticDescriptors.hybrid2)
        t.reports = [.init(time: 5, bytes: [1, 2, 3]), .init(time: 9, bytes: [0xff])]
        let parsed = try TTrace.parse(t.serialized())
        #expect(parsed.name == "Test Panel" && parsed.vendorID == 1234 && parsed.productID == 42)
        #expect(parsed.descriptor == SyntheticDescriptors.hybrid2)
        #expect(parsed.reports.map(\.bytes) == [[1, 2, 3], [0xff]])
    }

    @Test func lenientTuningDecodingKeepsDefaults() {
        let t = GestureTuning.decodeLenient(Data(#"{"tapSlop": 12}"#.utf8))
        #expect(t.tapSlop == 12 && t.longPressDelay == 0.45)
    }
}

import Foundation
