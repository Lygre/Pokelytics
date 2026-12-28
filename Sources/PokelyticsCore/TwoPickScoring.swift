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

        var risk: Int { DefenseEvidence.risk(weak: weak, fourfold: fourfold, answers: answers) }
        var coverage: Int { OffenseEvidence.quarterPoints(count: attackers, hasSTAB: stab) }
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

    fileprivate struct Row {
        let counts: Counts
        let risk, coverage, weight: Int
    }
    fileprivate let baseline: [Row]
    fileprivate let withMoves: Bool
    fileprivate let missingRoles: [(UtilityRole, Int)]

    init(before: TeamSnapshot, evidence: RecommendationEvidence, profile: ScoringProfile) {
        let includeMoves = evidence.metrics.contains(.coverage)
        withMoves = includeMoves
        missingRoles = UtilityRole.allCases.compactMap { role in
            guard includeMoves, before.roles[role]?.isEmpty != false, profile.weight(for: role) != 0 else { return nil }
            return (role, TeamScorer.rolePoints(before: false, after: true, weight: profile.weight(for: role)))
        }
        baseline = PokeType.allCases.map { type in
            let defense = before.defense[type], offense = before.offense[type]
            let counts = Counts(weak: defense?.weak ?? 0, fourfold: defense?.fourfold ?? 0,
                                answers: (defense?.immune ?? 0) + (defense?.resistant ?? 0),
                                attackers: offense?.count ?? 0, stab: offense?.stabMoves.isEmpty == false)
            return Row(counts: counts, risk: counts.risk, coverage: counts.coverage, weight: profile.weight(for: type))
        }
    }
}

extension TeamScorer {
    /// Compact specialization for one or two additions. This uses the same
    /// risk, coverage, role and weight rules as compare(before:after:).
    static func compare(_ original: TwoPickScoring, adding first: TwoPickScoring.Addition,
                        and second: TwoPickScoring.Addition?) -> Int {
        var points = 0
        for (index, row) in original.baseline.enumerated() {
            var counts = row.counts
            counts.add(first.counts[index])
            if let second { counts.add(second.counts[index]) }
            points += defensePoints(before: row.risk, after: counts.risk, weight: row.weight)
            if original.withMoves { points += counts.coverage - row.coverage }
        }
        for (role, weight) in original.missingRoles where first.roles.contains(role) || second?.roles.contains(role) == true {
            points += weight
        }
        return points
    }
}
