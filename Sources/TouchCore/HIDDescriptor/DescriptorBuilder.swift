/// Builds HID report descriptors item by item. Used for the synthetic fixtures
/// (tests, `touchy-cli bench`, `replay --synthetic`). Not used by the driver.
public struct DescriptorBuilder {
    public private(set) var bytes: [UInt8] = []
    public init() {}

    mutating func item(type: UInt8, tag: UInt8, _ value: Int64, forceSize: Int? = nil) {
        let size: Int
        if let f = forceSize { size = f }
        else if value >= -128 && value <= 127 { size = 1 }
        else if value >= -32768 && value <= 32767 { size = 2 }
        else { size = 4 }
        let code: UInt8 = size == 4 ? 3 : UInt8(size)
        bytes.append(tag << 4 | type << 2 | code)
        let u = UInt64(bitPattern: value)
        for k in 0..<size { bytes.append(UInt8((u >> UInt64(8 * k)) & 0xFF)) }
    }
    mutating func uitem(type: UInt8, tag: UInt8, _ value: UInt32) {
        let size = value <= 0xFF ? 1 : (value <= 0xFFFF ? 2 : 4)
        item(type: type, tag: tag, Int64(value), forceSize: size)
    }

    // Main
    public mutating func input(_ flags: UInt32) { uitem(type: 0, tag: 0x8, flags) }
    public mutating func feature(_ flags: UInt32) { uitem(type: 0, tag: 0xB, flags) }
    public mutating func collection(_ type: UInt8) { uitem(type: 0, tag: 0xA, UInt32(type)) }
    public mutating func endCollection() { bytes.append(0xC0) }
    // Global
    public mutating func usagePage(_ p: UInt16) { uitem(type: 1, tag: 0x0, UInt32(p)) }
    public mutating func logicalMin(_ v: Int64) { item(type: 1, tag: 0x1, v) }
    public mutating func logicalMax(_ v: Int64) { item(type: 1, tag: 0x2, v) }
    public mutating func physicalMin(_ v: Int64) { item(type: 1, tag: 0x3, v) }
    public mutating func physicalMax(_ v: Int64) { item(type: 1, tag: 0x4, v) }
    public mutating func unitExponent(_ v: UInt32) { uitem(type: 1, tag: 0x5, v) }
    public mutating func unit(_ v: UInt32) { uitem(type: 1, tag: 0x6, v) }
    public mutating func reportSize(_ v: Int) { uitem(type: 1, tag: 0x7, UInt32(v)) }
    public mutating func reportID(_ v: UInt8) { uitem(type: 1, tag: 0x8, UInt32(v)) }
    public mutating func reportCount(_ v: Int) { uitem(type: 1, tag: 0x9, UInt32(v)) }
    public mutating func push() { bytes.append(0xA4) }
    public mutating func pop() { bytes.append(0xB4) }
    // Local
    public mutating func usage(_ u: UInt16) { uitem(type: 2, tag: 0x0, UInt32(u)) }
    public mutating func usageMin(_ u: UInt16) { uitem(type: 2, tag: 0x1, UInt32(u)) }
    public mutating func usageMax(_ u: UInt16) { uitem(type: 2, tag: 0x2, UInt32(u)) }

    public static let data: UInt32 = 0x00
    public static let constant: UInt32 = 0x01
    public static let variable: UInt32 = 0x02
    public static let absolute: UInt32 = 0x00
    public static let relative: UInt32 = 0x04
    /// Data, Variable, Absolute
    public static let dataVarAbs: UInt32 = 0x02
}

/// The four synthetic descriptors from the spec (§13): parallel 10-finger, hybrid 10-finger
/// with 2 fingers per report, single-touch, and absolute-mouse emulation.
public enum SyntheticDescriptors {
    /// A Windows-style multi-touch finger collection (tip, confidence, contact id, x, y, width, height).
    static func finger(_ b: inout DescriptorBuilder, maxX: Int64 = 4095, maxY: Int64 = 4095) {
        b.usagePage(HIDUsage.pageDigitizer)
        b.usage(HIDUsage.dgFinger)
        b.collection(2) // Logical
        b.logicalMin(0); b.logicalMax(1); b.reportSize(1); b.reportCount(1)
        b.usage(HIDUsage.dgTipSwitch); b.input(DescriptorBuilder.dataVarAbs)
        b.usage(HIDUsage.dgConfidence); b.input(DescriptorBuilder.dataVarAbs)
        b.reportCount(6); b.input(DescriptorBuilder.constant)
        b.reportSize(8); b.reportCount(1); b.logicalMax(255)
        b.usage(HIDUsage.dgContactIdentifier); b.input(DescriptorBuilder.dataVarAbs)
        b.push()
        b.usagePage(HIDUsage.pageGenericDesktop)
        b.reportSize(16); b.reportCount(1); b.unitExponent(0x0E); b.unit(0x11) // cm, 10^-2
        b.logicalMax(maxX); b.physicalMin(0); b.physicalMax(4776)
        b.usage(HIDUsage.gdX); b.input(DescriptorBuilder.dataVarAbs)
        b.logicalMax(maxY); b.physicalMax(2686)
        b.usage(HIDUsage.gdY); b.input(DescriptorBuilder.dataVarAbs)
        b.pop()
        b.usagePage(HIDUsage.pageDigitizer)
        b.reportSize(16); b.logicalMax(maxX)
        b.usage(HIDUsage.dgWidth); b.input(DescriptorBuilder.dataVarAbs)
        b.logicalMax(maxY)
        b.usage(HIDUsage.dgHeight); b.input(DescriptorBuilder.dataVarAbs)
        b.endCollection()
    }

