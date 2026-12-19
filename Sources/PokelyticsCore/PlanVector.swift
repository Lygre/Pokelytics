import Foundation

/// Axis declaration order defines the column order in v1 preference profiles.
/// The adaptive frontier always maximizes signed integers, never the scaled values.
public enum PlanAxis: String, CaseIterable, Codable, Sendable {
    case defense, coverage, roles, speed, threats

    public func scale(pinCount: Int) -> Double {
        switch self {
        case .defense: 4
        case .coverage: 8
        case .roles: 2
        case .speed: 80
        case .threats: Double(pinCount)
        }
    }
}

public struct PlanVector: Hashable, Sendable, Comparable {
    public let values: [Int]
    public init(_ values: [Int]) { self.values = values }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.values.lexicographicallyPrecedes(rhs.values)
    }

    public func dominates(_ other: Self) -> Bool {
        guard values.count == other.values.count else { return false }
        var better = false
        for i in values.indices {
            if values[i] < other.values[i] { return false }
            if values[i] > other.values[i] { better = true }
        }
        return better
    }
}

public struct FastSpecialGoal: Equatable, Sendable {
    public var count, threshold: Int
    public var inclusive: Bool

    public init(count: Int = 1, threshold: Int, inclusive: Bool) {
        self.count = count
        self.threshold = threshold
        self.inclusive = inclusive
    }
}

/// These are conditions on the resulting roster. A required build can already
/// be on the draft. It does not need to occupy the fifth or sixth slot.
public struct AdaptiveGoals: Equatable, Sendable {
    public var completion: CompletionConstraints
    public var weaknessCaps: [PokeType: Int] = [:]
    public var requiredSpecies: Set<String> = []
    public var requiredBuilds: Set<String> = []
    public var fastSpecial: FastSpecialGoal?

    public init(completion: CompletionConstraints = .init()) {
        self.completion = completion
    }
}

public struct PlanEvidence: Equatable, Sendable {
    let defense, coverage, roles, speed, threats: Int?
    let weak: SIMD32<UInt8>

    public subscript(axis: PlanAxis) -> Int? {
        switch axis {
        case .defense: defense
        case .coverage: coverage
        case .roles: roles
        case .speed: speed
        case .threats: threats
        }
    }

    public func weaknesses(to type: PokeType) -> Int {
        Int(weak[PokeType.allCases.firstIndex(of: type)!])
    }

    public func vector(axes: [PlanAxis]) -> PlanVector? {
        let values = axes.compactMap { self[$0] }
        return !axes.isEmpty && values.count == axes.count ? PlanVector(values) : nil
    }
}
