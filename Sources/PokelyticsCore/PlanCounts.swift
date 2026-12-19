import Foundation

/// Reuse one proof and one compact set of features for every appearance of a
/// build. Neither a pair nor a beam row needs to retain a detailed team report.
final class PlanSource: Sendable {
    let record: CatalogSet
    let key, species: String
    let number: Int
    let addition: TwoPickScoring.Addition
    let goals: GoalEvidence
    let matches: UInt64
    let speed: Int?
    let fastSpecial: Bool
    let roles, threats: SIMD8<UInt8>
    let unknown: UInt8

    init(record: CatalogSet, key: String, features: MemberFeatures, context: PlanContext) {
        self.record = record
        self.key = key
        let catalog = context.catalog, set = record.set
        let form = catalog.effectiveSpecies(for: set)
        species = form?.id ?? ""
        number = form?.num ?? 0
        addition = TwoPickScoring.Addition(features)
        let moves = Set(set.moves.map(catalog.resolve))
        goals = GoalEvidence(features: features, equipped: moves, goals: context.moves)
        var mask: UInt64 = 0
        for (i, name) in context.requiredSpecies.enumerated() where name == species { mask |= 1 << i }
        for (i, name) in context.requiredBuilds.enumerated() where name == key {
            mask |= 1 << (context.requiredSpecies.count + i)
        }
        matches = mask
        speed = SpeedAnalyzer.line(set: set, catalog: catalog).effective
        if let fast = context.goals.fastSpecial, let speed,
           speed > fast.threshold || (fast.inclusive && speed == fast.threshold) {
            fastSpecial = moves.contains { id in
                guard let move = catalog.moves[id], move.eligible else { return false }
                return move.category == .special && move.ordinaryDamage
            }
        } else { fastSpecial = false }
        var utility = SIMD8<UInt8>()
        for (i, role) in UtilityRole.allCases.enumerated() where features.roleMask.contains(role) { utility[i] = 1 }
        roles = utility
        var hits = SIMD8<UInt8>(), unresolved: UInt8 = 0
        if context.tier == .complete && !context.pins.isEmpty {
            let single = Team(catalogRevision: catalog.revision, members: [Member(set: set)])
            for (i, target) in context.pins.enumerated() {
                let report = ThreatAnalyzer.report(team: single, target: target, catalog: catalog)
                if !report.attackerIDs.isEmpty { hits[i] = 1 }
                if !report.unknownIDs.isEmpty { unresolved |= 1 << i }
            }
        }
        threats = hits
        unknown = unresolved
    }
}

struct PlanContext {
    let goals: AdaptiveGoals
    let catalog: Catalog
    let pins: [ThreatTarget]
    let tier: RecommendationEvidence
    let moves, requiredSpecies, requiredBuilds: [String]
    let requiredMask: UInt64
    let invalidPin: Bool
    private let proofs: [PokemonSet: String]

    init(_ goals: AdaptiveGoals, pins: [ThreatTarget], tier: RecommendationEvidence, catalog: Catalog,
         savedTeams: [Team] = [], resolveAliases: Bool = false) throws {
        self.goals = goals
        self.catalog = catalog
        self.tier = tier
        var seen = Set<ThreatTarget>()
        self.pins = pins.filter { seen.insert($0).inserted }
        guard self.pins.count <= 6 else { throw PlanError.invalidGoal("Choose up to six distinct targets.") }
        invalidPin = self.pins.contains { $0.typing(catalog: catalog).isEmpty }
        moves = goals.completion.moves.map(catalog.resolve)
        guard moves.count <= 2, Set(moves).count == moves.count,
              moves.allSatisfy({ catalog.moves[$0]?.eligible == true }),
              !goals.completion.differentProviders || moves.count == 2 else {
            throw PlanError.invalidGoal("Choose up to two different eligible moves. Separate providers need two moves.")
        }
        guard goals.weaknessCaps.values.allSatisfy({ (0...6).contains($0) }) else {
            throw PlanError.invalidGoal("Choose a maximum of zero to six weaknesses.")
        }
        if let fast = goals.fastSpecial, !(1...6).contains(fast.count) || !(0...10000).contains(fast.threshold) {
            throw PlanError.invalidGoal("Choose one to six special attackers and a valid Speed benchmark.")
        }
        requiredSpecies = Set(goals.requiredSpecies.map(catalog.resolve)).sorted()
        // An anywhere requirement names an exact set, even if the player
        // selected it in the saved-source picker. Resolve only proven aliases.
        // A slot pin still names that exact source and is never canonicalized.
        let aliases = goals.requiredBuilds.filter { $0.hasPrefix("saved/") }
        var map = [PokemonSet: String]()
        if resolveAliases || !goals.requiredBuilds.isEmpty {
            for record in catalog.sets where record.validated {
                try Task.checkCancellation()
                guard resolveAliases || !aliases.isEmpty || goals.requiredBuilds.contains(record.id) else { continue }
                let key = RecommendationEngine.validationKey(record.set, catalog: catalog)
                map[key] = min(record.id, map[key] ?? record.id)
            }
        }
        proofs = map
        var names = goals.requiredBuilds
        for alias in aliases {
            let parts = alias.split(separator: "/")
            guard parts.count == 3,
                  let owner = savedTeams.first(where: { $0.id.uuidString == parts[1] && $0.formatID == "gen9ou" }),
                  let member = owner.members.first(where: { $0.id.uuidString == parts[2] }),
                  let proof = map[RecommendationEngine.validationKey(member.set, catalog: catalog)] else { continue }
            names.remove(alias)
            names.insert(proof)
        }
        requiredBuilds = names.sorted()
        guard requiredSpecies.count <= 6, requiredBuilds.count <= 6 else {
            throw PlanError.invalidGoal("At most six teammates can be required.")
        }
        requiredMask = (1 << (requiredSpecies.count + requiredBuilds.count)) - 1
    }

