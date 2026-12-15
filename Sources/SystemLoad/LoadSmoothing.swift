// The load indicator's arithmetic, part one: smoothing a measure over time, and keeping its last minute.
//
// Nothing here reads a clock or the system: time comes in with every value, as seconds of a clock that only
// goes forward. The same code is meant for every platform's window; what reads the system is LoadSampler*.swift.
import Foundation

/// An exponential moving average over irregular steps: `shown += (sample − shown) × (1 − exp(−dt/τ))`.
/// The first sample is taken as it is (a measure does not climb from nothing when the app starts).
public struct ExponentialSmoother: Equatable, Sendable {
    /// τ, in seconds: after this long, about 63% of a step has been followed.
    public let timeConstant: Double
    public private(set) var value: Double?

    public init(timeConstant: Double) {
        self.timeConstant = max(timeConstant, 0)
    }

    /// How much of the way from the shown value to a new sample is gone in `elapsed` seconds.
    public static func share(elapsed: Double, timeConstant: Double) -> Double {
        guard elapsed > 0, elapsed.isFinite else { return 0 }
        guard timeConstant > 0 else { return 1 }
        return 1 - exp(-elapsed / timeConstant)
    }

    /// Takes a sample that was measured `elapsed` seconds after the one before, and returns what is shown now.
    /// A sample that is not a number changes nothing.
    @discardableResult
    public mutating func update(_ sample: Double, elapsed: Double) -> Double {
        guard sample.isFinite else { return value ?? 0 }
        guard let shown = value else {
            value = sample
            return sample
        }
        let next = shown + (sample - shown) * Self.share(elapsed: elapsed, timeConstant: timeConstant)
        value = next
        return next
    }

    /// Forgets what was shown: the next sample is taken as it is.
    public mutating func reset() { value = nil }
}

/// The last `capacity` values of a series, oldest first. Adding to a full ring drops the oldest.
public struct HistoryRing<Element> {
    public let capacity: Int
    private var storage: [Element] = []
    /// Where the oldest value is, once the ring is full.
    private var start = 0

    public init(capacity: Int) {
        self.capacity = max(capacity, 1)
        storage.reserveCapacity(self.capacity)
    }

    public var count: Int { storage.count }
    public var isEmpty: Bool { storage.isEmpty }
    public var last: Element? { storage.isEmpty ? nil : self[storage.count - 1] }

    public mutating func append(_ element: Element) {
        if storage.count < capacity {
            storage.append(element)
        } else {
            storage[start] = element
            start = (start + 1) % capacity
        }
    }

    /// The value at `index`, counted from the oldest (0) to the newest (`count − 1`).
    public subscript(index: Int) -> Element {
        precondition(index >= 0 && index < storage.count, "HistoryRing: index out of range")
        return storage[(start + index) % storage.count]
    }

    /// Oldest first.
    public var elements: [Element] {
        storage.count < capacity ? storage : Array(storage[start...] + storage[..<start])
    }

    public mutating func removeAll() {
        storage.removeAll(keepingCapacity: true)
        start = 0
    }
}

extension HistoryRing: Sendable where Element: Sendable {}
