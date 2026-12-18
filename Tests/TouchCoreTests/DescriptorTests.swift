import Testing
@testable import TouchCore

@Suite struct DescriptorTests {
    /// Many monitor controllers declare a Pen (0x02) or generic Digitizer (0x01) application
    /// collection instead of Touch Screen. Those must still produce a usable layout.
    @Test(arguments: [UInt8(0x01), 0x02])
    func penAndGenericDigitizerMonitorsAreUsable(appUsage: UInt8) throws {
        var bytes = SyntheticDescriptors.parallel10
        let marker: [UInt8] = [0x09, 0x04, 0xA1, 0x01] // Usage (Touch Screen), Collection (Application)
        let at = try #require((0...(bytes.count - 4)).first { Array(bytes[$0..<$0 + 4]) == marker })
        bytes[at + 1] = appUsage
        let layout = ReportLayout.build(from: try DescriptorParser.parse(bytes))
        #expect(layout.inputs.first?.kind == .touchScreen)
        #expect(layout.inputs.first?.slots.count == 10)
    }

    @Test func parallelTenFingerLayout() throws {
        let d = try DescriptorParser.parse(SyntheticDescriptors.parallel10)
        let layout = ReportLayout.build(from: d)
        #expect(layout.usesReportIDs)
        #expect(layout.inputs.count == 1)
        let r = layout.inputs[0]
        #expect(r.kind == .touchScreen)
        #expect(r.slots.count == 10)
        #expect(r.contactCount.exists)
        #expect(r.scanTime.exists)
        let s = r.slots[0]
        #expect(s.tip.exists && s.confidence.exists && s.contactID.exists && s.width.exists && s.height.exists)
        #expect(s.x.logicalMax == 4095 && s.y.logicalMax == 4095)
        // Finger = 1+1+6 bits + 8 id + 16 x + 16 y + 16 w + 16 h = 80 bits; report ID byte first.
        #expect(s.tip.bitOffset == 8)
        #expect(s.x.bitOffset == 8 + 16)
        #expect(r.slots[1].tip.bitOffset == 8 + 80)
        #expect(r.byteLength == 1 + 10 * 10 + 2 + 1)
        #expect(layout.contactCountMaximum?.reportID == 2)
        #expect(layout.inputMode?.reportID == 3)
        #expect(layout.deviceIndex?.reportID == 3)
        #expect(layout.isMultiTouch)
    }

    @Test func hybridLayoutHasTwoSlots() throws {
        let layout = ReportLayout.build(from: try DescriptorParser.parse(SyntheticDescriptors.hybrid2))
        #expect(layout.inputs[0].slots.count == 2)
        #expect(layout.maxSlotsPerReport == 2)
    }

    @Test func singleTouchAndMouseEmulation() throws {
        let single = ReportLayout.build(from: try DescriptorParser.parse(SyntheticDescriptors.singleTouch))
        #expect(!single.usesReportIDs)
        #expect(single.inputs.count == 1 && single.inputs[0].slots.count == 1)
        #expect(single.inputs[0].slots[0].tip.exists)
        #expect(!single.isMultiTouch)

        let mouse = ReportLayout.build(from: try DescriptorParser.parse(SyntheticDescriptors.absoluteMouse))
        #expect(mouse.inputs.count == 1)
        #expect(mouse.inputs[0].kind == .absoluteMouse)
        #expect(mouse.inputs[0].slots[0].tip.exists, "button 1 acts as tip")
        #expect(mouse.hasAbsoluteMouseReports && !mouse.hasDigitizerReports)
    }

    @Test func pushPopRestoresGlobals() throws {
        var b = DescriptorBuilder()
        b.usagePage(HIDUsage.pageDigitizer); b.usage(HIDUsage.dgTouchScreen); b.collection(1)
        b.logicalMin(0); b.logicalMax(1); b.reportSize(1); b.reportCount(1)
        b.push()
        b.reportSize(16); b.logicalMax(1000)
        b.usagePage(HIDUsage.pageGenericDesktop); b.usage(HIDUsage.gdX); b.input(DescriptorBuilder.dataVarAbs)
        b.pop()
        b.usage(HIDUsage.dgTipSwitch); b.input(DescriptorBuilder.dataVarAbs)
        b.endCollection()
        let d = try DescriptorParser.parse(b.bytes)
        let tip = try #require(d.elements.first { $0.usage == HIDUsage.dgTipSwitch })
        #expect(tip.usagePage == HIDUsage.pageDigitizer, "usage page restored by Pop")
        #expect(tip.bitSize == 1 && tip.logicalMax == 1 && tip.bitOffset == 16)
    }

