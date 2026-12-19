import Foundation

public struct PreferenceCandidate: Hashable, Sendable {
    public let key: String
    public let vector: PlanVector

    public init(key: String, vector: PlanVector) {
        self.key = key
        self.vector = vector
    }
}

public enum PreferenceError: Error {
    case unsupportedProfile, invalidObservation
}

/// A finite Bradley–Terry model. Its features are always scaled by the same
/// physical units, even if the current result set spans only part of an axis.
public struct PreferencePosterior: Sendable {
    private let hypotheses: [[Double]]
    private let scales: [Double]
    private let beta: Double
    private var logMass: [Double]
    public private(set) var mass: [Double]
    public private(set) var mean: [Double]

    public init(axes: [PlanAxis], pinCount: Int = 0) throws {
        guard PlanAxis.allCases.filter(axes.contains) == axes,
              !axes.contains(.threats) || (1...6).contains(pinCount) else {
            throw PreferenceError.unsupportedProfile
        }
        try self.init(scales: axes.map { $0.scale(pinCount: pinCount) }, denominator: 10, beta: 4)
    }

    init(scales: [Double], denominator: Int, beta: Double) throws {
        guard (2...5).contains(scales.count), scales.allSatisfy({ $0.isFinite && $0 > 0 }),
              (scales.count...10).contains(denominator), beta.isFinite, beta > 0 else {
            throw PreferenceError.unsupportedProfile
        }
        self.scales = scales
        self.beta = beta
        var grid = [[Double]]()
        func append(_ prefix: [Double], remaining: Int) {
            let tail = scales.count - prefix.count - 1
            if tail == 0 {
                grid.append(prefix + [Double(remaining) / Double(denominator)])
                return
            }
            for value in (1...(remaining - tail)).reversed() {
                append(prefix + [Double(value) / Double(denominator)], remaining: remaining - value)
            }
        }
        append([], remaining: denominator)
        hypotheses = grid
        mass = Array(repeating: 1 / Double(grid.count), count: grid.count)
        logMass = Array(repeating: -log(Double(grid.count)), count: grid.count)
        mean = Array(repeating: 1 / Double(scales.count), count: scales.count)
    }

    public func difference(_ a: PlanVector, over b: PlanVector) throws -> [Double] {
        guard supports(a), supports(b) else { throw PreferenceError.invalidObservation }
        return scales.indices.map { (Double(a.values[$0]) - Double(b.values[$0])) / scales[$0] }
    }

    func supports(_ vector: PlanVector) -> Bool { vector.values.count == scales.count }

    public mutating func observe(winner: PlanVector, loser: PlanVector) throws {
        try observe(delta: difference(winner, over: loser))
    }

    /// Replaying an event uses its original scaled delta. Logs remain finite
    /// even when contradictory evidence reverses a very unlikely hypothesis.
    public mutating func observe(delta: [Double]) throws {
        guard delta.count == scales.count, delta.allSatisfy(\.isFinite), delta.contains(where: { $0 != 0 }) else {
            throw PreferenceError.invalidObservation
        }
        let updated = hypotheses.indices.map { i in
            let logit = beta * dot(hypotheses[i], delta)
            return logit.isFinite ? logMass[i] + min(0, logit) - log1p(exp(-abs(logit))) : Double.nan
        }
        guard updated.allSatisfy(\.isFinite), let high = updated.max() else { throw PreferenceError.invalidObservation }
        let offset = log(updated.reduce(0) { $0 + exp($1 - high) })
        let logs = updated.map { ($0 - high) - offset }
        guard logs.allSatisfy(\.isFinite) else { throw PreferenceError.invalidObservation }
        let probabilities = logs.map { exp($0) }
        var weights = [Double](repeating: 0, count: scales.count)
        for i in hypotheses.indices {
            for axis in scales.indices { weights[axis] += probabilities[i] * hypotheses[i][axis] }
        }
        logMass = logs
        mass = probabilities
        mean = weights
    }

    private func dot(_ weights: [Double], _ delta: [Double]) -> Double {
        var result = 0.0
        for i in scales.indices { result += weights[i] * delta[i] }
        return result
    }

    func probabilities(for delta: [Double]) -> [Double] {
        guard delta.count == scales.count else { return [] }
        return hypotheses.map { weights in
            let logit = beta * dot(weights, delta)
            let bounded = exp(-abs(logit))
            return (logit < 0 ? bounded : 1) / (1 + bounded)
        }
    }

    public func score(_ a: PlanVector, against b: PlanVector) throws -> (probability: Double, gain: Double) {
        let delta = try difference(a, over: b)
        func entropy(_ t: Double) -> Double {
            guard t > 0, t < 1 else { return 0 }
            return -t * log2(t) - (1 - t) * log2(1 - t)
        }
        var predictive = 0.0, conditional = 0.0
        for (i, probability) in probabilities(for: delta).enumerated() {
            predictive += mass[i] * probability
            conditional += mass[i] * entropy(probability)
        }
        let probability = max(0, min(1, predictive))
        return (probability, max(0, entropy(probability) - conditional))
    }

    public func contributions(_ a: PlanVector, over b: PlanVector) throws -> [Double] {
        let delta = try difference(a, over: b)
        return scales.indices.map { mean[$0] * delta[$0] }
    }

    /// Only compare rounded keys, never epsilon-sort a floating point domain.
    static func comparisonKey(_ value: Double) -> Double { (value * 1e12).rounded() }

    private func utilityKey(_ candidate: PreferenceCandidate) -> Double {
        let scaled = scales.indices.map { Double(candidate.vector.values[$0]) / scales[$0] }
        return Self.comparisonKey(dot(mean, scaled))
    }

    public func ranked(_ options: [PreferenceCandidate]) -> [PreferenceCandidate] {
        guard options.allSatisfy({ supports($0.vector) }) else { return [] }
        return options.map { ($0, utilityKey($0)) }.sorted { left, right in
            if left.1 != right.1 { return left.1 > right.1 }
            if left.0.vector != right.0.vector { return left.0.vector < right.0.vector }
            return left.0.key < right.0.key
        }.map(\.0)
    }

    public func leaders(_ options: [PreferenceCandidate]) -> [PreferenceCandidate] {
        let order = ranked(options)
        guard let first = order.first else { return [] }
        let best = utilityKey(first)
        return Array(order.prefix { utilityKey($0) == best })
    }
}
