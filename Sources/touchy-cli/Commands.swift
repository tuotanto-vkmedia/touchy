import Foundation
import IOKit.hid
import TouchyHID
import TouchCore

enum Commands {
    static func devices() -> [HIDDeviceInfo] {
        let matching: [[String: Any]] = HIDMatching.allDigitizers + [[kIOHIDDeviceUsagePageKey: 0x01, kIOHIDDeviceUsageKey: 0x02], [kIOHIDDeviceUsagePageKey: 0x01, kIOHIDDeviceUsageKey: 0x01]]
        var seen = Set<UInt64>()
        return HIDMatching.copyDevices(matching).map(HIDDeviceInfo.init)
            .filter { seen.insert($0.registryID).inserted }
            .filter { info in
                if info.hasDigitizerTouch || info.usagePairs.contains(where: { $0.page == 0x0D }) { return true }
                // Mice: only absolute ones (touch panels in mouse-emulation mode).
                guard let d = try? DescriptorParser.parse(info.descriptor) else { return false }
                return ReportLayout.build(from: d).hasAbsoluteMouseReports
            }
            .sorted { ($0.vendorID, $0.productID, $0.registryID) < ($1.vendorID, $1.productID, $1.registryID) }
    }

    static func select(_ selector: String) -> HIDDeviceInfo {
        let list = devices()
        if let i = Int(selector), list.indices.contains(i) { return list[i] }
        let parts = selector.split(separator: ":")
        if parts.count == 2, let v = Int(parts[0], radix: 16), let p = Int(parts[1], radix: 16),
           let d = list.first(where: { $0.vendorID == v && $0.productID == p && $0.hasDigitizerTouch }) ?? list.first(where: { $0.vendorID == v && $0.productID == p }) {
            return d
        }
        fail("No device '\(selector)'. Run `touchy-cli list`.")
    }

    static func list() {
        let list = devices()
        if list.isEmpty {
            print("No HID digitizers found. Is the touch panel's USB cable connected?")
            return
        }
        for (i, d) in list.enumerated() {
            print("[\(i)] \(d.displayName)  \(d.vidpid)  key=\(d.key)  transport=\(d.transport)")
            print("     usages: " + d.usagePairs.map { String(format: "%02x:%02x", $0.page, $0.usage) }.joined(separator: " "))
            guard let parsed = try? DescriptorParser.parse(d.descriptor) else {
                print("     (descriptor unreadable)")
                continue
            }
            let layout = ReportLayout.build(from: parsed)
            if layout.isEmpty {
                print("     no touch reports (pen / vendor / button collections only)")
            } else {
                print(layout.description.split(separator: "\n").map { "     " + $0 }.joined(separator: "\n"))
            }
        }
    }

    static func descriptor(selector: String) {
        let d = select(selector)
        print("\(d.displayName) \(d.vidpid) — \(d.descriptor.count) bytes")
        dump(d.descriptor)
    }

    static func descriptor(file: String) {
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { fail("can't read \(file)") }
        if let t = try? TTrace.parse(text) { dump(t.descriptor); return }
        guard let bytes = TTrace.bytes(fromHex: Substring(text.replacingOccurrences(of: "\n", with: " "))) else { fail("not hex or .ttrace") }
        dump(bytes)
    }

