import Foundation

/// Hardware presses and touch swipes have different travel distances on a Siri Remote.
public enum TVRemotePolicy {
    public static let rates: [Float] = [2, 2.5, 3, 3.5, 4]

    public struct Boost: Equatable, Sendable {
        public private(set) var rate: Float
        private var ascending = true
        public init(start: Float) { rate = TVRemotePolicy.rates.contains(start) ? start : 2 }
        public mutating func advance() {
            if rate >= 4 { ascending = false }
            if rate <= 2 { ascending = true }
            rate += ascending ? 0.5 : -0.5
        }
    }

    public static func step(duration: Double, seconds: Int, swipe: Bool, repeats: Int, sensitivity: Double) -> Double {
        if swipe { return max(1, duration * 0.02 * sensitivity) }
        return Double(seconds) * (repeats >= 8 ? 6 : repeats >= 3 ? 3 : 1)
    }

    public static func ranges(count: Int) -> [Range<Int>] {
        stride(from: 0, to: count, by: 50).map { $0..<min(count, $0 + 50) }
    }
}
