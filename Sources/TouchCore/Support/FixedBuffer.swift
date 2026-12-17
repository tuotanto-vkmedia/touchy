/// A fixed-capacity buffer allocated once and reused forever.
///
/// The hot path (decode → assemble → gesture) never grows an `Array`; it writes into
/// these buffers, which never reallocate. Appending past capacity is dropped and
/// reported by the return value, so a misbehaving device can't trigger an allocation.
public final class FixedBuffer<Element> {
    public let capacity: Int
    public private(set) var count: Int = 0
    @usableFromInline let base: UnsafeMutablePointer<Element>

    public init(capacity: Int, filler: Element) {
        precondition(capacity > 0)
        self.capacity = capacity
        base = .allocate(capacity: capacity)
        base.initialize(repeating: filler, count: capacity)
    }

    deinit {
        base.deinitialize(count: capacity)
        base.deallocate()
    }

    @inline(__always) public var isEmpty: Bool { count == 0 }

    @inline(__always) public func removeAll() { count = 0 }

    @discardableResult @inline(__always)
    public func append(_ element: Element) -> Bool {
        guard count < capacity else { return false }
        base[count] = element
        count += 1
        return true
    }

    /// Removes the element at `index` by moving the last element into its place (O(1), unordered).
    @inline(__always) public func swapRemove(at index: Int) {
        precondition(index >= 0 && index < count)
        count -= 1
        if index != count { base[index] = base[count] }
    }

    /// Removes the element at `index`, keeping order (O(n)).
    public func remove(at index: Int) {
        precondition(index >= 0 && index < count)
        var i = index
        while i < count - 1 { base[i] = base[i + 1]; i += 1 }
        count -= 1
    }

    @inline(__always) public subscript(index: Int) -> Element {
        get { base[index] }
        set { base[index] = newValue }
    }

    /// Copies into an `Array`. Allocates — for tests, tools and diagnostics only.
    public func toArray() -> [Element] {
        var out: [Element] = []
        out.reserveCapacity(count)
        for i in 0..<count { out.append(base[i]) }
        return out
    }
}
