/// Precomputed, decode-ready layout of a touch device's reports.
///
/// Built once per device from the parsed descriptor. Every field is reduced to a bit
/// offset, a bit size, a sign flag and a logical range, so the hot-path decoder is
/// shifts and masks only.

public struct FieldRef: Sendable, Equatable {
    /// Absolute bit offset in the report bytes (includes the Report ID byte if IDs are used). -1 = absent.
    public var bitOffset: Int
    public var bitSize: Int
    public var signed: Bool
    public var logicalMin: Int64
    public var logicalMax: Int64

    public static let absent = FieldRef(bitOffset: -1, bitSize: 0, signed: false, logicalMin: 0, logicalMax: 0)
    @inline(__always) public var exists: Bool { bitOffset >= 0 }

    init(_ e: ReportElement, idBits: Int) {
        bitOffset = e.bitOffset + idBits
        bitSize = min(e.bitSize, 32)
        signed = e.logicalMin < 0
        logicalMin = e.logicalMin
        logicalMax = e.logicalMax
    }

    public init(bitOffset: Int, bitSize: Int, signed: Bool, logicalMin: Int64, logicalMax: Int64) {
        self.bitOffset = bitOffset; self.bitSize = bitSize; self.signed = signed
        self.logicalMin = logicalMin; self.logicalMax = logicalMax
    }
}

/// One contact slot inside an input report (one finger collection).
public struct SlotLayout: Sendable, Equatable {
    public var tip = FieldRef.absent
    public var inRange = FieldRef.absent
    public var confidence = FieldRef.absent
    public var contactID = FieldRef.absent
    public var x = FieldRef.absent
    public var y = FieldRef.absent
    public var width = FieldRef.absent
    public var height = FieldRef.absent
    public var pressure = FieldRef.absent
    public init() {}
}

public enum SurfaceKind: UInt8, Sendable, CustomStringConvertible {
    case touchScreen, touchPad, absoluteMouse
    public var description: String {
        switch self { case .touchScreen: "touch screen"; case .touchPad: "touch pad"; case .absoluteMouse: "absolute mouse" }
    }
}

public struct InputReportLayout: Sendable, Equatable {
    public var reportID: UInt8
    public var byteLength: Int
    public var kind: SurfaceKind
    public var slots: [SlotLayout]
    public var contactCount: FieldRef
    public var scanTime: FieldRef
}

public struct FeatureFieldRef: Sendable, Equatable {
    public var reportID: UInt8
    public var byteLength: Int
    public var field: FieldRef
}

public struct ReportLayout: Sendable {
    public var usesReportIDs: Bool
    public var inputs: [InputReportLayout]
    /// Report ID → index into `inputs` (256 entries, -1 if not a touch report).
    public var inputIndexByID: [Int]
    public var contactCountMaximum: FeatureFieldRef?
    public var inputMode: FeatureFieldRef?
    public var deviceIndex: FeatureFieldRef?

    public var maxSlotsPerReport: Int { inputs.map(\.slots.count).max() ?? 0 }
    public var hasDigitizerReports: Bool { inputs.contains { $0.kind != .absoluteMouse } }
    public var hasAbsoluteMouseReports: Bool { inputs.contains { $0.kind == .absoluteMouse } }
    public var isMultiTouch: Bool {
        inputs.contains { $0.kind != .absoluteMouse && ($0.slots.count > 1 || $0.contactCount.exists) }
    }
    public var isEmpty: Bool { inputs.isEmpty }

    /// Builds the layout. Returns an empty layout (no inputs) for non-touch descriptors.
    public static func build(from d: ParsedDescriptor) -> ReportLayout {
        let idBits = d.usesReportIDs ? 8 : 0
        var inputs: [InputReportLayout] = []

        func appKind(_ collection: Int) -> SurfaceKind? {
            guard let app = d.application(of: collection) else { return nil }
            switch (app.usagePage, app.usage) {
            case (HIDUsage.pageDigitizer, HIDUsage.dgTouchScreen): return .touchScreen
            // Many monitor controllers describe themselves as a generic or pen digitizer.
            // The app only uses those after the user confirms (a drawing tablet looks the same).
            case (HIDUsage.pageDigitizer, HIDUsage.dgDigitizer), (HIDUsage.pageDigitizer, HIDUsage.dgPen): return .touchScreen
            case (HIDUsage.pageDigitizer, HIDUsage.dgTouchPad): return .touchPad
            case (HIDUsage.pageGenericDesktop, HIDUsage.gdMouse), (HIDUsage.pageGenericDesktop, HIDUsage.gdPointer):
                return .absoluteMouse
            default: return nil
            }
        }

        for id in d.reportIDs(kind: .input) {
            let els = d.elements.filter { $0.kind == .input && $0.reportID == id && !$0.isConstant }
            // Group by (surface kind) — one report normally belongs to one application collection.
            guard let first = els.first(where: { appKind($0.collection) != nil }),
                  let kind = appKind(first.collection) else { continue }
            let mine = els.filter { appKind($0.collection) == kind }

            var contactCount = FieldRef.absent
            var scanTime = FieldRef.absent
            var fingerOrder: [Int] = []
            var fingerElements: [Int: [ReportElement]] = [:]
            var topLevel: [ReportElement] = []

            for e in mine {
                if e.usagePage == HIDUsage.pageDigitizer && e.usage == HIDUsage.dgContactCount && e.isVariable {
                    contactCount = FieldRef(e, idBits: idBits); continue
                }
                if e.usagePage == HIDUsage.pageDigitizer && e.usage == HIDUsage.dgScanTime && e.isVariable {
                    scanTime = FieldRef(e, idBits: idBits); continue
                }
                let finger = d.ancestor(of: e.collection) {
                    $0.usagePage == HIDUsage.pageDigitizer && ($0.usage == HIDUsage.dgFinger || $0.usage == HIDUsage.dgStylus)
                }
                if let f = finger {
                    if fingerElements[f] == nil { fingerOrder.append(f) }
                    fingerElements[f, default: []].append(e)
                } else {
                    topLevel.append(e)
                }
            }

            var slots: [SlotLayout] = []
            if fingerOrder.isEmpty {
                if let s = slot(from: topLevel, idBits: idBits, kind: kind) { slots.append(s) }
            } else {
                for f in fingerOrder {
                    if let s = slot(from: fingerElements[f]!, idBits: idBits, kind: kind) { slots.append(s) }
                }
            }
            guard !slots.isEmpty else { continue }
            inputs.append(InputReportLayout(
                reportID: id, byteLength: d.reportByteLength(kind: .input, reportID: id),
                kind: kind, slots: slots, contactCount: contactCount, scanTime: scanTime))
        }

        var index = [Int](repeating: -1, count: 256)
        for (i, r) in inputs.enumerated() { index[Int(r.reportID)] = i }

        func feature(_ usage: UInt16) -> FeatureFieldRef? {
            let candidates = d.elements.filter {
                $0.kind == .feature && $0.usagePage == HIDUsage.pageDigitizer && $0.usage == usage && $0.isVariable && !$0.isConstant
            }
            // Prefer the one inside a Device Configuration application collection.
            let preferred = candidates.first {
                d.application(of: $0.collection).map { $0.usagePage == HIDUsage.pageDigitizer && $0.usage == HIDUsage.dgDeviceConfiguration } ?? false
            } ?? candidates.first
            guard let e = preferred else { return nil }
            return FeatureFieldRef(reportID: e.reportID,
                                   byteLength: d.reportByteLength(kind: .feature, reportID: e.reportID),
                                   field: FieldRef(e, idBits: idBits))
        }

        return ReportLayout(usesReportIDs: d.usesReportIDs, inputs: inputs, inputIndexByID: index,
                            contactCountMaximum: feature(HIDUsage.dgContactCountMaximum),
                            inputMode: feature(HIDUsage.dgDeviceMode),
                            deviceIndex: feature(HIDUsage.dgDeviceIndex))
    }

