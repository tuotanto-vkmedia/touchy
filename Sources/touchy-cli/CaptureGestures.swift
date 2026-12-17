import Foundation
import CoreGraphics

/// Records real trackpad gesture events and derives the Tier 2 profile from observation
/// (spec §9.3: never trust constants from memory). Needs a Mac trackpad and Input
/// Monitoring for the terminal.
enum CaptureGestures {
    struct Sample { var type: UInt32; var ints: [Int64]; var doubles: [Double] }

    final class Recorder {
        var samples: [Sample] = []
        var standardTypes: Set<UInt32> = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25]
    }

    static func capture(seconds: Double, prompt: String) -> [Sample] {
        let rec = Recorder()
        let mask = CGEventMask.max
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                          eventsOfInterest: mask, callback: { _, type, event, ctx in
            let rec = Unmanaged<Recorder>.fromOpaque(ctx!).takeUnretainedValue()
            let raw = type.rawValue
            if !rec.standardTypes.contains(raw) && raw < 0xFFFF_FFFE {
                var ints = [Int64](repeating: 0, count: 256)
                var doubles = [Double](repeating: 0, count: 256)
                for f in 0..<256 {
                    if let field = CGEventField(rawValue: UInt32(f)) {
                        ints[f] = event.getIntegerValueField(field)
                        doubles[f] = event.getDoubleValueField(field)
                    }
                }
                rec.samples.append(Sample(type: raw, ints: ints, doubles: doubles))
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(rec).toOpaque()) else {
            fail("Could not create an event tap. Grant Input Monitoring to your terminal app (System Settings → Privacy & Security).")
        }
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        print("\n▶ \(prompt) (\(Int(seconds)) s)…")
        for i in stride(from: 3, through: 1, by: -1) { print("  starting in \(i)"); Thread.sleep(forTimeInterval: 1) }
        print("  GO")
        CFRunLoopRunInMode(.defaultMode, seconds, false)
        CGEvent.tapEnable(tap: tap, enable: false)
        CFRunLoopRemoveSource(CFRunLoopGetCurrent(), src, .commonModes)
        print("  captured \(rec.samples.count) gesture-type events")
        return rec.samples
    }

    static func dominant<T: Hashable>(_ v: [T]) -> (T, Int)? {
        Dictionary(v.map { ($0, 1) }, uniquingKeysWith: +).max { $0.value < $1.value }.map { ($0.key, $0.value) }
    }

    static func variance(_ v: [Double]) -> Double {
        guard v.count > 1 else { return 0 }
        let m = v.reduce(0, +) / Double(v.count)
        return v.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(v.count)
    }

    static func run(out: String?) {
        print("Tier 2 gesture capture. Use a Mac trackpad (built-in or Magic Trackpad).")
        let pinch = capture(seconds: 6, prompt: "PINCH in and out repeatedly with two fingers")
        let rotate = capture(seconds: 6, prompt: "ROTATE two fingers back and forth (no pinching)")
        let smart = capture(seconds: 5, prompt: "Two-finger DOUBLE-TAP a few times (smart zoom) — optional, just wait if unsupported")

        guard let (gestureType, _) = dominant((pinch + rotate).map(\.type)) else {
            fail("No gesture events seen. Is Input Monitoring granted and did you use a trackpad?")
        }
        let p = pinch.filter { $0.type == gestureType }
        let r = rotate.filter { $0.type == gestureType }
        // Subtype field: an integer field with one dominant non-zero value per session, different between sessions.
        var subtypeField: Int? = nil, magSub: Int64 = 0, rotSub: Int64 = 0
        for f in 1..<256 {
            guard let (a, ca) = dominant(p.map { $0.ints[f] }), let (b, cb) = dominant(r.map { $0.ints[f] }),
                  a != b, a > 0, b > 0, a < 256, b < 256, ca * 3 >= p.count, cb * 3 >= r.count else { continue }
            subtypeField = f; magSub = a; rotSub = b
            break
        }
        guard let sf = subtypeField else { fail("Couldn't identify the gesture subtype field from \(p.count)/\(r.count) events.") }
        let pm = p.filter { $0.ints[sf] == magSub }
        let rm = r.filter { $0.ints[sf] == rotSub }
        func valueField(_ own: [Sample], _ other: [Sample]) -> Int? {
            var best: (field: Int, v: Double)? = nil
            for f in 1..<256 {
                let vOwn = variance(own.map { $0.doubles[f] })
                let vOther = variance(other.map { $0.doubles[f] })
                guard vOwn > 1e-6, vOther < vOwn * 0.01 else { continue }
                if best == nil || vOwn > best!.v { best = (f, vOwn) }
            }
            return best?.field
        }
        // Phase field: an integer field whose first and last values differ and that takes 3+ values.
        var phaseField: Int? = nil
        var phases: [String: Int] = [:]
        for f in 1..<256 where f != sf {
            let vals = pm.map { $0.ints[f] }
            guard Set(vals).count >= 3, Set(vals).count <= 8, let first = vals.first, let last = vals.last, first != last,
                  let (mid, _) = dominant(vals) else { continue }
            phaseField = f
            phases = ["began": Int(first), "changed": Int(mid), "ended": Int(last)]
            break
        }
        let smartSub = dominant(smart.filter { $0.type == gestureType }.map { $0.ints[sf] }.filter { $0 != magSub && $0 != rotSub && $0 > 0 })?.0

        let profile: [String: Any?] = [
            "macOS": ProcessInfo.processInfo.operatingSystemVersionString,
            "gestureEventType": Int(gestureType),
            "subtypeField": sf,
            "magnifySubtype": Int(magSub),
            "rotateSubtype": Int(rotSub),
            "smartMagnifySubtype": smartSub.map { Int($0) },
            "magnifyValueField": valueField(pm, rm),
            "rotateValueField": valueField(rm, pm),
            "phaseField": phaseField,
            "phaseValues": phases,
            "samples": p.count + r.count,
        ]
        let clean = profile.compactMapValues { $0 }
        let data = try! JSONSerialization.data(withJSONObject: clean, options: [.prettyPrinted, .sortedKeys])
        let dest = out.map { URL(fileURLWithPath: $0) } ?? {
            let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Touchy")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir.appendingPathComponent("gesture-profile.json")
        }()
        try! data.write(to: dest)
        print("\nObserved profile:\n" + String(data: data, encoding: .utf8)!)
        print("\nWritten to \(dest.path). Turn on Settings → Advanced → Native gestures and run the self-test.")
    }
}
