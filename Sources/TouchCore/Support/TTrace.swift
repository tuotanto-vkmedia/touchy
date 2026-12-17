import Foundation

/// `.ttrace` recordings: the device descriptor plus raw input reports with timestamps.
///
///     TTRACE 1
///     name Philips 222B Touch
///     vidpid 1234 5678
///     descriptor 05 0d 09 04 a1 01 …
///     r <nanoseconds since start> <hex bytes>
public struct TTrace: Sendable {
    public struct Report: Sendable { public var time: UInt64; public var bytes: [UInt8] }

    public var name: String
    public var vendorID: Int
    public var productID: Int
    public var descriptor: [UInt8]
    public var reports: [Report]

    public init(name: String, vendorID: Int, productID: Int, descriptor: [UInt8], reports: [Report] = []) {
        self.name = name; self.vendorID = vendorID; self.productID = productID
        self.descriptor = descriptor; self.reports = reports
    }

    public enum ParseError: Error { case badHeader, badLine(Int), noDescriptor }

    public static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
    }

    public static func bytes(fromHex s: Substring) -> [UInt8]? {
        var out: [UInt8] = []
        for tok in s.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\t" }) {
            var t = tok
            if t.hasPrefix("0x") { t = t.dropFirst(2) }
            guard let v = UInt8(t, radix: 16) else { return nil }
            out.append(v)
        }
        return out
    }

    public var header: String {
        "TTRACE 1\nname \(name)\nvidpid \(vendorID) \(productID)\ndescriptor \(Self.hex(descriptor))\n"
    }

    public static func reportLine(time: UInt64, bytes: [UInt8]) -> String {
        "r \(time) \(hex(bytes))\n"
    }

    public func serialized() -> String {
        var s = header
        for r in reports { s += Self.reportLine(time: r.time, bytes: r.bytes) }
        return s
    }

    public static func parse(_ text: String) throws -> TTrace {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: true)[...]
        guard let first = lines.popFirst(), first.hasPrefix("TTRACE") else { throw ParseError.badHeader }
        var t = TTrace(name: "", vendorID: 0, productID: 0, descriptor: [])
        var lineNo = 1
        for line in lines {
            lineNo += 1
            if line.hasPrefix("#") { continue }
            let parts = line.split(separator: " ", maxSplits: 1)
            guard let key = parts.first else { continue }
            let rest = parts.count > 1 ? parts[1] : ""
            switch key {
            case "name": t.name = String(rest)
            case "vidpid":
                let v = rest.split(separator: " ")
                t.vendorID = Int(v.first ?? "") ?? 0
                t.productID = Int(v.dropFirst().first ?? "") ?? 0
            case "descriptor":
                guard let b = bytes(fromHex: rest) else { throw ParseError.badLine(lineNo) }
                t.descriptor = b
            case "r":
                let rp = rest.split(separator: " ", maxSplits: 1)
                guard let time = UInt64(rp.first ?? ""), rp.count == 2, let b = bytes(fromHex: rp[1]) else {
                    throw ParseError.badLine(lineNo)
                }
                t.reports.append(Report(time: time, bytes: b))
            default:
                continue
            }
        }
        guard !t.descriptor.isEmpty else { throw ParseError.noDescriptor }
        return t
    }
}
