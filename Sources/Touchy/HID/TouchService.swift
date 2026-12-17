import Foundation
import IOKit.hid
import CoreGraphics
import CoreVideo
import CRing
import TouchyHID
import TouchCore

/// Per-device settings computed on the main thread from bindings + displays.
struct DeviceConfig: Equatable {
    var geometry: DisplayGeometry?
    var bottomRejectY: Double = .infinity
    var displayID: CGDirectDisplayID = 0
}

/// Immutable snapshot of everything the HID thread needs. Built on main, handed over whole.
struct ServiceConfig {
    var tuning = GestureTuning()
    var modeOverride: PointerMode? = nil
    var devices: [String: DeviceConfig] = [:]
    var captureRaw = false
    var visualizer = false
    var recording = false
    var actionMap: [SystemGesture: GestureAction] = [:]
    var nativeProfile: GestureProfile? = nil
    var userDevices: Set<String> = []
    var quirks: [DeviceQuirks] = []
    var zoomKeys = ZoomKeys(zoomIn: 24, zoomOut: 27)
}

struct DeviceStatus: Identifiable, Equatable {
    var id: UInt64
    var serial: UInt32
    var key: String
    var name: String
    var vidpid: String
    var kind: String
    var contactMax: Int?
    var seized: Bool
    var opened: Bool
    var openError: Int32
    var inputMode: String
    var reportRate: Double
    var partialFrames: Int
    var bound: Bool
    var descriptorHex: String
    var layoutSummary: String
    var manufacturer: String
    var product: String
}

/// Owns the IOHIDManager, the real-time HID thread and every TouchDevice.
/// Public methods are called from main; everything else runs on `thread`.
final class TouchService {
    let thread = HIDThread(name: "\(AppIdentity.name) HID")
    let ring: OpaquePointer = kring_create(16384)!
    let synth = EventSynthesizer()
    /// Called on main whenever devices appear, disappear or change state.
    var onStatus: (([DeviceStatus]) -> Void)?
    var onLog: ((String) -> Void)?

    // HID-thread state. The hot path reads these plain stored properties directly.
    private(set) var recording = false
    private(set) var captureRaw = false
    private(set) var visualizer = false
    private var config = ServiceConfig()
    private var manager: IOHIDManager?
    private var devices: [UInt64: TouchDevice] = [:]
    private var groups: [String: DeviceGroup] = [:]
    private weak var owner: TouchDevice?
    private var nextSerial: UInt32 = 1
    private lazy var ticker = TickDriver(thread: thread) { [unowned self] in self.tick() }

    var isRealtime: Bool { thread.isRealtime }

    // MARK: Main-thread API

    func start() { thread.perform { [self] in startOnThread() } }
    func stop() { thread.performAndWait { [self] in stopOnThread() } }
    func apply(_ c: ServiceConfig) { thread.perform { [self] in applyOnThread(c) } }
    func requestStatus() { thread.perform { [self] in publishStatus() } }

    // MARK: HID thread

    private func log(_ s: String) {
        DispatchQueue.main.async { [weak self] in self?.onLog?(s) }
    }

