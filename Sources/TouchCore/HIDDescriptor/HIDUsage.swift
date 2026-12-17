/// HID usage pages and usages that matter for touch digitizers (HID Usage Tables 1.4).
public enum HIDUsage {
    // Pages
    public static let pageGenericDesktop: UInt16 = 0x01
    public static let pageButton: UInt16 = 0x09
    public static let pageDigitizer: UInt16 = 0x0D

    // Generic Desktop
    public static let gdPointer: UInt16 = 0x01
    public static let gdMouse: UInt16 = 0x02
    public static let gdX: UInt16 = 0x30
    public static let gdY: UInt16 = 0x31

    // Digitizer
    public static let dgDigitizer: UInt16 = 0x01
    public static let dgPen: UInt16 = 0x02
    public static let dgTouchScreen: UInt16 = 0x04
    public static let dgTouchPad: UInt16 = 0x05
    public static let dgDeviceConfiguration: UInt16 = 0x0E
    public static let dgStylus: UInt16 = 0x20
    public static let dgFinger: UInt16 = 0x22
    public static let dgDeviceSettings: UInt16 = 0x23
    public static let dgTipPressure: UInt16 = 0x30
    public static let dgInRange: UInt16 = 0x32
    public static let dgTipSwitch: UInt16 = 0x42
    public static let dgConfidence: UInt16 = 0x47
    public static let dgWidth: UInt16 = 0x48
    public static let dgHeight: UInt16 = 0x49
    public static let dgContactIdentifier: UInt16 = 0x51
    public static let dgDeviceMode: UInt16 = 0x52
    public static let dgDeviceIndex: UInt16 = 0x53
    public static let dgContactCount: UInt16 = 0x54
    public static let dgContactCountMaximum: UInt16 = 0x55
    public static let dgScanTime: UInt16 = 0x56

    /// Human-readable usage name for descriptor dumps.
    public static func name(page: UInt16, usage: UInt16) -> String {
        switch (page, usage) {
        case (pageGenericDesktop, gdPointer): return "Pointer"
        case (pageGenericDesktop, gdMouse): return "Mouse"
        case (pageGenericDesktop, gdX): return "X"
        case (pageGenericDesktop, gdY): return "Y"
        case (pageButton, let u): return "Button \(u)"
        case (pageDigitizer, dgDigitizer): return "Digitizer"
        case (pageDigitizer, dgPen): return "Pen"
        case (pageDigitizer, dgTouchScreen): return "Touch Screen"
        case (pageDigitizer, dgTouchPad): return "Touch Pad"
        case (pageDigitizer, dgDeviceConfiguration): return "Device Configuration"
        case (pageDigitizer, dgStylus): return "Stylus"
        case (pageDigitizer, dgFinger): return "Finger"
        case (pageDigitizer, dgDeviceSettings): return "Device Settings"
        case (pageDigitizer, dgTipPressure): return "Tip Pressure"
        case (pageDigitizer, dgInRange): return "In Range"
        case (pageDigitizer, dgTipSwitch): return "Tip Switch"
        case (pageDigitizer, dgConfidence): return "Confidence"
        case (pageDigitizer, dgWidth): return "Width"
        case (pageDigitizer, dgHeight): return "Height"
        case (pageDigitizer, dgContactIdentifier): return "Contact Identifier"
        case (pageDigitizer, dgDeviceMode): return "Device Mode"
        case (pageDigitizer, dgDeviceIndex): return "Device Index"
        case (pageDigitizer, dgContactCount): return "Contact Count"
        case (pageDigitizer, dgContactCountMaximum): return "Contact Count Maximum"
        case (pageDigitizer, dgScanTime): return "Scan Time"
        default:
            return "Page 0x" + String(page, radix: 16) + " Usage 0x" + String(usage, radix: 16)
        }
    }
}