    @Test func signedLogicalRangeAndUnsignedMax() throws {
        var b = DescriptorBuilder()
        b.usagePage(HIDUsage.pageGenericDesktop); b.usage(HIDUsage.gdMouse); b.collection(1)
        b.logicalMin(-127); b.logicalMax(127); b.reportSize(8); b.reportCount(1)
        b.usage(HIDUsage.gdX); b.input(DescriptorBuilder.dataVarAbs | DescriptorBuilder.relative)
        // 0xFFFF encoded in 2 bytes must read back as 65535 because min ≥ 0.
        b.logicalMin(0)
        b.item(type: 1, tag: 0x2, 0xFFFF, forceSize: 2)
        b.reportSize(16); b.usage(HIDUsage.gdY); b.input(DescriptorBuilder.dataVarAbs)
        b.endCollection()
        let d = try DescriptorParser.parse(b.bytes)
        #expect(d.elements[0].logicalMin == -127 && d.elements[0].isSigned)
        #expect(d.elements[1].logicalMax == 65535)
    }

    @Test func usageRangeExpands() throws {
        let d = try DescriptorParser.parse(SyntheticDescriptors.absoluteMouse)
        let buttons = d.elements.filter { $0.usagePage == HIDUsage.pageButton }
        #expect(buttons.map(\.usage) == [1, 2, 3])
    }

    @Test func malformedDescriptorsThrow() {
        #expect(throws: DescriptorError.self) { try DescriptorParser.parse([0x05]) }
        #expect(throws: DescriptorError.self) { try DescriptorParser.parse([0xA1, 0x01]) }
        #expect(throws: DescriptorError.self) { try DescriptorParser.parse([0xB4]) }
    }
}

@Suite struct DecoderTests {
    @Test func bitExtractionAtOddOffsetsAndSigned() {
        let bytes: [UInt8] = [0b1011_0110, 0b0000_0011, 0xFF, 0x7F]
        bytes.withUnsafeBytes { p in
            #expect(readField(p, FieldRef(bitOffset: 1, bitSize: 3, signed: false, logicalMin: 0, logicalMax: 7)) == 0b011)
            #expect(readField(p, FieldRef(bitOffset: 4, bitSize: 6, signed: false, logicalMin: 0, logicalMax: 63)) == 0b11_1011)
            #expect(readField(p, FieldRef(bitOffset: 16, bitSize: 8, signed: true, logicalMin: -128, logicalMax: 127)) == -1)
            #expect(readField(p, FieldRef(bitOffset: 16, bitSize: 16, signed: false, logicalMin: 0, logicalMax: 65535)) == 0x7FFF)
            #expect(readField(p, FieldRef(bitOffset: 30, bitSize: 8, signed: false, logicalMin: 0, logicalMax: 255)) == 0, "out of range reads 0")
        }
    }

    @Test func roundTripAllContacts() throws {
        let layout = ReportLayout.build(from: try DescriptorParser.parse(SyntheticDescriptors.parallel10))
        let contacts = (0..<10).map { RawContact(id: UInt32(i: $0 + 3), tip: true, confident: $0 != 4, x: Double($0) / 10, y: 1 - Double($0) / 10, width: 0.01, height: 0.02) }
        let bytes = ReportEncoder.encode(layout: layout, contacts: contacts)
        let decoder = ReportDecoder(layout: layout)
        let buf = FixedBuffer(capacity: 20, filler: RawContact.zero)
        var header = DecodedHeader()
        let ok = bytes.withUnsafeBytes { decoder.decode($0, into: buf, header: &header) }
        #expect(ok)
        #expect(header.contactCount == 10)
        #expect(buf.count == 10)
        for i in 0..<10 {
            #expect(buf[i].id == UInt32(i + 3))
            #expect(abs(buf[i].x - Double(i) / 10) < 0.001)
            #expect(abs(buf[i].y - (1 - Double(i) / 10)) < 0.001)
            #expect(buf[i].confident == (i != 4))
        }
    }

    @Test func quirksSwapAndInvert() throws {
        let layout = ReportLayout.build(from: try DescriptorParser.parse(SyntheticDescriptors.singleTouch))
        let bytes = ReportEncoder.encode(layout: layout, contacts: [RawContact(id: 0, tip: true, confident: true, x: 0.25, y: 0.75)])
        var q = DeviceQuirks(); q.swapXY = true; q.invertX = true
        let decoder = ReportDecoder(layout: layout, quirks: q)
        let buf = FixedBuffer(capacity: 20, filler: RawContact.zero)
        var header = DecodedHeader()
        _ = bytes.withUnsafeBytes { decoder.decode($0, into: buf, header: &header) }
        #expect(abs(buf[0].x - 0.25) < 0.001) // swapped → 0.75, inverted → 0.25
        #expect(abs(buf[0].y - 0.25) < 0.001)
        #expect(header.contactCount == -1)
    }

    @Test func unknownReportIDIsIgnored() throws {
        let layout = ReportLayout.build(from: try DescriptorParser.parse(SyntheticDescriptors.parallel10))
        let decoder = ReportDecoder(layout: layout)
        let buf = FixedBuffer(capacity: 20, filler: RawContact.zero)
        var header = DecodedHeader()
        let ok = [UInt8](repeating: 0, count: 8).withUnsafeBytes { p -> Bool in
            var b = [UInt8](p); b[0] = 9
            return b.withUnsafeBytes { decoder.decode($0, into: buf, header: &header) }
        }
        #expect(!ok)
    }
}

extension UInt32 {
    init(i: Int) { self.init(i) }
}
