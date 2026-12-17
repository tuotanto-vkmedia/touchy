/// The inverse of `ReportDecoder`: builds raw report bytes from contacts.
/// Used by tests, fixtures, the replay tool and the latency bench — never by the driver.
public enum ReportEncoder {
    public static func writeField(_ bytes: inout [UInt8], _ f: FieldRef, _ value: Int64) {
        guard f.exists, f.bitSize > 0 else { return }
        let v = UInt64(bitPattern: value)
        for bit in 0..<f.bitSize {
            let abs = f.bitOffset + bit
            let byte = abs >> 3
            guard byte < bytes.count else { return }
            let mask = UInt8(1 << (abs & 7))
            if (v >> UInt64(bit)) & 1 == 1 { bytes[byte] |= mask } else { bytes[byte] &= ~mask }
        }
    }

    static func denormalize(_ n: Double, _ f: FieldRef) -> Int64 {
        f.logicalMin + Int64((min(max(n, 0), 1) * Double(f.logicalMax - f.logicalMin)).rounded())
    }

    /// Encodes `contacts` into one report of `layout.inputs[reportIndex]`.
    /// `contactCount` is written to the Contact Count field when present (-1 = number of contacts).
    public static func encode(layout: ReportLayout, reportIndex: Int = 0, contacts: [RawContact],
                              contactCount: Int = -1, scanTime: Int64 = 0) -> [UInt8] {
        let r = layout.inputs[reportIndex]
        var bytes = [UInt8](repeating: 0, count: r.byteLength)
        if layout.usesReportIDs { bytes[0] = r.reportID }
        writeField(&bytes, r.contactCount, Int64(contactCount >= 0 ? contactCount : contacts.count))
        writeField(&bytes, r.scanTime, scanTime)
        for (i, c) in contacts.prefix(r.slots.count).enumerated() {
            let s = r.slots[i]
            writeField(&bytes, s.tip, c.tip ? 1 : 0)
            writeField(&bytes, s.inRange, c.tip ? 1 : 0)
            writeField(&bytes, s.confidence, c.confident ? 1 : 0)
            writeField(&bytes, s.contactID, Int64(c.id))
            writeField(&bytes, s.x, denormalize(c.x, s.x))
            writeField(&bytes, s.y, denormalize(c.y, s.y))
            if c.width >= 0 { writeField(&bytes, s.width, denormalize(c.width, s.width)) }
            if c.height >= 0 { writeField(&bytes, s.height, denormalize(c.height, s.height)) }
            if c.pressure >= 0 { writeField(&bytes, s.pressure, denormalize(c.pressure, s.pressure)) }
        }
        return bytes
    }

    /// Splits a frame into hybrid-mode reports: the first carries the total count, later ones 0.
    public static func encodeFrame(layout: ReportLayout, contacts: [RawContact], scanTime: Int64 = 0) -> [[UInt8]] {
        let per = max(layout.inputs[0].slots.count, 1)
        if contacts.isEmpty {
            return [encode(layout: layout, contacts: [], contactCount: 0, scanTime: scanTime)]
        }
        var out: [[UInt8]] = []
        var i = 0
        while i < contacts.count {
            let chunk = Array(contacts[i..<min(i + per, contacts.count)])
            out.append(encode(layout: layout, contacts: chunk, contactCount: i == 0 ? contacts.count : 0, scanTime: scanTime))
            i += per
        }
        return out
    }
}
