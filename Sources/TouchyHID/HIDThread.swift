import Foundation
import Darwin

/// A dedicated thread running its own CFRunLoop, promoted to Mach real-time
/// (time-constraint) scheduling sized for a 1 kHz period. HID callbacks and all
/// touch processing happen here — never on the main thread.
public final class HIDThread {
    public private(set) var runLoop: CFRunLoop!
    public private(set) var isRealtime = false
    private var thread: Thread!
    private let ready = DispatchSemaphore(value: 0)
    private var stopRequested = false

    public init(name: String) {
        thread = Thread { [unowned self] in self.main() }
        thread.name = name
        thread.qualityOfService = .userInteractive
        thread.stackSize = 1 << 20
        thread.start()
        ready.wait()
    }

    private func main() {
        runLoop = CFRunLoopGetCurrent()
        isRealtime = Self.promoteToRealtime()
        // A source with no events keeps the run loop alive between devices.
        var ctx = CFRunLoopSourceContext()
        let keepAlive = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &ctx)
        CFRunLoopAddSource(runLoop, keepAlive, .commonModes)
        ready.signal()
        while !stopRequested {
            _ = CFRunLoopRunInMode(.defaultMode, 1e10, false)
        }
    }

    /// Runs `block` on the HID thread (asynchronously).
    public func perform(_ block: @escaping () -> Void) {
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue, block)
        CFRunLoopWakeUp(runLoop)
    }

    /// Runs `block` on the HID thread and waits for it (never call from the HID thread).
    public func performAndWait(timeout: Double = 2, _ block: @escaping () -> Void) {
        if Thread.current == thread { block(); return }
        let done = DispatchSemaphore(value: 0)
        perform { block(); done.signal() }
        _ = done.wait(timeout: .now() + timeout)
    }

    public var isCurrent: Bool { Thread.current == thread }

    public func stop() {
        perform { [weak self] in
            self?.stopRequested = true
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
    }

    /// THREAD_TIME_CONSTRAINT_POLICY: period 1 ms, up to 0.25 ms computation, 1 ms constraint.
    static func promoteToRealtime() -> Bool {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        func abs(_ ns: Double) -> UInt32 { UInt32(ns * Double(tb.denom) / Double(tb.numer)) }
        var policy = thread_time_constraint_policy_data_t(
            period: abs(1_000_000), computation: abs(250_000), constraint: abs(1_000_000), preemptible: 1)
        let count = mach_msg_type_number_t(MemoryLayout<thread_time_constraint_policy_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &policy) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_policy_set(pthread_mach_thread_np(pthread_self()),
                                  thread_policy_flavor_t(THREAD_TIME_CONSTRAINT_POLICY), $0, count)
            }
        }
        return result == KERN_SUCCESS
    }
}

/// mach_absolute_time ↔ nanoseconds.
public enum HostClock {
    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        return (UInt64(tb.numer), UInt64(tb.denom))
    }()
    @inline(__always) public static func nanos(_ machTime: UInt64) -> UInt64 {
        let tb = timebase
        return tb.numer == tb.denom ? machTime : machTime / tb.denom * tb.numer + (machTime % tb.denom) * tb.numer / tb.denom
    }
    @inline(__always) public static func now() -> UInt64 { nanos(mach_absolute_time()) }
}
