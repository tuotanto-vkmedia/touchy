import AppKit
import SwiftUI
import TouchCore

func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
    NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID }
}

/// CG global (top-left origin, y down) → Cocoa global (bottom-left origin of the main screen).
func cocoaPoint(fromCG p: CGPoint) -> CGPoint {
    let mainHeight = NSScreen.screens.first?.frame.height ?? 0
    return CGPoint(x: p.x, y: mainHeight - p.y)
}

final class OverlayWindow: NSWindow {
    init(screen: NSScreen, interactive: Bool) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = !interactive
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        setFrame(screen.frame, display: true)
    }
    override var canBecomeKey: Bool { true }
    var onEscape: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { onEscape?() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onEscape?() } else { super.keyDown(with: event) }
    }
}

// MARK: - Identify displays

final class IdentifyScreenModel: ObservableObject {
    @Published var state: State = .waiting
    @Published var number = 1
    @Published var total = 1
    @Published var deviceName = ""
    enum State { case waiting, highlighted, bound }
}

struct IdentifyScreenView: View {
    @ObservedObject var model: IdentifyScreenModel
    var cancel: () -> Void
    var body: some View {
        ZStack {
            Color.black.opacity(model.state == .highlighted ? 0.55 : 0.75)
            VStack(spacing: 22) {
                switch model.state {
                case .highlighted:
                    Image(systemName: "hand.point.up.left.fill").font(.system(size: 96))
                    Text("Touch this screen").font(.system(size: 54, weight: .bold))
                    Text("If this is your touch monitor, touch anywhere on it now.").font(.title2)
                case .waiting:
                    Image(systemName: "hourglass").font(.system(size: 64))
                    Text("Don't touch yet").font(.system(size: 40, weight: .semibold))
                    Text("Wait until this screen says “Touch this screen”.").font(.title3)
                case .bound:
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 96)).foregroundStyle(.green)
                    Text("Bound to \(model.deviceName)").font(.system(size: 40, weight: .semibold))
                }
                Text("Screen \(model.number) of \(model.total)").font(.headline).opacity(0.7)
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction).padding(.top, 20)
            }
            .foregroundStyle(.white)
            .padding(60)
            .overlay(RoundedRectangle(cornerRadius: 24).stroke(model.state == .highlighted ? Color.accentColor : .clear, lineWidth: 12).padding(8))
        }
        .ignoresSafeArea()
    }
}

/// Highlights displays one at a time; the device that touches while a display is
/// highlighted gets bound to it (sequential = unambiguous, spec §7.2.2).
final class IdentifyController {
    private var windows: [(DisplayInfo, OverlayWindow, IdentifyScreenModel)] = []
    private var current = 0
    private var timer: Timer?
    private var waiting: [UInt32: String] = [:]
    var onBind: ((UInt32, DisplayInfo) -> Void)?
    var onFinish: (() -> Void)?
    var isActive: Bool { !windows.isEmpty }

    /// `devices`: serial → name of the devices to identify.
    func start(displays: [DisplayInfo], devices: [UInt32: String]) {
        finish(notify: false)
        waiting = devices
        let ordered = displays.sorted { ($0.isBuiltin ? 1 : 0, $0.bounds.minX) < ($1.isBuiltin ? 1 : 0, $1.bounds.minX) }
        for (i, d) in ordered.enumerated() {
            guard let s = screen(for: d.id) else { continue }
            let model = IdentifyScreenModel()
            model.number = i + 1
            model.total = ordered.count
            let w = OverlayWindow(screen: s, interactive: true)
            w.contentView = NSHostingView(rootView: IdentifyScreenView(model: model) { [weak self] in self?.finish() })
            w.onEscape = { [weak self] in self?.finish() }
            w.orderFrontRegardless()
            windows.append((d, w, model))
        }
        guard !windows.isEmpty else { finish(); return }
        windows.first?.1.makeKey()
        NSApp.activate(ignoringOtherApps: true)
        highlight(0)
        timer = Timer.scheduledTimer(withTimeInterval: 3.5, repeats: true) { [weak self] _ in
            guard let self, self.windows.count > 1 else { return }
            self.highlight((self.current + 1) % self.windows.count)
        }
    }

    private func highlight(_ i: Int) {
        current = i
        for (j, entry) in windows.enumerated() where entry.2.state != .bound {
            entry.2.state = j == i ? .highlighted : .waiting
        }
    }

    func touchDown(device: UInt32) {
        guard isActive, let name = waiting[device], windows.indices.contains(current) else { return }
        let (display, _, model) = windows[current]
        guard model.state == .highlighted else { return }
        waiting[device] = nil
        model.deviceName = name
        model.state = .bound
        onBind?(device, display)
        if waiting.isEmpty {
            timer?.invalidate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.finish() }
        }
    }

    func finish(notify: Bool = true) {
        timer?.invalidate()
        timer = nil
        for (_, w, _) in windows { w.orderOut(nil) }
        windows.removeAll()
        if notify { onFinish?() }
    }
}