    private static func slot(from els: [ReportElement], idBits: Int, kind: SurfaceKind) -> SlotLayout? {
        var s = SlotLayout()
        for e in els {
            switch (e.usagePage, e.usage) {
            case (HIDUsage.pageGenericDesktop, HIDUsage.gdX) where e.isVariable:
                if e.isRelative { return nil }
                if !s.x.exists { s.x = FieldRef(e, idBits: idBits) }
            case (HIDUsage.pageGenericDesktop, HIDUsage.gdY) where e.isVariable:
                if e.isRelative { return nil }
                if !s.y.exists { s.y = FieldRef(e, idBits: idBits) }
            case (HIDUsage.pageDigitizer, HIDUsage.dgTipSwitch): s.tip = FieldRef(e, idBits: idBits)
            case (HIDUsage.pageDigitizer, HIDUsage.dgInRange): s.inRange = FieldRef(e, idBits: idBits)
            case (HIDUsage.pageDigitizer, HIDUsage.dgConfidence): s.confidence = FieldRef(e, idBits: idBits)
            case (HIDUsage.pageDigitizer, HIDUsage.dgContactIdentifier): s.contactID = FieldRef(e, idBits: idBits)
            case (HIDUsage.pageDigitizer, HIDUsage.dgWidth): s.width = FieldRef(e, idBits: idBits)
            case (HIDUsage.pageDigitizer, HIDUsage.dgHeight): s.height = FieldRef(e, idBits: idBits)
            case (HIDUsage.pageDigitizer, HIDUsage.dgTipPressure): s.pressure = FieldRef(e, idBits: idBits)
            case (HIDUsage.pageButton, 1) where e.isVariable:
                // Absolute-mouse emulation: primary button acts as the tip switch.
                if kind == .absoluteMouse && !s.tip.exists { s.tip = FieldRef(e, idBits: idBits) }
            default: break
            }
        }
        guard s.x.exists, s.y.exists else { return nil }
        return s
    }
}

extension ReportLayout: CustomStringConvertible {
    public var description: String {
        var lines: [String] = []
        lines.append("Report IDs used: \(usesReportIDs)")
        for r in inputs {
            lines.append("Input report \(r.reportID) (\(r.byteLength) bytes): \(r.kind), \(r.slots.count) contact slot(s)" +
                         (r.contactCount.exists ? ", contact count @bit \(r.contactCount.bitOffset)" : "") +
                         (r.scanTime.exists ? ", scan time" : ""))
            if let s = r.slots.first {
                lines.append("  slot 0: x[\(s.x.logicalMin)…\(s.x.logicalMax)] @\(s.x.bitOffset)/\(s.x.bitSize)b, " +
                             "y[\(s.y.logicalMin)…\(s.y.logicalMax)] @\(s.y.bitOffset)/\(s.y.bitSize)b" +
                             (s.tip.exists ? ", tip" : "") + (s.confidence.exists ? ", confidence" : "") +
                             (s.contactID.exists ? ", contact id" : "") +
                             (s.width.exists ? ", width/height" : ""))
            }
        }
        if let c = contactCountMaximum { lines.append("Feature: Contact Count Maximum in report \(c.reportID)") }
        if let m = inputMode { lines.append("Feature: Input Mode in report \(m.reportID) (\(m.byteLength) bytes)") }
        lines.append("Multi-touch: \(isMultiTouch)  max slots/report: \(maxSlotsPerReport)")
        return lines.joined(separator: "\n")
    }
}
