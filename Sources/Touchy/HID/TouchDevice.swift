import Foundation
import IOKit.hid
import CoreGraphics
import CRing
import TouchyHID
import TouchCore

/// Interfaces of one physical panel (digitizer + mouse-emulation) share this,
/// so the mouse interface stays silent while the digitizer is talking.
final class DeviceGroup {
    var lastDigitizerReport: UInt64 = 0
    @inline(__always) func digitizerActive(_ now: UInt64) -> Bool {
        lastDigitizerReport > 0 && now &- lastDigitizerReport < 1_000_000_000
    }
}

/// C callback for raw input reports. Entry point of the hot path.
private let inputReportCallback: IOHIDReportCallback = { context, result, _, _, _, report, length in
    let start = mach_absolute_time()
    guard let context, result == kIOReturnSuccess else { return }
    Unmanaged<TouchDevice>.fromOpaque(context).takeUnretainedValue().handle(report, length, start)
}

/// One opened (ideally seized) HID interface and its touch pipeline. HID thread only.
final class TouchDevice {
    let info: HIDDeviceInfo
    let layout: ReportLayout
    let serial: UInt32
    let pipeline: TouchPipeline
    let group: DeviceGroup
    let isMouseOnly: Bool
    unowned let service: TouchService

    private let buffer: UnsafeMutablePointer<UInt8>
    private let bufferSize: Int
    private(set) var opened = false
    private(set) var seized = false
    private(set) var openResult: IOReturn = kIOReturnSuccess
    private(set) var inputModeResult = ""
    private(set) var contactMax: Int? = nil
    var displayID: CGDirectDisplayID = 0
    private var event = KEvent()

    init(info: HIDDeviceInfo, layout: ReportLayout, serial: UInt32, quirks: DeviceQuirks, group: DeviceGroup, service: TouchService) {
        self.info = info
        self.layout = layout
        self.serial = serial
        self.group = group
        self.service = service
        isMouseOnly = !layout.hasDigitizerReports
        bufferSize = max(info.maxInputReportSize, layout.inputs.map(\.byteLength).max() ?? 64)
        buffer = .allocate(capacity: bufferSize)
        buffer.initialize(repeating: 0, count: bufferSize)
        pipeline = TouchPipeline(layout: layout, tuning: GestureTuning(), quirks: quirks, maxContacts: 20)
        pipeline.sink = { [unowned service] action in service.synth.post(action) }
        pipeline.frameObserver = { [unowned self] frame in self.observe(frame) }
    }

    deinit {
        buffer.deallocate()
    }

    var kindDescription: String {
        if isMouseOnly { return "mouse emulation" }
        return layout.isMultiTouch ? "multi-touch" : "single-touch"
    }

    // MARK: Open / close

    @discardableResult
    func open(seize: Bool) -> IOReturn {
        guard !opened else { return kIOReturnSuccess }
        var r: IOReturn = kIOReturnNotOpen
        if seize {
            r = IOHIDDeviceOpen(info.device, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
            seized = r == kIOReturnSuccess
        }
        if !seized {
            r = IOHIDDeviceOpen(info.device, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        openResult = r
        guard r == kIOReturnSuccess else { return r }
        opened = true
        contactMax = HIDFeature.contactCountMaximum(info.device, layout: layout)
        inputModeResult = HIDFeature.setInputMode(info.device, layout: layout)
        IOHIDDeviceScheduleWithRunLoop(info.device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDDeviceRegisterInputReportCallback(info.device, buffer, bufferSize, inputReportCallback,
                                               Unmanaged.passUnretained(self).toOpaque())
        return r
    }

    /// Releases the seize so macOS gets the panel back immediately.
    func close() {
        guard opened else { return }
        pipeline.cancel(now: HostClock.now())
        IOHIDDeviceRegisterInputReportCallback(info.device, buffer, bufferSize, nil, nil)
        IOHIDDeviceUnscheduleFromRunLoop(info.device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDDeviceClose(info.device, IOOptionBits(seized ? kIOHIDOptionsTypeSeizeDevice : kIOHIDOptionsTypeNone))
        opened = false
        seized = false
    }

    // MARK: Hot path — no allocation, no locks, no logging, no main thread.

    @inline(__always)
    func handle(_ report: UnsafeMutablePointer<UInt8>, _ length: CFIndex, _ machStart: UInt64) {
        let ts = HostClock.nanos(machStart)
        let len = min(Int(length), bufferSize)
        if service.recording { pushRaw(report, len, ts) }
        if isMouseOnly && group.digitizerActive(ts) { return }
        pipeline.handleReport(UnsafeRawBufferPointer(start: report, count: len), timestamp: ts)
        if pipeline.header.kind != .absoluteMouse && !isMouseOnly { group.lastDigitizerReport = ts }
        if pipeline.needsTicks { service.ensureTicking(for: self) }
        let elapsed = HostClock.nanos(mach_absolute_time() &- machStart)
        event.kind = DiagKind.latency.rawValue
        event.device = serial
        event.time = ts
        event.a = Double(elapsed)
        event.len = 0
        _ = kring_push(service.ring, &event)
    }

    /// Runs for every frame, after mapping and before the gesture engine.
    @inline(__always)
    private func observe(_ frame: TouchFrame) {
        let pts = frame.points
        var anyBegan = false
        for i in 0..<pts.count where pts[i].phase == .began { anyBegan = true; break }
        if anyBegan && pipeline.geometry != nil && !pipeline.suppressOutput {
            service.claimPointer(self)
        }
        if service.captureRaw || service.visualizer {
            for i in 0..<pts.count {
                let p = pts[i]
                if service.captureRaw && p.phase != .began { continue }
                event.kind = service.captureRaw ? DiagKind.touchDownRaw.rawValue : DiagKind.touch.rawValue
                event.device = serial
                event.time = frame.timestamp
                event.a = p.nx; event.b = p.ny; event.c = p.x; event.d = p.y
                event.i0 = p.id
                event.i1 = UInt32(p.phase.rawValue)
                event.len = 0
                _ = kring_push(service.ring, &event)
            }
        }
        if frame.partial {
            event.kind = DiagKind.partialFrame.rawValue
            event.device = serial
            event.len = 0
            _ = kring_push(service.ring, &event)
        }
    }

    private func pushRaw(_ report: UnsafeMutablePointer<UInt8>, _ len: Int, _ ts: UInt64) {
        event.kind = DiagKind.rawReport.rawValue
        event.device = serial
        event.time = ts
        let n = min(len, 190)
        event.len = UInt16(n)
        withUnsafeMutableBytes(of: &event.bytes) { dst in
            dst.baseAddress!.copyMemory(from: report, byteCount: n)
        }
        _ = kring_push(service.ring, &event)
    }
}

enum DiagKind: UInt32 {
    case latency = 1, touch = 2, rawReport = 3, touchDownRaw = 4, partialFrame = 5
}
