import Foundation

/// Canonical unordered pair. It does not depend on left/right presentation.
public struct PreferencePair: Hashable, Sendable {
    public let a: PreferenceCandidate
    public let b: PreferenceCandidate

    public init(_ first: PreferenceCandidate, _ second: PreferenceCandidate) {
        (a, b) = first.vector < second.vector ? (first, second) : (second, first)
    }
}

public struct PreferenceQuestion: Identifiable, Sendable, Equatable {
    public let id = UUID()
    public let pair: PreferencePair
    public let probability: Double
    public let gain: Double
    public let pairCount: Int
    public var a: PreferenceCandidate { pair.a }
    public var b: PreferenceCandidate { pair.b }
}

public enum QuestionSelector {
    public static func best(in options: [PreferenceCandidate], posterior: PreferencePosterior,
                            excluding seen: Set<PreferencePair> = []) -> PreferenceQuestion? {
        let choices = shortlist(options, posterior: posterior)
        var bestKey = -1.0, pairCount = 0
        var result: (PreferencePair, Double, Double)?
        // Ascending signed vectors make the first maximizer the tie winner.
        for i in choices.indices {
            for j in choices.indices.dropFirst(i + 1) {
                let pair = PreferencePair(choices[i], choices[j])
                guard !seen.contains(pair),
                      let score = try? posterior.score(pair.a.vector, against: pair.b.vector) else { continue }
                pairCount += 1
                let key = PreferencePosterior.comparisonKey(score.gain)
                if key > bestKey {
                    bestKey = key
                    result = (pair, score.probability, score.gain)
                }
            }
        }
        guard let (pair, probability, gain) = result, gain >= 0.01 else { return nil }
        return PreferenceQuestion(pair: pair, probability: probability, gain: gain, pairCount: pairCount)
    }

    /// Bound only the number of questions. The full ranked frontier and all
    /// its equivalent builds remain available for direct comparison.
    static func shortlist(_ options: [PreferenceCandidate], posterior: PreferencePosterior) -> [PreferenceCandidate] {
        var representative = [PlanVector: PreferenceCandidate]()
        for option in options {
            guard posterior.supports(option.vector) else { return [] }
            if let prior = representative[option.vector], prior.key <= option.key { continue }
            representative[option.vector] = option
        }
        let sorted = representative.values.sorted { $0.vector < $1.vector }
        guard sorted.count > 24, let leader = posterior.ranked(sorted).first else { return sorted }
        var selected = Set<PreferenceCandidate>()
        var distances = [Double](repeating: .infinity, count: sorted.count)
        func include(_ candidate: PreferenceCandidate) {
            guard selected.insert(candidate).inserted else { return }
            for i in sorted.indices {
                let other = sorted[i]
                if selected.contains(other) {
                    distances[i] = -.infinity
                } else if let delta = try? posterior.difference(candidate.vector, over: other.vector) {
                    distances[i] = min(distances[i], delta.reduce(0) { $0 + $1 * $1 })
                }
            }
        }
        include(leader)
        for axis in leader.vector.values.indices {
            if let best = sorted.max(by: { $0.vector.values[axis] < $1.vector.values[axis] }) {
                include(best)
            }
        }
        while selected.count < 24, let index = sorted.indices.max(by: { distances[$0] < distances[$1] }) {
            include(sorted[index])
        }
        return sorted.filter(selected.contains)
    }
}
