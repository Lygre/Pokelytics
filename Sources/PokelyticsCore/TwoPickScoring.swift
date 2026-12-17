import Foundation

/// Exhaustive search uses the same provider-count functions as the detailed
/// evidence. Counts combine before scoring, so two overlapping moves, two new
/// weaknesses or a resistance protecting the other pick have their actual cost.
struct TwoPickScoring {
    struct Counts {
        var weak = 0, fourfold = 0, answers = 0, attackers = 0
        var stab = false

        mutating func add(_ other: Counts) {
            weak += other.weak
            fourfold += other.fourfold
            answers += other.answers
            attackers += other.attackers
            stab = stab || other.stab
        }

        func value(defenseWeight: Int, withMoves: Bool) -> Int {
            let risk = DefenseEvidence.risk(weak: weak, fourfold: fourfold, answers: answers)
            let coverage = withMoves ? OffenseEvidence.quarterPoints(count: attackers, hasSTAB: stab) : 0
            return coverage - risk * defenseWeight * 4
        }
    }

    struct Addition {
        let counts: [Counts]
        let roles: FeatureMask<UtilityRole>

        init(_ member: MemberFeatures) {
            roles = member.roleMask
            counts = PokeType.allCases.map { type in
                let multiplier = member.incoming[type] ?? 1
                return Counts(weak: multiplier >= 2 ? 1 : 0, fourfold: multiplier == 4 ? 1 : 0,
                              answers: multiplier < 1 ? 1 : 0, attackers: member.coverage[type] == nil ? 0 : 1,
                              stab: member.stab[type] != nil)
            }
        }
    }

    private let baseline: [Counts]
    private let weights: [Int]
    private let baselinePoints: Int
    private let withMoves: Bool
    private let missingRoles: [(UtilityRole, Int)]

    init(before: TeamSnapshot, evidence: RecommendationEvidence, profile: ScoringProfile) {
        let includeMoves = evidence.metrics.contains(.coverage)
        withMoves = includeMoves
        missingRoles = UtilityRole.allCases.compactMap { role in
            guard includeMoves, before.roles[role]?.isEmpty != false, profile.weight(for: role) != 0 else { return nil }
            return (role, profile.weight(for: role) * 4)
        }
        var original = 0
        weights = PokeType.allCases.map { profile.weight(for: $0) }
        baseline = PokeType.allCases.map { type in
            let defense = before.defense[type], offense = before.offense[type]
            let counts = Counts(weak: defense?.weak ?? 0, fourfold: defense?.fourfold ?? 0,
                                answers: (defense?.immune ?? 0) + (defense?.resistant ?? 0),
                                attackers: offense?.count ?? 0, stab: offense?.stabMoves.isEmpty == false)
            original += counts.value(defenseWeight: profile.weight(for: type), withMoves: includeMoves)
            return counts
        }
        baselinePoints = original
    }

    func points(_ first: Addition, _ second: Addition? = nil) -> Int {
        var points = -baselinePoints
        for index in baseline.indices {
            var counts = baseline[index]
            counts.add(first.counts[index])
            if let second { counts.add(second.counts[index]) }
            points += counts.value(defenseWeight: weights[index], withMoves: withMoves)
        }
        for (role, weight) in missingRoles where first.roles.contains(role) || second?.roles.contains(role) == true {
            points += weight
        }
        return points
    }
}
