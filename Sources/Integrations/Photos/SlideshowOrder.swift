import Foundation

/// The order a slideshow walks its assets in.
///
/// Worth pulling out of the view for the seam between passes: a plain `shuffled()` per pass
/// will sooner or later end one pass and open the next on the same photo, which on a wall
/// display reads as the slideshow having frozen rather than as chance. Avoiding that is a
/// two-line rule with an edge case at each end, which is exactly the kind of thing to test
/// rather than watch a kitchen for twenty minutes to catch.
public enum SlideshowOrder {
    /// Indices `0..<count`, shuffled, never opening on `avoidingFirst`.
    ///
    /// `avoidingFirst` is the index the previous pass ended on. With fewer than two assets
    /// there is nothing to avoid — repeating the only photo is the correct behavior, not a
    /// collision — so the constraint is dropped rather than looped over forever.
    public static func shuffled(count: Int,
                                avoidingFirst: Int?,
                                using generator: inout some RandomNumberGenerator) -> [Int] {
        guard count > 0 else { return [] }
        var order = Array(0..<count).shuffled(using: &generator)

        if count > 1, let avoid = avoidingFirst, order.first == avoid {
            // Swap the clash with another slot rather than reshuffling: one swap is enough,
            // cannot fail, and keeps the rest of the shuffle as drawn.
            let destination = Int.random(in: 1..<count, using: &generator)
            order.swapAt(0, destination)
        }
        return order
    }

    /// Convenience for callers with no generator of their own to seed.
    public static func shuffled(count: Int, avoidingFirst: Int?) -> [Int] {
        var generator = SystemRandomNumberGenerator()
        return shuffled(count: count, avoidingFirst: avoidingFirst, using: &generator)
    }

    /// How far apart the ends of the slider pull. At full bias the newest item is about
    /// fifty times likelier than the oldest to land early in a pass — decisive, while
    /// still letting an old photo through rather than burying it forever.
    public static let biasStrength: Double = 4

    /// A shuffle that leans towards the newer or the older end of the album.
    ///
    /// `bias` runs -1 (favor the oldest) through 0 (an even shuffle) to +1 (favor the
    /// newest). Index 0 is taken to be the newest item, matching the order the Photos
    /// integration publishes.
    ///
    /// This biases *position within a pass*, not frequency, and that is the deliberate
    /// part: every item still appears exactly once before any repeats, so favoring recent
    /// photos never means older ones stop being shown. On a board whose pass runs for
    /// hours, "earlier in the pass" is what anyone standing in the kitchen actually
    /// experiences as "shown more".
    ///
    /// Weighting is by an item's rank rather than its date. A library where nine tenths of
    /// the photos were taken in one year would give date-based weights a near-useless
    /// spread; rank spreads evenly however the dates clump.
    ///
    /// The draw is the exponential-race form of Efraimidis-Spirakis weighted sampling
    /// without replacement: give each item a score of `-ln(U)/weight` and sort ascending.
    /// A heavier item tends to a smaller score, so it tends to come first, and the result
    /// is still a permutation.
    public static func shuffled(count: Int,
                                bias: Double,
                                avoidingFirst: Int?,
                                using generator: inout some RandomNumberGenerator) -> [Int] {
        guard count > 0 else { return [] }
        let lean = min(max(bias, -1), 1)
        guard count > 1, lean != 0 else {
            return shuffled(count: count, avoidingFirst: avoidingFirst, using: &generator)
        }

        var scored: [(index: Int, score: Double)] = []
        scored.reserveCapacity(count)
        for index in 0..<count {
            // 1 for the newest item, 0 for the oldest.
            let recency = 1 - Double(index) / Double(count - 1)
            let weight = exp(biasStrength * lean * (recency - 0.5))
            // Guarded away from 0 so the logarithm stays finite.
            let uniform = Double.random(in: 1e-12..<1, using: &generator)
            scored.append((index, -log(uniform) / weight))
        }
        var order = scored.sorted { $0.score < $1.score }.map(\.index)

        if let avoid = avoidingFirst, order.first == avoid {
            let destination = Int.random(in: 1..<count, using: &generator)
            order.swapAt(0, destination)
        }
        return order
    }

    /// Convenience for callers with no generator of their own to seed.
    public static func shuffled(count: Int, bias: Double, avoidingFirst: Int?) -> [Int] {
        var generator = SystemRandomNumberGenerator()
        return shuffled(count: count, bias: bias, avoidingFirst: avoidingFirst, using: &generator)
    }

    /// Straight 0..<count, for when shuffle is off.
    public static func sequential(count: Int) -> [Int] {
        count > 0 ? Array(0..<count) : []
    }
}