    private func startOnThread() {
        guard manager == nil else { return }
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatchingMultiple(m, HIDMatching.touchCandidates as CFArray)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(m, { ctx, _, _, device in
            Unmanaged<TouchService>.fromOpaque(ctx!).takeUnretainedValue().matched(device)
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(m, { ctx, _, _, device in
            Unmanaged<TouchService>.fromOpaque(ctx!).takeUnretainedValue().removed(device)
        }, ctx)
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        manager = m
        log("HID thread started (real-time scheduling: \(thread.isRealtime ? "on" : "unavailable"))")
        // Matching callbacks normally fire for present devices; enumerate too, in case they don't.
        if let set = IOHIDManagerCopyDevices(m) {
            let n = CFSetGetCount(set)
            var values = [UnsafeRawPointer?](repeating: nil, count: n)
            values.withUnsafeMutableBufferPointer { CFSetGetValues(set, $0.baseAddress) }
            for v in values.compactMap({ $0 }) { matched(Unmanaged<IOHIDDevice>.fromOpaque(v).takeUnretainedValue()) }
        }
        publishStatus()
    }

    private func stopOnThread() {
        ticker.stop()
        for d in devices.values { d.close() }
        devices.removeAll()
        groups.removeAll()
        owner = nil
        if let m = manager {
            IOHIDManagerRegisterDeviceMatchingCallback(m, nil, nil)
            IOHIDManagerRegisterDeviceRemovalCallback(m, nil, nil)
            IOHIDManagerUnscheduleFromRunLoop(m, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        }
        manager = nil
        publishStatus()
    }

    private func matched(_ device: IOHIDDevice) {
        let info = HIDDeviceInfo(device)
        guard devices[info.registryID] == nil else { return }
        guard !info.descriptor.isEmpty else { log("\(info.displayName): no report descriptor, skipped"); return }
        let parsed: ParsedDescriptor
        do { parsed = try DescriptorParser.parse(info.descriptor) } catch {
            log("\(info.displayName): descriptor parse error \(error)"); return
        }
        let layout = ReportLayout.build(from: parsed)
        guard !layout.isEmpty else { return }
        if !layout.hasDigitizerReports {
            // Absolute-mouse fallback: only when it's a touch panel's sibling interface or user-approved,
            // so a real mouse is never captured.
            let sibling = HIDMatching.copyDevices([[kIOHIDDeviceUsagePageKey: 0x0D]]).contains {
                let o = HIDDeviceInfo($0)
                return o.vendorID == info.vendorID && o.productID == info.productID && o.hasTouchScreen
            }
            guard sibling || config.userDevices.contains(info.key) else { return }
        } else if !layout.inputs.contains(where: { $0.kind == .touchScreen }) && !config.userDevices.contains(info.key) {
            return // touch pad only: a real trackpad, not a touch monitor
        }
        let quirks = config.quirks.first { $0.vendorID == info.vendorID && $0.productID == info.productID } ?? DeviceQuirks()
        let group = groups[info.groupKey] ?? DeviceGroup()
        groups[info.groupKey] = group
        let dev = TouchDevice(info: info, layout: layout, serial: nextSerial, quirks: quirks, group: group, service: self)
        nextSerial += 1
        let r = dev.open(seize: !quirks.noSeize)
        devices[info.registryID] = dev
        configure(dev)
        if r == kIOReturnSuccess {
            log("Opened \(info.displayName) [\(info.vidpid)] \(dev.kindDescription), \(dev.seized ? "seized" : "NOT seized — macOS may also move the cursor"). \(dev.inputModeResult)")
        } else {
            log(String(format: "Could not open %@ (IOReturn 0x%08x). Check Input Monitoring permission.", info.displayName, UInt32(bitPattern: r)))
        }
        publishStatus()
    }

    private func removed(_ device: IOHIDDevice) {
        let info = HIDDeviceInfo(device)
        guard let dev = devices.removeValue(forKey: info.registryID) else { return }
        if owner === dev { owner = nil }
        dev.pipeline.cancel(now: HostClock.now())
        dev.close()
        log("Removed \(info.displayName)")
        publishStatus()
    }

    private func applyOnThread(_ c: ServiceConfig) {
        let userDevicesChanged = c.userDevices != config.userDevices
        config = c
        recording = c.recording
        captureRaw = c.captureRaw
        visualizer = c.visualizer
        synth.actionMap = c.actionMap
        synth.zoomKeys = c.zoomKeys
        synth.setNativeProfile(c.nativeProfile)
        for d in devices.values { configure(d) }
        if userDevicesChanged && manager != nil { stopOnThread(); startOnThread() }
        publishStatus()
    }

    private func configure(_ d: TouchDevice) {
        let dc = config.devices[d.info.key]
        if d.pipeline.geometry != nil && dc?.geometry != d.pipeline.geometry {
            d.pipeline.cancelGesture() // display moved or vanished mid-touch: never map onto the wrong place
        }
        d.pipeline.geometry = dc?.geometry
        d.pipeline.filter.bottomRejectY = dc?.bottomRejectY ?? .infinity
        d.pipeline.applyTuning(config.tuning)
        d.pipeline.engine.mode = config.modeOverride ?? config.tuning.mode
        if config.captureRaw && !d.pipeline.suppressOutput { d.pipeline.cancelGesture() }
        d.pipeline.suppressOutput = config.captureRaw
        d.displayID = dc?.displayID ?? 0
    }

    /// The most recent touch-down wins the (single) macOS cursor.
    func claimPointer(_ d: TouchDevice) {
        guard owner !== d else { return }
        owner?.pipeline.cancelGesture()
        owner = d
        synth.resetAccumulators()
    }

    func ensureTicking(for d: TouchDevice) {
        ticker.start(displayID: d.displayID)
    }

    private func tick() {
        let now = HostClock.now()
        var needs = false
        for d in devices.values where d.pipeline.needsTicks {
            d.pipeline.tick(now: now)
            needs = needs || d.pipeline.needsTicks
        }
        if !needs { ticker.stop() }
    }

    private func publishStatus() {
        let list = devices.values.sorted { $0.serial < $1.serial }.map { d in
            DeviceStatus(id: d.info.registryID, serial: d.serial, key: d.info.key, name: d.info.displayName,
                         vidpid: d.info.vidpid, kind: d.kindDescription, contactMax: d.contactMax,
                         seized: d.seized, opened: d.opened, openError: d.openResult, inputMode: d.inputModeResult,
                         reportRate: d.pipeline.assembler.reportRateHz, partialFrames: d.pipeline.assembler.partialFrames,
                         bound: d.pipeline.geometry != nil, descriptorHex: TTrace.hex(d.info.descriptor),
                         layoutSummary: d.layout.description, manufacturer: d.info.manufacturer, product: d.info.product)
        }
        DispatchQueue.main.async { [weak self] in self?.onStatus?(list) }
    }
}

/// Drives `tick` from the bound display's refresh (CVDisplayLink), hopping onto the HID
/// thread. Falls back to a refresh-rate timer on the HID run loop if no display link.
final class TickDriver {
    private let thread: HIDThread
    private let onTick: () -> Void
    private var link: CVDisplayLink?
    private var linkDisplay: CGDirectDisplayID = 0
    private var timer: CFRunLoopTimer?
    private var running = false
    private let pending = kflag_create()!

    init(thread: HIDThread, onTick: @escaping () -> Void) {
        self.thread = thread
        self.onTick = onTick
    }

    func start(displayID: CGDirectDisplayID) {
        if running && (displayID == 0 || displayID == linkDisplay) { return }
        stop()
        running = true
        let target = displayID != 0 ? displayID : CGMainDisplayID()
        var l: CVDisplayLink?
        if CVDisplayLinkCreateWithCGDisplay(target, &l) == kCVReturnSuccess, let l {
            CVDisplayLinkSetOutputCallback(l, { _, _, _, _, _, ctx in
                Unmanaged<TickDriver>.fromOpaque(ctx!).takeUnretainedValue().fire()
                return kCVReturnSuccess
            }, Unmanaged.passUnretained(self).toOpaque())
            if CVDisplayLinkStart(l) == kCVReturnSuccess {
                link = l
                linkDisplay = displayID
                return
            }
        }
        let t = CFRunLoopTimerCreateWithHandler(kCFAllocatorDefault, CFAbsoluteTimeGetCurrent(), 1.0 / 120, 0, 0) { [weak self] _ in
            self?.onTick()
        }
        CFRunLoopAddTimer(CFRunLoopGetCurrent(), t, .commonModes)
        timer = t
        linkDisplay = displayID
    }

    /// Display-link thread: coalesce, then hop to the HID thread.
    private func fire() {
        guard kflag_set(pending) == 0 else { return }
        thread.perform { [weak self] in
            guard let self else { return }
            kflag_clear(self.pending)
            if self.running { self.onTick() }
        }
    }

    func stop() {
        guard running else { return }
        running = false
        if let l = link { CVDisplayLinkStop(l) }
        link = nil
        linkDisplay = 0
        if let t = timer { CFRunLoopTimerInvalidate(t) }
        timer = nil
    }
}
