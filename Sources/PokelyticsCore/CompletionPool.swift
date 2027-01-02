import Foundation

/// Provider presence is sufficient for the two exact-move goals. A dual
/// provider alone has both bits but does not yet have two distinct providers.
struct GoalEvidence {
    var moves: UInt8 = 0
    var split = false
    var coverage = FeatureMask<PokeType>([])
    var roles = FeatureMask<UtilityRole>([])

    init() {}

    init(features: MemberFeatures, equipped: Set<String>, goals: [String]) {
        for (i, move) in goals.enumerated() where equipped.contains(move) { moves |= 1 << i }
        coverage = features.coverageMask
        roles = features.roleMask
    }

    mutating func include(_ other: GoalEvidence) {
        let combined = moves | other.moves
        split = split || other.split || (combined == 3 && moves != 0 && other.moves != 0)
        moves = combined
        coverage.formUnion(other.coverage)
        roles.formUnion(other.roles)
    }
}

struct CompletionGoals {
    let moves: [String]
    let constraints: CompletionConstraints
    let original: GoalEvidence
    let matchups: RequiredMatchups
    let prefix: [PokemonSet]

    init(constraints: CompletionConstraints, team: Team, comparison: RecommendationEngine.Comparison,
         catalog: Catalog, reusing prior: CompletionGoals? = nil) throws {
        self.constraints = constraints
        if let prior, prior.constraints.requiredMatchupTests == constraints.requiredMatchupTests {
            matchups = prior.matchups
        } else {
            matchups = try RequiredMatchups(constraints.requiredMatchupTests, team: team, catalog: catalog)
        }
        prefix = matchups.isEmpty ? [] : team.members.map(\.set)
        moves = constraints.moves.map(catalog.resolve)
        var current = GoalEvidence()
        for (member, entry) in zip(team.members, comparison.roster) {
            current.include(GoalEvidence(features: entry.1, equipped: Set(member.set.moves.map(catalog.resolve)), goals: moves))
        }
        original = current
    }

    func invalidReason(_ catalog: Catalog) -> String? {
        if moves.count > 2 || Set(moves).count != moves.count { return "Choose up to two different moves." }
        if let index = moves.firstIndex(where: { catalog.moves[$0]?.eligible != true }) {
            return "Choose an eligible move in place of “\(constraints.moves[index])”."
        }
        if constraints.differentProviders && moves.count != 2 {
            return "Choose two moves or turn off different teammates."
        }
        return nil
    }

    func failure(_ first: GoalEvidence?, _ second: GoalEvidence) -> String? {
        var all = original
        if let first { all.include(first) }
        all.include(second)
        if all.moves.nonzeroBitCount != moves.count { return "Required moves not confirmed" }
        if constraints.differentProviders && !all.split { return "Both moves depend on one teammate" }
        for role in constraints.requiredRoles where !all.roles.contains(role) { return "Team role not confirmed" }
        for type in constraints.keepCoverage where !all.coverage.contains(type) { return "Coverage not confirmed" }
        return nil
    }
}

/// A canonical catalog identity and the still-eligible spellings of the exact
/// same proven build. The key stays independent of a saved team's UUID.
final class CompletionCandidate: Sendable {
    let key: String
    let number: Int
    let sources: [CompiledCandidate]
    let addition: TwoPickScoring.Addition
    let goals: GoalEvidence
    var species: String { sources[0].speciesID }

    init(key: String, number: Int, sources: [CompiledCandidate], equipped: Set<String>, moves: [String]) {
        self.key = key
        self.number = number
        self.sources = sources
        addition = TwoPickScoring.Addition(sources[0].features)
        goals = GoalEvidence(features: sources[0].features, equipped: equipped, goals: moves)
    }

    func build(for slot: CompletionSlot) -> CompletionBuild {
        let index = slot.pinnedSet.flatMap { pin in sources.firstIndex { $0.record.id == pin } } ?? 0
        return CompletionBuild(candidate: self, index: index)
    }
}

struct CompletionBuild: Sendable {
    let candidate: CompletionCandidate
    let index: Int
    var source: CompiledCandidate { candidate.sources[index] }

    func withSource(_ id: String) -> CompletionBuild? {
        guard let index = candidate.sources.firstIndex(where: { $0.record.id == id }) else { return nil }
        return CompletionBuild(candidate: candidate, index: index)
    }
}

/// Compile and individually check every incoming source once. Reuse these
/// proofs during one-filter diagnostics, including a possible scope expansion.
struct CompletionPool {
    private struct Entry {
        let key: String
        let number: Int
        let source: CompiledCandidate
        let scope: CandidateScope
        let equipped: Set<String>
    }
    private var entries: [Entry] = []
    private(set) var rejected: [CandidateScope: [String: Int]] = [:]

    init(_ request: CompletionRequest, comparison: RecommendationEngine.Comparison, index: RecommendationIndex,
         catalog: Catalog) throws {
        var keys = [PokemonSet: String]()
        func prepare(_ source: CompiledCandidate, scope: CandidateScope) throws {
            try Task.checkCancellation()
            let proof = RecommendationEngine.validationKey(source.record.set, catalog: catalog)
            if scope == .catalog, source.record.validated, keys[proof] == nil { keys[proof] = source.record.id }
            let result = RecommendationEngine.eligibility(request.seed, candidate: source, slot: nil,
                                                          comparison: comparison, catalog: catalog)
            if case .rejected(let failures) = result {
                for failure in failures { rejected[scope, default: [:]][failure.label, default: 0] += 1 }
                return
            }
            guard let key = keys[proof], let species = catalog.species[source.speciesID] else { return }
            entries.append(Entry(key: key, number: species.num, source: source, scope: scope,
                                 equipped: Set(source.record.set.moves.map(catalog.resolve))))
        }
        for source in index.candidates { try prepare(source, scope: .catalog) }
        if !request.savedTeams.isEmpty {
            let saved = try RecommendationEngine.savedCandidates(request.seed, catalog: catalog)
            for record in try saved.sorted(by: { a, b in try Task.checkCancellation(); return a.id < b.id }) {
                try Task.checkCancellation()
                try prepare(CompiledCandidate(record, catalog: catalog), scope: .saved)
            }
        }
    }

    func candidates(for goals: CompletionGoals, catalog: Catalog) throws -> [CompletionCandidate] {
        let options = goals.constraints
        let excluded = Set(options.excludedSpecies.map(catalog.resolve))
        var groups: [String: [Entry]] = [:]
        for entry in entries {
            try Task.checkCancellation()
            guard options.scope == .all || options.scope == entry.scope,
                  !options.excludedSets.contains(entry.source.record.id),
                  !excluded.contains(entry.source.speciesID) else { continue }
            groups[entry.key, default: []].append(entry)
        }
        return try groups.values.map { group in
            try Task.checkCancellation()
            return CompletionCandidate(key: group[0].key, number: group[0].number,
                                       sources: group.map(\.source), equipped: group[0].equipped, moves: goals.moves)
        }.sorted { a, b in
            try Task.checkCancellation()
            return (a.species, a.key) < (b.species, b.key)
        }
    }
}
