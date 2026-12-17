/// A real HID report-descriptor parser (HID 1.11 §6.2.2).
///
/// Handles the global item state table with Push/Pop, local usages / usage ranges
/// (including 32-bit extended usages), Report ID, Report Size / Count, logical and
/// physical ranges with correct sign handling, unit and unit exponent, collections,
/// and long items (skipped).

public enum ReportKind: UInt8, Sendable, CustomStringConvertible {
    case input, output, feature
    public var description: String {
        switch self { case .input: "Input"; case .output: "Output"; case .feature: "Feature" }
    }
}

public struct CollectionNode: Sendable, Equatable {
    /// 0 Physical, 1 Application, 2 Logical, 3 Report, …
    public var type: UInt8
    public var usagePage: UInt16
    public var usage: UInt16
    public var parent: Int
    public var depth: Int
}

public struct ReportElement: Sendable, Equatable {
    public var kind: ReportKind
    public var reportID: UInt8
    /// Bit offset within the report payload, not counting the Report ID byte.
    public var bitOffset: Int
    public var bitSize: Int
    public var usagePage: UInt16
    /// For array items: the first usage of the usage list (usage minimum).
    public var usage: UInt16
    /// For array items: the last usage of the usage list (usage maximum).
    public var usageMax: UInt16
    public var logicalMin: Int64
    public var logicalMax: Int64
    public var physicalMin: Int64
    public var physicalMax: Int64
    public var unit: UInt32
    public var unitExponent: Int8
    /// Main item data bits (bit 0 constant, bit 1 variable, bit 2 relative, …).
    public var flags: UInt32
    /// Index of the innermost enclosing collection, or -1.
    public var collection: Int

    public var isConstant: Bool { flags & 0x1 != 0 }
    public var isVariable: Bool { flags & 0x2 != 0 }
    public var isRelative: Bool { flags & 0x4 != 0 }
    public var isSigned: Bool { logicalMin < 0 }
}

public struct ParsedDescriptor: Sendable {
    public var collections: [CollectionNode]
    public var elements: [ReportElement]
    public var usesReportIDs: Bool
    /// Payload bit length per (kind, report ID), excluding the Report ID byte.
    public var reportBits: [Int: Int]

    @inline(__always) static func key(_ kind: ReportKind, _ id: UInt8) -> Int { Int(kind.rawValue) << 8 | Int(id) }

    /// Total report length in bytes, including the Report ID byte when IDs are used.
    public func reportByteLength(kind: ReportKind, reportID: UInt8) -> Int {
        let bits = reportBits[Self.key(kind, reportID)] ?? 0
        return (bits + 7) / 8 + (usesReportIDs ? 1 : 0)
    }

    public func reportIDs(kind: ReportKind) -> [UInt8] {
        reportBits.keys.filter { $0 >> 8 == Int(kind.rawValue) }.map { UInt8($0 & 0xFF) }.sorted()
    }

    /// Walks up from `collection` and returns the first ancestor (inclusive) matching the predicate.
    public func ancestor(of collection: Int, where match: (CollectionNode) -> Bool) -> Int? {
        var c = collection
        while c >= 0 {
            if match(collections[c]) { return c }
            c = collections[c].parent
        }
        return nil
    }

    /// The top-level application collection that contains `collection`.
    public func application(of collection: Int) -> CollectionNode? {
        var c = collection
        var app: Int? = nil
        while c >= 0 {
            if collections[c].type == 1 { app = c }
            c = collections[c].parent
        }
        return app.map { collections[$0] }
    }
}

public enum DescriptorError: Error, Equatable {
    case truncated(offset: Int)
    case unbalancedCollection(offset: Int)
    case popWithoutPush(offset: Int)
    case empty
}

public enum DescriptorParser {
    private struct Globals {
        var usagePage: UInt16 = 0
        var logicalMin: Int64 = 0
        var logicalMaxSigned: Int64 = 0
        var logicalMaxUnsigned: Int64 = 0
        var physicalMin: Int64 = 0
        var physicalMaxSigned: Int64 = 0
        var physicalMaxUnsigned: Int64 = 0
        var unitExponent: Int8 = 0
        var unit: UInt32 = 0
        var reportSize: Int = 0
        var reportID: UInt8 = 0
        var reportCount: Int = 0
    }

    /// A local usage, resolved against the usage page in effect at the main item.
    private struct LocalUsage {
        var value: UInt32
        var extended: Bool
        func resolve(_ page: UInt16) -> (UInt16, UInt16) {
            extended ? (UInt16(value >> 16), UInt16(value & 0xFFFF)) : (page, UInt16(value & 0xFFFF))
        }
    }

