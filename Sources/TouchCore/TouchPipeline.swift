import Foundation

/// The complete per-device pipeline: decode → assemble → map → filter → gesture → sink.
///
/// Everything is allocated in `init`; `handleReport` and `tick` don't allocate.
/// Not thread-safe: the app drives one pipeline from its HID thread only.
public final class TouchPipeline {
    public let layout: ReportLayout
    public let decoder: ReportDecoder
    public let assembler: FrameAssembler
    public let filter: ContactFilter
    public let engine: GestureEngine
    public let contacts: FixedBuffer<RawContact>
    public let frame: TouchFrame
    public var header = DecodedHeader()

    /// Where the touch lands. nil = not bound to a display: touches are dropped.
    public var geometry: DisplayGeometry?
    /// When true (identify / calibrate overlays), frames reach `frameObserver` but nothing is synthesized.
    public var suppressOutput = false
    /// Receives every synthesized action, in order.
    public var sink: (SynthAction) -> Void = { _ in }
    /// Sees every frame after mapping (visualizer, identify, calibration). Keep it cheap.
    public var frameObserver: ((TouchFrame) -> Void)? = nil

    public private(set) var lastDigitizerReport: UInt64 = 0
    public private(set) var reportsHandled: UInt64 = 0
    /// Reports the decoder understood, and finished frames (touch data that reached the app).
    public private(set) var reportsDecoded: UInt64 = 0
    public private(set) var framesDelivered: UInt64 = 0

    public init(layout: ReportLayout, tuning: GestureTuning = GestureTuning(), quirks: DeviceQuirks = DeviceQuirks(), maxContacts: Int = 10) {
        self.layout = layout
        let cap = min(max(maxContacts, 10, layout.maxSlotsPerReport), 20)
        decoder = ReportDecoder(layout: layout, quirks: quirks)
        assembler = FrameAssembler(maxContacts: cap)
        assembler.extraTimeoutNs = UInt64(max(quirks.extraReportDelayMs, 0) * 1_000_000)
        filter = ContactFilter(capacity: cap)
        engine = GestureEngine(tuning: tuning)
        contacts = FixedBuffer(capacity: cap, filler: .zero)
        frame = TouchFrame(capacity: cap)
        applyTuning(tuning)
    }

    public func applyTuning(_ t: GestureTuning) {
        engine.tuning = t
        filter.palmSizeFraction = t.palmSizeFraction
    }

    /// Handles one raw input report. Returns true when it completed a frame.
    @discardableResult @inline(__always)
    public func handleReport(_ bytes: UnsafeRawBufferPointer, timestamp: UInt64) -> Bool {
        reportsHandled &+= 1
        guard decoder.decode(bytes, into: contacts, header: &header) else { return false }
        reportsDecoded &+= 1
        if header.kind == .absoluteMouse {
            // Mouse-emulation reports only count while the digitizer collection is silent.
            if layout.hasDigitizerReports && lastDigitizerReport > 0 && timestamp &- lastDigitizerReport < 1_000_000_000 {
                return false
            }
        } else {
            lastDigitizerReport = timestamp
        }
        guard assembler.ingest(contacts: contacts, contactCount: header.contactCount, timestamp: timestamp, into: frame) else {
            return false
        }
        deliverFrame()
        return true
    }

    @inline(__always) func deliverFrame() {
        framesDelivered &+= 1
        if let g = geometry {
            g.map(frame)
        } else {
            let pts = frame.points
            for i in 0..<pts.count { pts[i].x = pts[i].nx; pts[i].y = pts[i].ny }
        }
        frameObserver?(frame)
        guard geometry != nil, !suppressOutput else { return }
        filter.apply(frame)
        engine.process(frame)
        flush()
    }

    /// Long-press detection, momentum and the hybrid-frame timeout.
    @inline(__always) public func tick(now: UInt64) {
        if assembler.flushIfStale(now: now, into: frame) { deliverFrame() }
        engine.tick(now: now)
        flush()
    }

    public var needsTicks: Bool { engine.needsTicks || assembler.hasFrameInProgress }

    /// Ends the gesture in flight but keeps tracking contacts, so fingers still down stay
    /// ignored until they lift (pointer ownership moved to another touch device).
    public func cancelGesture() {
        engine.cancelAll()
        flush()
    }

    /// Ends everything in flight (pointer handed to another device, pause, display lost, removal).
    public func cancel(now: UInt64) {
        engine.cancelAll()
        flush()
        _ = assembler.reset(into: frame, timestamp: now)
        frame.points.removeAll()
        filter.reset()
    }

    @inline(__always) func flush() {
        let out = engine.out
        for i in 0..<out.count { sink(out[i]) }
        out.removeAll()
    }
}