// MARK: - Calibration

final class CalibrationModel: ObservableObject {
    @Published var target = CGPoint(x: 0.1, y: 0.1)
    @Published var step = 0
    @Published var message = "Touch the centre of the crosshair"
}

struct CalibrationView: View {
    @ObservedObject var model: CalibrationModel
    var cancel: () -> Void
    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.opacity(0.8)
                VStack(spacing: 12) {
                    Text("Calibration — point \(min(model.step + 1, 4)) of 4").font(.largeTitle.bold())
                    Text(model.message).font(.title3)
                    Button("Cancel", action: cancel).keyboardShortcut(.cancelAction).padding(.top, 12)
                }
                .foregroundStyle(.white)
                Crosshair()
                    .stroke(Color.red, lineWidth: 2)
                    .frame(width: 60, height: 60)
                    .position(x: model.target.x * geo.size.width, y: model.target.y * geo.size.height)
            }
        }
        .ignoresSafeArea()
    }
}

struct Crosshair: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.minY)); p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
        p.move(to: CGPoint(x: r.minX, y: r.midY)); p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
        p.addEllipse(in: r.insetBy(dx: r.width * 0.3, dy: r.height * 0.3))
        return p
    }
}

/// 4-point calibration: least-squares affine from raw panel coordinates to the crosshairs.
final class CalibrationController {
    private static let targets: [CGPoint] = [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.9, y: 0.1),
                                             CGPoint(x: 0.9, y: 0.9), CGPoint(x: 0.1, y: 0.9)]
    private var window: OverlayWindow?
    private let model = CalibrationModel()
    private var raw: [(Double, Double)] = []
    private var device: UInt32 = 0
    private var display: DisplayInfo?
    var onDone: ((Affine2D?) -> Void)?
    var isActive: Bool { window != nil }

    func start(device: UInt32, display: DisplayInfo) {
        guard let s = screen(for: display.id) else { onDone?(nil); return }
        self.device = device
        self.display = display
        raw = []
        model.step = 0
        model.target = Self.targets[0]
        let w = OverlayWindow(screen: s, interactive: true)
        w.contentView = NSHostingView(rootView: CalibrationView(model: model) { [weak self] in self?.finish(nil) })
        w.onEscape = { [weak self] in self?.finish(nil) }
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window = w
    }

    func touchDown(device d: UInt32, nx: Double, ny: Double) {
        guard isActive, d == device, let display else { return }
        raw.append((nx, ny))
        model.step = raw.count
        if raw.count < Self.targets.count {
            model.target = Self.targets[raw.count]
            return
        }
        let target = Self.targets.map { DisplayGeometry.unrotate($0.x, $0.y, by: display.rotation) }
        if let affine = CalibrationSolver.solve(raw: raw, target: target) {
            finish(affine)
        } else {
            raw = []
            model.step = 0
            model.target = Self.targets[0]
            model.message = "Those touches didn't line up — let's try again, carefully on each crosshair."
        }
    }

    private func finish(_ result: Affine2D?) {
        window?.orderOut(nil)
        window = nil
        onDone?(result)
    }
}

// MARK: - Touch visualizer

final class TouchDotsView: NSView {
    var dots: [CGPoint] = [] { didSet { needsDisplay = true } }
    override var isFlipped: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        for p in dots {
            let r = NSRect(x: p.x - 22, y: p.y - 22, width: 44, height: 44)
            NSColor.white.withAlphaComponent(0.35).setFill()
            NSBezierPath(ovalIn: r).fill()
            NSColor.black.withAlphaComponent(0.35).setStroke()
            let path = NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1))
            path.lineWidth = 2
            path.stroke()
        }
    }
}

/// iOS-style touch indicators: click-through, non-activating panels above everything.
final class VisualizerController {
    private var panels: [(NSScreen, NSPanel, TouchDotsView)] = []

    func show() {
        hide()
        for s in NSScreen.screens {
            let p = NSPanel(contentRect: s.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.level = .screenSaver
            p.isOpaque = false
            p.backgroundColor = .clear
            p.ignoresMouseEvents = true
            p.hasShadow = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.setFrame(s.frame, display: false)
            let v = TouchDotsView(frame: NSRect(origin: .zero, size: s.frame.size))
            p.contentView = v
            p.orderFrontRegardless()
            panels.append((s, p, v))
        }
    }

    func hide() {
        for (_, p, _) in panels { p.orderOut(nil) }
        panels.removeAll()
    }

    var isVisible: Bool { !panels.isEmpty }

    func update(_ touches: [LiveTouch]) {
        guard isVisible else { return }
        let pts = touches.map { cocoaPoint(fromCG: CGPoint(x: $0.x, y: $0.y)) }
        for (s, _, v) in panels {
            v.dots = pts.filter { s.frame.contains($0) }.map { CGPoint(x: $0.x - s.frame.minX, y: $0.y - s.frame.minY) }
        }
    }
}