    func source(_ record: CatalogSet, features: MemberFeatures? = nil, key: String? = nil) -> PlanSource {
        let proof = key ?? (proofs.isEmpty ? nil : proofs[RecommendationEngine.validationKey(record.set, catalog: catalog)]) ?? record.id
        return PlanSource(record: record, key: proof,
                          features: features ?? TeamAnalyzer.compile(record.set, catalog: catalog), context: self)
    }

    func original(_ team: Team) -> [PlanSource] {
        team.members.map { member in
            source(CatalogSet(id: "member/" + member.id.uuidString, purpose: "", set: member.set, validated: false))
        }
    }
}

/// One counter per distinct provider. SIMD lanes are used for small fixed
/// counts only, at most six providers, five roles and six pinned targets.
struct PlanCounts {
    var types = Array(repeating: TwoPickScoring.Counts(), count: PokeType.allCases.count)
    var roles = SIMD8<UInt8>(), threats = SIMD8<UInt8>()
    var unknown: UInt8 = 0
    var fastest: Int?, second: Int?
    var missingSpeed = false
    var fastSpecial = 0
    var matches: UInt64 = 0
    var confirmed = GoalEvidence()

    init(_ sources: [PlanSource]) {
        for source in sources { add(source) }
    }

    mutating func add(_ source: PlanSource) {
        for i in types.indices { types[i].add(source.addition.counts[i]) }
        roles &+= source.roles
        threats &+= source.threats
        unknown |= source.unknown
        matches |= source.matches
        confirmed.include(source.goals)
        if source.fastSpecial { fastSpecial += 1 }
        if let speed = source.speed {
            if speed >= fastest ?? -1 {
                second = fastest
                fastest = speed
            } else if speed > second ?? -1 { second = speed }
        } else { missingSpeed = true }
    }

    func meetsRequirements(_ context: PlanContext) -> Bool {
        let requirements = context.goals.completion
        return matches == context.requiredMask && fastSpecial >= (context.goals.fastSpecial?.count ?? 0)
            && confirmed.moves.nonzeroBitCount == context.moves.count
            && (!requirements.differentProviders || confirmed.split)
            && requirements.requiredRoles.allSatisfy { confirmed.roles.contains($0) }
            && requirements.keepCoverage.allSatisfy { confirmed.coverage.contains($0) }
    }

    func exceeds(_ caps: [PokeType: Int]) -> Set<PokeType> {
        var exceeded = Set<PokeType>()
        for (type, maximum) in caps {
            if let i = PokeType.allCases.firstIndex(of: type), types[i].weak > maximum { exceeded.insert(type) }
        }
        return exceeded
    }

    func evidence(_ context: PlanContext) -> PlanEvidence {
        var risk = 0, coverage = 0, depth = 0, attacks = 0, unresolved = context.invalidPin
        var weak = SIMD32<UInt8>()
        for (i, counts) in types.enumerated() {
            risk += counts.risk
            coverage += counts.coverage
            weak[i] = UInt8(clamping: counts.weak)
        }
        for i in UtilityRole.allCases.indices { depth += min(2, Int(roles[i])) }
        for i in context.pins.indices {
            attacks += min(2, Int(threats[i]))
            if threats[i] < 2 && unknown & (1 << i) != 0 { unresolved = true }
        }
        let complete = context.tier == .complete, moves = complete || context.tier == .knownMoves
        return PlanEvidence(defense: context.tier == .starter ? nil : -risk, coverage: moves ? coverage : nil,
                            roles: moves ? depth : nil, speed: complete && !missingSpeed ? second : nil,
                            threats: complete && !unresolved && !context.pins.isEmpty ? attacks : nil, weak: weak)
    }

    /// Weighted Standard is a separate comparison against the original
    /// prefix, even for a complete six generated via several beam expansions.
    func points(from old: Self, profile: ScoringProfile, tier: RecommendationEvidence) -> Int {
        let moves = tier == .complete || tier == .knownMoves
        var points = 0
        for (i, type) in PokeType.allCases.enumerated() {
            points += TeamScorer.defensePoints(before: old.types[i].risk, after: types[i].risk, weight: profile.weight(for: type))
            if moves { points += types[i].coverage - old.types[i].coverage }
        }
        if moves {
            for (i, role) in UtilityRole.allCases.enumerated() {
                points += TeamScorer.rolePoints(before: old.roles[i] > 0, after: roles[i] > 0, weight: profile.weight(for: role))
            }
        }
        return points
    }
}
