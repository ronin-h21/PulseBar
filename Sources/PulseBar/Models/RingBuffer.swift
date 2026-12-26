import Foundation

/// Fixed-capacity value-type circular buffer with zero heap reallocations and zero O(n) element shifts.
/// Conforms to `RandomAccessCollection` so SwiftUI `Canvas` sparklines iterate directly in chronological order.
struct RingBuffer<Element>: RandomAccessCollection {
    typealias Index = Int

    private var storage: ContiguousArray<Element?>
    let capacity: Int
    private var head: Int = 0
    private(set) var count: Int = 0

    init(capacity: Int) {
        let cap = Swift.max(1, capacity)
        self.capacity = cap
        self.storage = ContiguousArray<Element?>(repeating: nil, count: cap)
    }

    init<S: Sequence>(capacity: Int, initialValues: S) where S.Element == Element {
        self.init(capacity: capacity)
        for value in initialValues {
            append(value)
        }
    }

    var startIndex: Int { 0 }
    var endIndex: Int { count }

    func index(after i: Int) -> Int { i + 1 }
    func index(before i: Int) -> Int { i - 1 }

    subscript(position: Int) -> Element {
        precondition(position >= 0 && position < count, "RingBuffer index out of range")
        let idx = (head + position) % capacity
        return storage[idx]!
    }

    /// Appends a value in O(1) time without reallocating backing storage or shifting elements.
    /// Overwrites the oldest slot once `count == capacity`.
    mutating func append(_ element: Element) {
        if count < capacity {
            let tail = (head + count) % capacity
            storage[tail] = element
            count += 1
        } else {
            storage[head] = element
            head = (head + 1) % capacity
        }
    }

    /// Resets logical contents while preserving the fixed-capacity backing buffer.
    mutating func removeAll(keepingCapacity: Bool = true) {
        for i in 0..<capacity {
            storage[i] = nil
        }
        head = 0
        count = 0
    }
}

extension RingBuffer: Equatable where Element: Equatable {
    static func == (lhs: RingBuffer<Element>, rhs: RingBuffer<Element>) -> Bool {
        guard lhs.capacity == rhs.capacity, lhs.count == rhs.count else { return false }
        for i in 0..<lhs.count {
            if lhs[i] != rhs[i] { return false }
        }
        return true
    }
}

extension RingBuffer: Sendable where Element: Sendable {}
