import Foundation
import IOKit
import IOKit.hid
import TouchCore

/// Static facts about one IOHIDDevice (one USB HID interface).
public struct HIDDeviceInfo {
    public let device: IOHIDDevice
    public let vendorID: Int
    public let productID: Int
    public let product: String
    public let manufacturer: String
    public let serial: String
    public let locationID: Int
    public let transport: String
    public let maxInputReportSize: Int
    public let maxFeatureReportSize: Int
    public let descriptor: [UInt8]
    public let usagePairs: [(page: Int, usage: Int)]
    public let registryID: UInt64

    public init(_ device: IOHIDDevice) {
        self.device = device
        func prop(_ key: String) -> Any? { IOHIDDeviceGetProperty(device, key as CFString) }
        func int(_ key: String) -> Int { (prop(key) as? NSNumber)?.intValue ?? 0 }
        func str(_ key: String) -> String { (prop(key) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        vendorID = int(kIOHIDVendorIDKey)
        productID = int(kIOHIDProductIDKey)
        product = str(kIOHIDProductKey)
        manufacturer = str(kIOHIDManufacturerKey)
        serial = str(kIOHIDSerialNumberKey)
        locationID = int(kIOHIDLocationIDKey)
        transport = str(kIOHIDTransportKey)
        maxInputReportSize = max(int(kIOHIDMaxInputReportSizeKey), 64)
        maxFeatureReportSize = max(int(kIOHIDMaxFeatureReportSizeKey), 8)
        if let data = prop(kIOHIDReportDescriptorKey) as? Data {
            descriptor = [UInt8](data)
        } else {
            descriptor = []
        }
        var pairs: [(Int, Int)] = []
        if let arr = prop(kIOHIDDeviceUsagePairsKey) as? [[String: Any]] {
            for d in arr {
                pairs.append(((d[kIOHIDDeviceUsagePageKey] as? NSNumber)?.intValue ?? 0,
                              (d[kIOHIDDeviceUsageKey] as? NSNumber)?.intValue ?? 0))
            }
        } else {
            pairs.append((int(kIOHIDPrimaryUsagePageKey), int(kIOHIDPrimaryUsageKey)))
        }
        usagePairs = pairs.map { (page: $0.0, usage: $0.1) }
        var entry: UInt64 = 0
        let service = IOHIDDeviceGetService(device)
        if service != 0 { IORegistryEntryGetRegistryEntryID(service, &entry) }
        registryID = entry
    }

    /// Stable identity used for bindings: VID:PID:serial, or VID:PID:@location for panels without a serial.
    public var key: String {
        String(format: "%04x:%04x:", vendorID, productID) + (serial.isEmpty ? String(format: "@%08x", locationID) : serial)
    }

    /// Interfaces of the same physical device share this key (digitizer + mouse-emulation siblings).
    public var groupKey: String { String(format: "%04x:%04x:%08x", vendorID, productID, locationID) }

    public var displayName: String {
        let name = [manufacturer, product].filter { !$0.isEmpty }.joined(separator: " ")
        return name.isEmpty ? String(format: "Touch device %04x:%04x", vendorID, productID) : name
    }

    public var hasDigitizerTouch: Bool {
        usagePairs.contains { $0.page == 0x0D && ($0.usage == 0x04 || $0.usage == 0x05) }
    }
    public var hasTouchScreen: Bool { usagePairs.contains { $0.page == 0x0D && $0.usage == 0x04 } }
    public var hasMouse: Bool { usagePairs.contains { $0.page == 0x01 && ($0.usage == 0x02 || $0.usage == 0x01) } }

    public var vidpid: String { String(format: "%04x:%04x", vendorID, productID) }
}

public enum HIDMatching {
    static func pair(_ page: Int, _ usage: Int) -> [String: Any] {
        [kIOHIDDeviceUsagePageKey: page, kIOHIDDeviceUsageKey: usage]
    }

    /// Touch screens, touch pads (filtered later: must also be a touch screen) and mice
    /// (filtered later: absolute-only, sibling of a digitizer or added by the user).
    public static var touchCandidates: [[String: Any]] {
        [pair(0x0D, 0x04), pair(0x0D, 0x05), pair(0x0D, 0x01), pair(0x0D, 0x02), pair(0x01, 0x02), pair(0x01, 0x01)]
    }

    /// Every digitizer, for `touchy-cli list`.
    public static var allDigitizers: [[String: Any]] {
        [[kIOHIDDeviceUsagePageKey: 0x0D]]
    }

    /// One-shot enumeration without opening anything.
    public static func copyDevices(_ matching: [[String: Any]]) -> [IOHIDDevice] {
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatchingMultiple(m, matching as CFArray)
        guard let set = IOHIDManagerCopyDevices(m) else { return [] }
        let count = CFSetGetCount(set)
        var values = [UnsafeRawPointer?](repeating: nil, count: count)
        values.withUnsafeMutableBufferPointer { CFSetGetValues(set, $0.baseAddress) }
        return values.compactMap { $0 }.map { Unmanaged<IOHIDDevice>.fromOpaque($0).takeUnretainedValue() }
    }
}

public enum HIDFeature {
    /// Reads a feature report. The returned bytes include the report ID when IDs are used.
    public static func get(_ device: IOHIDDevice, reportID: UInt8, length: Int, usesReportIDs: Bool) -> [UInt8]? {
        var buf = [UInt8](repeating: 0, count: max(length, 2))
        if usesReportIDs { buf[0] = reportID }
        var len = CFIndex(buf.count)
        let r = IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, CFIndex(reportID), &buf, &len)
        guard r == kIOReturnSuccess else { return nil }
        return Array(buf.prefix(Int(len)))
    }

    /// Switches the panel into multi-input mode (Input Mode = 2), as Windows does on enumeration.
    /// Returns a human-readable result for the log.
    @discardableResult
    public static func setInputMode(_ device: IOHIDDevice, layout: ReportLayout, mode: Int64 = 2) -> String {
        guard let f = layout.inputMode else { return "no Input Mode feature (device is always in its native mode)" }
        var bytes = get(device, reportID: f.reportID, length: f.byteLength, usesReportIDs: layout.usesReportIDs)
            ?? [UInt8](repeating: 0, count: max(f.byteLength, 2))
        if bytes.count < f.byteLength { bytes += [UInt8](repeating: 0, count: f.byteLength - bytes.count) }
        if layout.usesReportIDs { bytes[0] = f.reportID }
        ReportEncoder.writeField(&bytes, f.field, mode)
        if let di = layout.deviceIndex, di.reportID == f.reportID { ReportEncoder.writeField(&bytes, di.field, 0) }
        let r = IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, CFIndex(f.reportID), bytes, bytes.count)
        guard r == kIOReturnSuccess else {
            return String(format: "Input Mode write failed (IOReturn 0x%08x)", UInt32(bitPattern: r))
        }
        if let back = get(device, reportID: f.reportID, length: f.byteLength, usesReportIDs: layout.usesReportIDs) {
            let v = back.withUnsafeBytes { readField($0, f.field) }
            return v == mode ? "Input Mode = \(mode) confirmed" : "Input Mode written, device reads back \(v)"
        }
        return "Input Mode = \(mode) written (read-back not supported)"
    }

    public static func contactCountMaximum(_ device: IOHIDDevice, layout: ReportLayout) -> Int? {
        guard let f = layout.contactCountMaximum,
              let bytes = get(device, reportID: f.reportID, length: f.byteLength, usesReportIDs: layout.usesReportIDs) else { return nil }
        let v = bytes.withUnsafeBytes { readField($0, f.field) }
        return v > 0 ? Int(v) : nil
    }
}
