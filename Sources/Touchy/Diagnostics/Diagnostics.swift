import AppKit
import os
import CRing
import TouchCore

struct LiveTouch: Equatable {
    var device: UInt32
    var id: UInt32
    var x: Double
    var y: Double
}

/// Main-thread consumer of the HID thread's lock-free ring: latency stats, the
/// visualizer feed, identify/calibrate touch-downs, the session recorder and the log.
final class Diagnostics: ObservableObject {
    @Published private(set) var p50: Double = 0
    @Published private(set) var p99: Double = 0
    @Published private(set) var maxLatency: Double = 0
    @Published private(set) var logLines: [String] = []
    private(set) var liveTouches: [UInt64: LiveTouch] = [:]

    /// Identify / calibrate overlays listen here: (device serial, normalized x, normalized y).
    var onTouchDown: ((UInt32, Double, Double) -> Void)?
    var onTouchesChanged: (([LiveTouch]) -> Void)?
    /// Recording: device serial → (trace header, lines).
    private var recordings: [UInt32: (header: String, lines: [String], start: UInt64)] = [:]
    var deviceHeaders: [UInt32: TTrace] = [:]

    private let ring: OpaquePointer
    private var timer: Timer?
    private var latencies = [Double](repeating: 0, count: 2048)
    private var latencyCount = 0
    private var latencyHead = 0
    private var statsTick = 0
    private let logger = Logger(subsystem: AppIdentity.defaultBundleID, category: "touch")

    init(ring: OpaquePointer) {
        self.ring = ring
        timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.drain() }
    }

    func log(_ s: String) {
        logger.log("\(s, privacy: .public)")
        let stamp = Date().formatted(date: .omitted, time: .standard)
        logLines.append("\(stamp)  \(s)")
        if logLines.count > 1000 { logLines.removeFirst(logLines.count - 1000) }
    }

    private func drain() {
        var e = KEvent()
        var touchesChanged = false
        var n = 0
        while n < 4096 && kring_pop(ring, &e) != 0 {
            n += 1
            switch DiagKind(rawValue: e.kind) {
            case .latency:
                latencies[latencyHead] = e.a
                latencyHead = (latencyHead + 1) % latencies.count
                latencyCount = min(latencyCount + 1, latencies.count)
            case .touch:
                let key = UInt64(e.device) << 32 | UInt64(e.i0)
                let phase = ContactPhase(rawValue: UInt8(e.i1 & 0xFF)) ?? .ended
                if phase.isTouching {
                    liveTouches[key] = LiveTouch(device: e.device, id: e.i0, x: e.c, y: e.d)
                } else {
                    liveTouches[key] = nil
                }
                touchesChanged = true
            case .touchDownRaw:
                onTouchDown?(e.device, e.a, e.b)
            case .rawReport:
                record(e)
            case .partialFrame:
                break
            case .none:
                break
            }
        }
        if touchesChanged { onTouchesChanged?(Array(liveTouches.values)) }
        statsTick += 1
        if statsTick % 30 == 0 { updateStats() }
    }

    private func updateStats() {
        guard latencyCount > 0 else { return }
        let sorted = latencies.prefix(latencyCount).sorted()
        p50 = sorted[sorted.count / 2] / 1000
        p99 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.99))] / 1000
        maxLatency = (sorted.last ?? 0) / 1000
    }

    var latencySummary: String {
        latencyCount == 0 ? "no reports yet" : String(format: "p50 %.0f µs · p99 %.0f µs", p50, p99)
    }

    func clearTouches() {
        liveTouches.removeAll()
        onTouchesChanged?([])
    }

    // MARK: Recording

    func startRecording() {
        recordings.removeAll()
    }

    private func record(_ e: KEvent) {
        if recordings[e.device] == nil {
            let header = deviceHeaders[e.device]?.header ?? "TTRACE 1\nname device \(e.device)\n"
            recordings[e.device] = (header, [], e.time)
        }
        var bytes = [UInt8](repeating: 0, count: Int(e.len))
        withUnsafeBytes(of: e.bytes) { raw in
            for i in 0..<Int(e.len) { bytes[i] = raw[i] }
        }
        recordings[e.device]!.lines.append(TTrace.reportLine(time: e.time &- recordings[e.device]!.start, bytes: bytes))
    }

    /// Writes one .ttrace per device into `dir`. Returns the files written.
    @discardableResult
    func stopRecording(into dir: URL) -> [URL] {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var out: [URL] = []
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        for (serial, rec) in recordings {
            let url = dir.appendingPathComponent("session-\(stamp)-dev\(serial).ttrace")
            let text = rec.header + rec.lines.joined()
            if (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil { out.append(url) }
        }
        recordings.removeAll()
        return out
    }

    // MARK: Export

    /// Zips logs, descriptors, settings and recordings for a bug report.
    func exportBundle(statuses: [DeviceStatus], settings: AppSettings, displays: [DisplayInfo]) -> URL? {
        let fm = FileManager.default
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let work = fm.temporaryDirectory.appendingPathComponent("\(AppIdentity.name)-Diagnostics-\(stamp)")
        try? fm.createDirectory(at: work, withIntermediateDirectories: true)
        var info = "\(AppIdentity.name) \(AppIdentity.version)\nmacOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n"
        info += "Latency: \(latencySummary), max \(Int(maxLatency)) µs\nPermissions: input monitoring \(Permissions.inputMonitoring), accessibility \(Permissions.accessibility)\n\nDisplays:\n"
        for d in displays { info += "  \(d.summary) [\(d.pnpID) v\(d.key.vendor) m\(d.key.model) s\(d.key.serial)] builtin=\(d.isBuiltin)\n" }
        info += "\nDevices:\n"
        for s in statuses {
            info += "  \(s.name) [\(s.vidpid)] key=\(s.key) \(s.kind) seized=\(s.seized) bound=\(s.bound) rate=\(Int(s.reportRate)) Hz partial=\(s.partialFrames)\n"
            info += "    \(s.inputMode)\n    descriptor: \(s.descriptorHex)\n"
            info += s.layoutSummary.split(separator: "\n").map { "    " + $0 }.joined(separator: "\n") + "\n"
        }
        try? info.write(to: work.appendingPathComponent("summary.txt"), atomically: true, encoding: .utf8)
        try? logLines.joined(separator: "\n").write(to: work.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
        try? settings.exportJSON().write(to: work.appendingPathComponent("settings.json"))
        let recDir = AppIdentity.supportDirectory.appendingPathComponent("Recordings")
        if let files = try? fm.contentsOfDirectory(at: recDir, includingPropertiesForKeys: nil) {
            let dest = work.appendingPathComponent("Recordings")
            try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
            for f in files.suffix(10) { try? fm.copyItem(at: f, to: dest.appendingPathComponent(f.lastPathComponent)) }
        }
        let desktop = fm.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        let zip = desktop.appendingPathComponent(work.lastPathComponent + ".zip")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-c", "-k", "--keepParent", work.path, zip.path]
        do { try p.run(); p.waitUntilExit() } catch { return nil }
        try? fm.removeItem(at: work)
        return p.terminationStatus == 0 ? zip : nil
    }
}