    static func dump(_ bytes: [UInt8]) {
        for row in stride(from: 0, to: bytes.count, by: 16) {
            print(String(format: "%04x  ", row) + TTrace.hex(Array(bytes[row..<min(row + 16, bytes.count)])))
        }
        do {
            let p = try DescriptorParser.parse(bytes)
            print("\nCollections:")
            for (i, c) in p.collections.enumerated() {
                let type = ["Physical", "Application", "Logical", "Report"][min(Int(c.type), 3)]
                print(String(repeating: "  ", count: c.depth + 1) + "#\(i) \(type) \(HIDUsage.name(page: c.usagePage, usage: c.usage))")
            }
            print("\nFields:")
            for e in p.elements {
                print("  \(e.kind) id=\(e.reportID) bit \(e.bitOffset)+\(e.bitSize) \(HIDUsage.name(page: e.usagePage, usage: e.usage))"
                      + " [\(e.logicalMin)…\(e.logicalMax)]" + (e.isVariable ? "" : " array") + (e.isRelative ? " rel" : "")
                      + " coll#\(e.collection)")
            }
            print("\nTouch layout:\n" + ReportLayout.build(from: p).description)
        } catch {
            print("Parse error: \(error)")
        }
    }

    // MARK: record

    final class Recorder {
        let handle: FileHandle
        let start = mach_absolute_time()
        var count = 0
        let buffer: UnsafeMutablePointer<UInt8>
        let size: Int
        init(handle: FileHandle, size: Int) {
            self.handle = handle
            self.size = size
            buffer = .allocate(capacity: size)
        }
    }

    static func record(selector: String, out: String, seconds: Double, seize: Bool) {
        let info = select(selector)
        guard let parsed = try? DescriptorParser.parse(info.descriptor) else { fail("descriptor unreadable") }
        let layout = ReportLayout.build(from: parsed)
        FileManager.default.createFile(atPath: out, contents: nil)
        guard let fh = FileHandle(forWritingAtPath: out) else { fail("can't write \(out)") }
        let header = TTrace(name: info.displayName, vendorID: info.vendorID, productID: info.productID, descriptor: info.descriptor).header
        fh.write(header.data(using: .utf8)!)

        var r = seize ? IOHIDDeviceOpen(info.device, IOOptionBits(kIOHIDOptionsTypeSeizeDevice)) : kIOReturnError
        if r != kIOReturnSuccess { r = IOHIDDeviceOpen(info.device, IOOptionBits(kIOHIDOptionsTypeNone)) }
        guard r == kIOReturnSuccess else {
            fail(String(format: "IOHIDDeviceOpen failed 0x%08x — grant Input Monitoring to your terminal app and retry.", UInt32(bitPattern: r)))
        }
        print(HIDFeature.setInputMode(info.device, layout: layout))
        let rec = Recorder(handle: fh, size: info.maxInputReportSize)
        IOHIDDeviceScheduleWithRunLoop(info.device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDDeviceRegisterInputReportCallback(info.device, rec.buffer, rec.size, { ctx, _, _, _, _, report, len in
            let rec = Unmanaged<Recorder>.fromOpaque(ctx!).takeUnretainedValue()
            let t = HostClock.nanos(mach_absolute_time() - rec.start)
            let bytes = Array(UnsafeBufferPointer(start: report, count: len))
            rec.handle.write(TTrace.reportLine(time: t, bytes: bytes).data(using: .utf8)!)
            rec.count += 1
            if rec.count % 100 == 0 { print("\r\(rec.count) reports", terminator: ""); fflush(stdout) }
        }, Unmanaged.passUnretained(rec).toOpaque())

        signal(SIGINT, SIG_IGN)
        let sig = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        sig.setEventHandler { CFRunLoopStop(CFRunLoopGetMain()) }
        sig.resume()
        print("Recording \(info.displayName) to \(out). Ctrl-C to stop.")
        print("Suggested script: tap, double tap, drag-scroll, fling, long-press-drag, 2-finger scroll, pinch, rotate, 3-finger swipes, rest your palm.")
        CFRunLoopRunInMode(.defaultMode, seconds, false)
        IOHIDDeviceRegisterInputReportCallback(info.device, rec.buffer, rec.size, nil, nil)
        IOHIDDeviceClose(info.device, IOOptionBits(seize ? kIOHIDOptionsTypeSeizeDevice : kIOHIDOptionsTypeNone))
        fh.closeFile()
        print("\nSaved \(rec.count) reports to \(out)")
    }
}
