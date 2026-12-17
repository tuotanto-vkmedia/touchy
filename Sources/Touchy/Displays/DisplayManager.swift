import AppKit
import CoreGraphics
import TouchCore

struct DisplayInfo: Identifiable, Equatable {
    let id: CGDirectDisplayID
    let key: DisplayKey
    /// Global points (CG space), already the mirror-set primary's bounds when mirrored.
    let bounds: CGRect
    let rotation: Int
    let name: String
    let isBuiltin: Bool
    let sizeMM: CGSize
    let refreshRate: Double

    var pnpID: String {
        // EDID manufacturer: three 5-bit letters packed in 15 bits.
        let v = key.vendor
        let chars = [(v >> 10) & 0x1F, (v >> 5) & 0x1F, v & 0x1F].map { Character(UnicodeScalar(UInt8(64 + $0))) }
        return String(chars)
    }
    var summary: String {
        "\(name) — \(Int(bounds.width))×\(Int(bounds.height)) pt at (\(Int(bounds.minX)), \(Int(bounds.minY)))" + (rotation != 0 ? ", rotated \(rotation)°" : "")
    }
}

/// Enumerates displays, follows reconfiguration (add, remove, move, mode, mirror, rotation)
/// and resolves persisted bindings to live display geometry.
final class DisplayManager: ObservableObject {
    @Published private(set) var displays: [DisplayInfo] = []
    var onChange: (() -> Void)?
    private var pending = false

    init() {
        refresh()
        let context = Unmanaged.passUnretained(self).toOpaque()
        CGDisplayRegisterReconfigurationCallback({ _, flags, ctx in
            guard let ctx, !flags.contains(.beginConfigurationFlag) else { return }
            let me = Unmanaged<DisplayManager>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.async { me.scheduleRefresh() }
        }, context)
    }

    private func scheduleRefresh() {
        guard !pending else { return }
        pending = true
        // Reconfiguration arrives as a burst; settle briefly before re-resolving.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.pending = false
            self.refresh()
            self.onChange?()
        }
    }

    func refresh() {
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetOnlineDisplayList(count, &ids, &count)
        var names: [CGDirectDisplayID: String] = [:]
        for s in NSScreen.screens {
            if let n = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                names[CGDirectDisplayID(n.uint32Value)] = s.localizedName
            }
        }
        displays = ids.prefix(Int(count)).compactMap { id -> DisplayInfo? in
            guard CGDisplayIsActive(id) != 0 || CGDisplayIsInMirrorSet(id) != 0 else { return nil }
            var boundsID = id
            if CGDisplayIsInMirrorSet(id) != 0 {
                let primary = CGDisplayPrimaryDisplay(id)
                if primary != kCGNullDirectDisplay { boundsID = primary }
            }
            let uuid: String
            if let u = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() {
                uuid = (CFUUIDCreateString(nil, u) as String?) ?? ""
            } else { uuid = "" }
            let key = DisplayKey(vendor: CGDisplayVendorNumber(id), model: CGDisplayModelNumber(id),
                                 serial: CGDisplaySerialNumber(id), uuid: uuid,
                                 name: names[id] ?? names[boundsID] ?? "Display \(id)")
            let refresh = CGDisplayCopyDisplayMode(id)?.refreshRate ?? 0
            return DisplayInfo(id: id, key: key, bounds: CGDisplayBounds(boundsID),
                               rotation: Int(CGDisplayRotation(id).rounded()), name: key.name,
                               isBuiltin: CGDisplayIsBuiltin(id) != 0, sizeMM: CGDisplayScreenSize(id),
                               refreshRate: refresh > 0 ? refresh : 60)
        }
    }

    /// Finds the live display for a persisted key. Prefers an exact EDID match (vendor, model,
    /// serial); with identical serial-less monitors, the display UUID breaks the tie.
    func resolve(_ key: DisplayKey) -> DisplayInfo? {
        let edid = displays.filter { $0.key.vendor == key.vendor && $0.key.model == key.model && $0.key.serial == key.serial }
        if edid.count == 1 { return edid[0] }
        if let byUUID = (edid.isEmpty ? displays : edid).first(where: { !key.uuid.isEmpty && $0.key.uuid == key.uuid }) { return byUUID }
        return edid.first
    }

    func display(id: CGDirectDisplayID) -> DisplayInfo? { displays.first { $0.id == id } }

    /// Geometry for a binding, plus the y line below which new contacts are rejected (bezel rejection).
    func geometry(for binding: DisplayBinding, bottomRejectMM: Double) -> (DisplayGeometry, Double, DisplayInfo)? {
        guard let d = resolve(binding.display) else { return nil }
        let g = DisplayGeometry(originX: d.bounds.minX, originY: d.bounds.minY, width: d.bounds.width,
                                height: d.bounds.height, rotation: d.rotation, calibration: binding.calibration)
        var heightMM = d.rotation == 90 || d.rotation == 270 ? d.sizeMM.width : d.sizeMM.height
        if heightMM <= 0 { heightMM = d.bounds.height / 3.8 } // ~96 dpi fallback
        let rejectPoints = bottomRejectMM > 0 ? bottomRejectMM * d.bounds.height / heightMM : 0
        let rejectY = rejectPoints > 0 ? d.bounds.maxY - rejectPoints : Double.infinity
        return (g, rejectY, d)
    }

    /// First-connect guess (spec §7.2.1): a display whose EDID manufacturer or name matches the
    /// touch controller's strings; otherwise the only external display. nil = ask the user.
    func guess(manufacturer: String, product: String) -> DisplayInfo? {
        let text = (manufacturer + " " + product).lowercased()
        let external = displays.filter { !$0.isBuiltin }
        let byName = external.filter { d in
            let words = d.name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).filter { $0.count >= 3 }
            return text.contains(d.pnpID.lowercased() + " ") || words.contains { text.contains($0) }
        }
        if byName.count == 1 { return byName[0] }
        if external.count == 1 { return external[0] }
        return nil
    }
}