    public static func parse(_ bytes: [UInt8]) throws -> ParsedDescriptor {
        guard !bytes.isEmpty else { throw DescriptorError.empty }
        var g = Globals()
        var stack: [Globals] = []
        var usages: [LocalUsage] = []
        var usageMin: LocalUsage? = nil
        var usageMax: LocalUsage? = nil
        var collections: [CollectionNode] = []
        var collectionStack: [Int] = []
        var elements: [ReportElement] = []
        var reportBits: [Int: Int] = [:]
        var usesReportIDs = false

        func clearLocals() { usages.removeAll(keepingCapacity: true); usageMin = nil; usageMax = nil }

        func resolvedUsages() -> [(UInt16, UInt16)] {
            var list = usages.map { $0.resolve(g.usagePage) }
            if let lo = usageMin, let hi = usageMax {
                let (p, a) = lo.resolve(g.usagePage)
                let (_, b) = hi.resolve(g.usagePage)
                if a <= b {
                    var u = Int(a)
                    while u <= Int(b) && list.count < 4096 { list.append((p, UInt16(u))); u += 1 }
                }
            }
            return list
        }

        var i = 0
        while i < bytes.count {
            let prefix = bytes[i]
            if prefix == 0xFE { // long item: [FE][size][tag][data…]
                guard i + 2 < bytes.count else { throw DescriptorError.truncated(offset: i) }
                i += 3 + Int(bytes[i + 1])
                continue
            }
            var size = Int(prefix & 0x3)
            if size == 3 { size = 4 }
            let type = (prefix >> 2) & 0x3
            let tag = prefix >> 4
            guard i + 1 + size <= bytes.count else { throw DescriptorError.truncated(offset: i) }
            var u: UInt32 = 0
            for k in 0..<size { u |= UInt32(bytes[i + 1 + k]) << (8 * UInt32(k)) }
            let s: Int64
            switch size {
            case 1: s = Int64(Int8(truncatingIfNeeded: u))
            case 2: s = Int64(Int16(truncatingIfNeeded: u))
            case 4: s = Int64(Int32(bitPattern: u))
            default: s = 0
            }
            let itemOffset = i
            i += 1 + size

            switch type {
            case 0: // Main
                switch tag {
                case 0x8, 0x9, 0xB:
                    let kind: ReportKind = tag == 0x8 ? .input : (tag == 0x9 ? .output : .feature)
                    let key = ParsedDescriptor.key(kind, g.reportID)
                    let start = reportBits[key] ?? 0
                    let isConstant = u & 0x1 != 0
                    let isVariable = u & 0x2 != 0
                    let list = resolvedUsages()
                    let logicalMax = (g.logicalMin >= 0 && g.logicalMaxSigned < 0) ? g.logicalMaxUnsigned : g.logicalMaxSigned
                    let physicalMax = (g.physicalMin >= 0 && g.physicalMaxSigned < 0) ? g.physicalMaxUnsigned : g.physicalMaxSigned
                    if !(isConstant && list.isEmpty) && g.reportSize > 0 {
                        for k in 0..<g.reportCount {
                            let (page, usage): (UInt16, UInt16)
                            let maxUsage: UInt16
                            if isVariable {
                                if list.isEmpty { (page, usage) = (g.usagePage, 0) } else { (page, usage) = list[min(k, list.count - 1)] }
                                maxUsage = usage
                            } else {
                                (page, usage) = list.first ?? (g.usagePage, 0)
                                maxUsage = list.last?.1 ?? usage
                            }
                            elements.append(ReportElement(
                                kind: kind, reportID: g.reportID,
                                bitOffset: start + k * g.reportSize, bitSize: g.reportSize,
                                usagePage: page, usage: usage, usageMax: maxUsage,
                                logicalMin: g.logicalMin, logicalMax: logicalMax,
                                physicalMin: g.physicalMin, physicalMax: physicalMax,
                                unit: g.unit, unitExponent: g.unitExponent,
                                flags: u, collection: collectionStack.last ?? -1))
                        }
                    }
                    reportBits[key] = start + g.reportSize * g.reportCount
                    clearLocals()
                case 0xA: // Collection
                    let (page, usage) = resolvedUsages().first ?? (g.usagePage, 0)
                    collections.append(CollectionNode(
                        type: UInt8(truncatingIfNeeded: u), usagePage: page, usage: usage,
                        parent: collectionStack.last ?? -1, depth: collectionStack.count))
                    collectionStack.append(collections.count - 1)
                    clearLocals()
                case 0xC: // End Collection
                    guard !collectionStack.isEmpty else { throw DescriptorError.unbalancedCollection(offset: itemOffset) }
                    collectionStack.removeLast()
                    clearLocals()
                default:
                    clearLocals()
                }
            case 1: // Global
                switch tag {
                case 0x0: g.usagePage = UInt16(truncatingIfNeeded: u)
                case 0x1: g.logicalMin = s
                case 0x2: g.logicalMaxSigned = s; g.logicalMaxUnsigned = Int64(u)
                case 0x3: g.physicalMin = s
                case 0x4: g.physicalMaxSigned = s; g.physicalMaxUnsigned = Int64(u)
                case 0x5:
                    var e = Int8(truncatingIfNeeded: u & 0xF)
                    if e > 7 { e -= 16 }
                    g.unitExponent = e
                case 0x6: g.unit = u
                case 0x7: g.reportSize = Int(u)
                case 0x8: g.reportID = UInt8(truncatingIfNeeded: u); usesReportIDs = true
                case 0x9: g.reportCount = Int(u)
                case 0xA: stack.append(g)
                case 0xB:
                    guard let top = stack.popLast() else { throw DescriptorError.popWithoutPush(offset: itemOffset) }
                    g = top
                default: break
                }
            case 2: // Local
                let lu = LocalUsage(value: u, extended: size == 4)
                switch tag {
                case 0x0: usages.append(lu)
                case 0x1: usageMin = lu
                case 0x2: usageMax = lu
                default: break // designators, strings, delimiters: not needed
                }
            default:
                break // reserved
            }
        }
        guard collectionStack.isEmpty else { throw DescriptorError.unbalancedCollection(offset: bytes.count) }
        return ParsedDescriptor(collections: collections, elements: elements,
                                usesReportIDs: usesReportIDs, reportBits: reportBits)
    }
}
