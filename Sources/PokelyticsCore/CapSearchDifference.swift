import Foundation

/// The team includes the edit revision, lock state and catalog revision. An
/// exact re-solve can use a different source request with the same inputs.
struct CatalogFinishScope: Equatable, Sendable {
    let team: Team
    let anchor: BuildAnchor?
    let profileVersion: Int
    let requiredBuilds: [String]
    let pins: [ThreatTarget]
    let evidence: RecommendationEvidence
}

public struct CapSearchExample: Sendable {
    /// Only this current row can be resolved. The old proof has no handle,
    /// report, action, index or retained reference to an earlier pool.
    public let current: PlanRow
    public let historicalSetIDs: [String]
    public let historicalVector, currentVector: PlanVector
    public let historicalWeaknesses, currentWeaknesses: Int
}

public struct CapSearchDifference: Sendable {
    public let previousEligible, currentEligible, previousEfficient, currentEfficient: Int
    public let retainedEfficient: Int
    public let type: PokeType
    public let previousLimit: Int?
    public let limit: Int
    public let axes: [PlanAxis]
    public let examples: [CapSearchExample]
    let pairs: Bool

    public var removedPairs: Int { previousEligible - currentEligible }
    public var removedEfficient: Int { previousEfficient - retainedEfficient }
    public var newlyEfficient: Int { examples.count }

    public var summary: String {
        let noun = pairs ? "pair" : "plan"
        guard removedPairs > 0 else { return "The cap removed no \(noun)s." }
        let removal = "The cap removed \(removedPairs) \(noun)\(removedPairs == 1 ? "" : "s")."
        let loss = "\(removedEfficient) of \(previousEfficient) previously efficient \(noun)\(previousEfficient == 1 ? "" : "s") dropped out."
        let gain = "\(newlyEfficient) previously eligible \(noun)\(newlyEfficient == 1 ? "" : "s") became efficient, leaving \(currentEfficient)."
        return [removal, loss, gain].joined(separator: " ")
    }
}

/// Store only the efficient rows' compact evidence. The extra memory is
/// independent of the number of dominated pairs. Nothing here is serialized.
public struct CapSearchBaseline: Sendable {
    private struct Entry: Sendable {
        let setIDs: [String]
        let vector: PlanVector
        let evidence: PlanEvidence
    }
    private let scope: CatalogFinishScope
    private let goals: AdaptiveGoals
    private let axes: [PlanAxis]
    private let eligible: Int
    private let efficient: [[String]: Entry]
    private let representatives: [Entry]

    /// Include orientation when the slots have different rules. The canonical
    /// source keys distinguish builds, including those tied on every axis.
    private static func identity(_ row: PlanRow, _ rules: CompletionConstraints) -> [String] {
        let builds = row.sources.map(\.key)
        return rules.fifth == rules.sixth ? builds.sorted() : builds
    }

    public init?(pool: AdaptivePool, frontier: ParetoFrontier) throws {
        guard let scope = pool.catalogFinish, pool.bounds == nil,
              pool.rows.isEmpty == frontier.vectors.isEmpty else { return nil }
        self.scope = scope
        goals = pool.goals
        axes = frontier.axes
        eligible = pool.rows.count
        var entries = [[String]: Entry]()
        var representatives = [Entry]()
        // Descending signed order and the group's canonical order make the
        // witness choice deterministic, as in ParetoFrontier.survivors.
        for vector in frontier.vectors.reversed() {
            guard let group = frontier.groups[vector], !group.isEmpty else { return nil }
            for (index, row) in group.enumerated() {
                try Task.checkCancellation()
                let key = Self.identity(row, pool.goals.completion)
                guard pool.contains(row), entries[key] == nil else { return nil }
                let entry = Entry(setIDs: row.incoming.map(\.id), vector: vector, evidence: row.evidence)
                entries[key] = entry
                if index == 0 { representatives.append(entry) }
            }
        }
        efficient = entries
        self.representatives = representatives
    }

    private func tighterCap(_ next: AdaptiveGoals) -> (PokeType, Int)? {
        var original = next
        original.weaknessCaps = goals.weaknessCaps
        guard original == goals else { return nil }
        let changed = PokeType.allCases.filter { goals.weaknessCaps[$0] != next.weaknessCaps[$0] }
        guard changed.count == 1, let type = changed.first, let limit = next.weaknessCaps[type],
              limit < (goals.weaknessCaps[type] ?? 7) else { return nil }
        return (type, limit)
    }

    public func accepts(_ next: AdaptiveGoals) -> Bool { tighterCap(next) != nil }

    /// Pass the frontier computed from *all* rows of the new pool, never a
    /// projection of the old efficient subset. Noncomparable inputs yield no
    /// explanation and the ordinary search report remains usable.
    public func difference(to pool: AdaptivePool, frontier: ParetoFrontier) throws -> CapSearchDifference? {
        guard pool.catalogFinish == scope, pool.bounds == nil, frontier.axes == axes,
              pool.rows.isEmpty == frontier.vectors.isEmpty, pool.rows.count <= eligible,
              let (type, limit) = tighterCap(pool.goals) else { return nil }
        var retained = 0
        var examples = [CapSearchExample]()
        for vector in frontier.vectors {
            guard let group = frontier.groups[vector], frontier.witnesses[vector] == nil else { return nil }
            var witness: Entry?
            for row in group {
                try Task.checkCancellation()
                // All non-cap conditions (including slot assignment) are
                // identical. Checking the previous caps on this exact row
                // therefore proves earlier eligibility without retaining the
                // old list of dominated builds.
                let count = row.evidence.weaknesses(to: type)
                guard pool.contains(row), count <= limit,
                      goals.weaknessCaps.allSatisfy({ row.evidence.weaknesses(to: $0.key) <= $0.value })
                else { return nil }
                if let old = efficient[Self.identity(row, goals.completion)] {
                    guard old.vector == vector, old.evidence == row.evidence else { return nil }
                    retained += 1
                    continue
                }
                if witness == nil {
                    witness = try representatives.first { prior in
                        try Task.checkCancellation()
                        return prior.vector.dominates(vector)
                    }
                }
                guard let witness, witness.evidence.weaknesses(to: type) > limit else { return nil }
                examples.append(CapSearchExample(current: row, historicalSetIDs: witness.setIDs,
                    historicalVector: witness.vector, currentVector: vector,
                    historicalWeaknesses: witness.evidence.weaknesses(to: type), currentWeaknesses: count))
            }
        }
        // Removing rows cannot make any surviving efficient row dominated.
        guard retained == efficient.values.count(where: { $0.evidence.weaknesses(to: type) <= limit }),
              retained + examples.count == frontier.count else { return nil }
        // Prefer a high-coverage example when coverage is being compared.
        // Fall back to a stable key for ties and other sets of objectives.
        let coverage = axes.firstIndex(of: .coverage)
        try examples.sort { lhs, rhs in
            try Task.checkCancellation()
            if let coverage, lhs.currentVector.values[coverage] != rhs.currentVector.values[coverage] {
                return lhs.currentVector.values[coverage] > rhs.currentVector.values[coverage]
            }
            return lhs.current.key < rhs.current.key
        }
        return CapSearchDifference(previousEligible: eligible, currentEligible: pool.rows.count,
            previousEfficient: efficient.count, currentEfficient: frontier.count, retainedEfficient: retained,
            type: type, previousLimit: goals.weaknessCaps[type], limit: limit, axes: axes,
            examples: examples, pairs: scope.team.members.count == 4)
    }
}