    static func multiTouch(fingersPerReport: Int) -> [UInt8] {
        var b = DescriptorBuilder()
        b.usagePage(HIDUsage.pageDigitizer)
        b.usage(HIDUsage.dgTouchScreen)
        b.collection(1) // Application
        b.reportID(1)
        for _ in 0..<fingersPerReport { finger(&b) }
        b.usagePage(HIDUsage.pageDigitizer)
        b.reportSize(16); b.reportCount(1); b.logicalMin(0); b.logicalMax(65535)
        b.usage(HIDUsage.dgScanTime); b.input(DescriptorBuilder.dataVarAbs)
        b.reportSize(8); b.logicalMax(10)
        b.usage(HIDUsage.dgContactCount); b.input(DescriptorBuilder.dataVarAbs)
        // Feature: Contact Count Maximum
        b.reportID(2)
        b.logicalMax(10); b.reportSize(8); b.reportCount(1)
        b.usage(HIDUsage.dgContactCountMaximum); b.feature(DescriptorBuilder.dataVarAbs)
        b.endCollection()
        // Device Configuration collection with Input Mode + Device Index
        b.usagePage(HIDUsage.pageDigitizer)
        b.usage(HIDUsage.dgDeviceConfiguration)
        b.collection(1)
        b.reportID(3)
        b.usage(HIDUsage.dgFinger)
        b.collection(2)
        b.usage(HIDUsage.dgDeviceMode); b.usage(HIDUsage.dgDeviceIndex)
        b.logicalMin(0); b.logicalMax(10); b.reportSize(8); b.reportCount(2)
        b.feature(DescriptorBuilder.dataVarAbs)
        b.endCollection()
        b.endCollection()
        return b.bytes
    }

    public static var parallel10: [UInt8] { multiTouch(fingersPerReport: 10) }
    public static var hybrid2: [UInt8] { multiTouch(fingersPerReport: 2) }

    /// A single-touch touch screen without finger collections (tip switch, in range, x, y).
    public static var singleTouch: [UInt8] {
        var b = DescriptorBuilder()
        b.usagePage(HIDUsage.pageDigitizer)
        b.usage(HIDUsage.dgTouchScreen)
        b.collection(1)
        b.usage(HIDUsage.dgStylus) // many single-touch panels wrap in a pointer-ish collection
        b.collection(0) // Physical
        b.logicalMin(0); b.logicalMax(1); b.reportSize(1); b.reportCount(2)
        b.usage(HIDUsage.dgTipSwitch); b.usage(HIDUsage.dgInRange)
        b.input(DescriptorBuilder.dataVarAbs)
        b.reportCount(6); b.input(DescriptorBuilder.constant)
        b.usagePage(HIDUsage.pageGenericDesktop)
        b.logicalMax(32767); b.reportSize(16); b.reportCount(2)
        b.usage(HIDUsage.gdX); b.usage(HIDUsage.gdY)
        b.input(DescriptorBuilder.dataVarAbs)
        b.endCollection()
        b.endCollection()
        return b.bytes
    }

    /// Absolute-mouse emulation (what many panels expose before Input Mode = 2).
    public static var absoluteMouse: [UInt8] {
        var b = DescriptorBuilder()
        b.usagePage(HIDUsage.pageGenericDesktop)
        b.usage(HIDUsage.gdMouse)
        b.collection(1)
        b.reportID(4)
        b.usage(HIDUsage.gdPointer)
        b.collection(0)
        b.usagePage(HIDUsage.pageButton)
        b.usageMin(1); b.usageMax(3)
        b.logicalMin(0); b.logicalMax(1); b.reportSize(1); b.reportCount(3)
        b.input(DescriptorBuilder.dataVarAbs)
        b.reportSize(5); b.reportCount(1); b.input(DescriptorBuilder.constant)
        b.usagePage(HIDUsage.pageGenericDesktop)
        b.usage(HIDUsage.gdX); b.usage(HIDUsage.gdY)
        b.logicalMin(0); b.logicalMax(32767); b.reportSize(16); b.reportCount(2)
        b.input(DescriptorBuilder.dataVarAbs)
        b.endCollection()
        b.endCollection()
        return b.bytes
    }
}
