/// Hot-path report decoder: raw bytes → contacts, with zero allocation.

/// One decoded contact slot. Positions are normalized to 0…1 in the panel's native orientation.
public struct RawContact: Sendable, Equatable {
    public var id: UInt32
    public var tip: Bool
    public var confident: Bool
    public var x: Double
    public var y: Double
    /// Normalized contact size (fraction of the axis' logical range), or -1 when not reported.
    public var width: Double
    public var height: Double
    /// Normalized pressure 0…1, or -1 when not reported.
    public var pressure: Double

    public static let zero = RawContact(id: 0, tip: false, confident: true, x: 0, y: 0, width: -1, height: -1, pressure: -1)
    public init(id: UInt32, tip: Bool, confident: Bool, x: Double, y: Double, width: Double = -1, height: Double = -1, pressure: Double = -1) {
        self.id = id; self.tip = tip; self.confident = confident; self.x = x; self.y = y
        self.width = width; self.height = height; self.pressure = pressure
    }
}

/// Per-device overrides from the quirks table. Data only — no brand logic in code.
public struct DeviceQuirks: Codable, Sendable, Equatable {
    public var vendorID: Int = 0
    public var productID: Int = 0
    public var swapXY = false
    public var invertX = false
    public var invertY = false
    public var ignoreConfidence = false
    public var forceSingleTouch = false
    public var noSeize = false
    public var extraReportDelayMs: Double = 0
    public var note: String = ""
    public init() {}

    enum CodingKeys: String, CodingKey {
        case vendorID, productID, swapXY, invertX, invertY, ignoreConfidence, forceSingleTouch, noSeize, extraReportDelayMs, note
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        vendorID = try c.decodeIfPresent(Int.self, forKey: .vendorID) ?? 0
        productID = try c.decodeIfPresent(Int.self, forKey: .productID) ?? 0
        swapXY = try c.decodeIfPresent(Bool.self, forKey: .swapXY) ?? false
        invertX = try c.decodeIfPresent(Bool.self, forKey: .invertX) ?? false
        invertY = try c.decodeIfPresent(Bool.self, forKey: .invertY) ?? false
        ignoreConfidence = try c.decodeIfPresent(Bool.self, forKey: .ignoreConfidence) ?? false
        forceSingleTouch = try c.decodeIfPresent(Bool.self, forKey: .forceSingleTouch) ?? false
        noSeize = try c.decodeIfPresent(Bool.self, forKey: .noSeize) ?? false
        extraReportDelayMs = try c.decodeIfPresent(Double.self, forKey: .extraReportDelayMs) ?? 0
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
    }
}

/// Report-level values decoded alongside the contacts.
public struct DecodedHeader: Sendable, Equatable {
    public var reportID: UInt8 = 0
    public var kind: SurfaceKind = .touchScreen
    /// Contact Count field, or -1 when the report has none.
    public var contactCount: Int = -1
    /// Scan Time (100 µs units), or -1 when absent.
    public var scanTime: Int64 = -1
    public init() {}
}

@inline(__always)
public func readField(_ p: UnsafeRawBufferPointer, _ f: FieldRef) -> Int64 {
    let size = f.bitSize
    guard f.bitOffset >= 0, size > 0, f.bitOffset + size <= p.count &* 8 else { return 0 }
    let first = f.bitOffset >> 3
    let shift = f.bitOffset & 7
    let nbytes = (shift + size + 7) >> 3
    var v: UInt64 = 0
    var k = 0
    while k < nbytes {
        v |= UInt64(p[first + k]) << UInt64(8 * k)
        k += 1
    }
    v >>= UInt64(shift)
    let mask: UInt64 = size >= 64 ? ~0 : (1 << UInt64(size)) - 1
    v &= mask
    if f.signed && size < 64 && (v >> UInt64(size - 1)) & 1 == 1 {
        return Int64(bitPattern: v | ~mask)
    }
    return Int64(bitPattern: v)
}

@inline(__always)
func normalize(_ v: Int64, _ f: FieldRef) -> Double {
    let span = f.logicalMax - f.logicalMin
    guard span > 0 else { return 0 }
    let n = Double(v - f.logicalMin) / Double(span)
    return n < 0 ? 0 : (n > 1 ? 1 : n)
}

public final class ReportDecoder {
    public let layout: ReportLayout
    public var quirks: DeviceQuirks

    public init(layout: ReportLayout, quirks: DeviceQuirks = DeviceQuirks()) {
        self.layout = layout
        self.quirks = quirks
    }

    /// Decodes one input report. Returns false if it isn't a touch report we understand.
    /// Writes every slot (touching or not) into `contacts`; the assembler decides what counts.
    @inline(__always)
    public func decode(_ report: UnsafeRawBufferPointer, into contacts: FixedBuffer<RawContact>, header: inout DecodedHeader) -> Bool {
        contacts.removeAll()
        guard !report.isEmpty else { return false }
        let index: Int
        if layout.usesReportIDs {
            index = layout.inputIndexByID[Int(report[0])]
        } else {
            index = layout.inputs.isEmpty ? -1 : 0
        }
        guard index >= 0 else { return false }
        // `withUnsafeBufferPointer` would be nicer but closures here cost; index directly.
        let r = layout.inputs[index]
        header.reportID = r.reportID
        header.kind = r.kind
        header.contactCount = r.contactCount.exists ? Int(readField(report, r.contactCount)) : -1
        header.scanTime = r.scanTime.exists ? readField(report, r.scanTime) : -1

        let q = quirks
        var slotIndex = 0
        let slotCount = r.slots.count
        while slotIndex < slotCount {
            let s = r.slots[slotIndex]
            var c = RawContact.zero
            c.id = s.contactID.exists ? UInt32(truncatingIfNeeded: readField(report, s.contactID)) : UInt32(slotIndex)
            if s.tip.exists {
                c.tip = readField(report, s.tip) != 0
            } else if s.inRange.exists {
                c.tip = readField(report, s.inRange) != 0
            } else {
                c.tip = true
            }
            c.confident = (q.ignoreConfidence || !s.confidence.exists) ? true : readField(report, s.confidence) != 0
            var x = normalize(readField(report, s.x), s.x)
            var y = normalize(readField(report, s.y), s.y)
            if q.swapXY { swap(&x, &y) }
            if q.invertX { x = 1 - x }
            if q.invertY { y = 1 - y }
            c.x = x
            c.y = y
            if s.width.exists { c.width = normalize(readField(report, s.width), s.width) }
            if s.height.exists { c.height = normalize(readField(report, s.height), s.height) }
            if s.pressure.exists { c.pressure = normalize(readField(report, s.pressure), s.pressure) }
            contacts.append(c)
            slotIndex += 1
            if q.forceSingleTouch { break }
        }
        if q.forceSingleTouch && header.contactCount > 1 { header.contactCount = 1 }
        return true
    }
}
