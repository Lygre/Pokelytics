import Foundation

public enum CompletionEngine {
    public static func search(_ request: CompletionRequest, catalog: Catalog,
                              index: RecommendationIndex? = nil) async throws -> CompletionReport {
        try Task.checkCancellation()
        if let index, index.revision != catalog.revision { throw RecommendationFailure.stale }
        let comparison = RecommendationEngine.Comparison(request.seed, catalog: catalog)
        let team = request.team, options = request.constraints
        var report = CompletionReport(request: request, comparison: comparison, catalog: catalog)
        guard team.members.count == 4 || team.members.count == 5 else {
            report.message = "Start with four or five members to finish the six."
            return report
        }
        guard comparison.readiness.canEvaluate(.add) else {
            report.message = comparison.readiness.diagnostics(for: comparison.baseline)
            return report
        }
        guard request.anchor?.matches(team, catalog: catalog) != false else {
            report.message = "The favorite changed. Review the active plan in Builder."
            return report
        }
        let goals = try CompletionGoals(constraints: options, team: team, comparison: comparison, catalog: catalog)
        if let reason = goals.invalidReason(catalog) {
            report.message = reason
            return report
        }
        report.moveIDs = goals.moves
        let pool = try CompletionPool(request, comparison: comparison, index: index ?? RecommendationIndex(catalog: catalog),
                                      catalog: catalog)
        let candidates = try pool.candidates(for: goals, catalog: catalog)
        for candidate in candidates {
            try Task.checkCancellation()
            for source in candidate.sources { report.availableSources[source.record.id] = candidate }
            if team.members.count == 4 { report.fifths.append(candidate.build(for: options.fifth).source.record) }
            report.sixths.append(candidate.build(for: options.sixth).source.record)
        }
        let scoring = TwoPickScoring(before: report.baseline, evidence: report.readiness.evidence, profile: options.profile)
        let evidence = report.readiness.evidence
        let validation: ValidationStatus = comparison.readiness.pending.isEmpty ? .local : .draft
        let counts = try enumerate(candidates, goals: goals, pair: team.members.count == 4) { first, second, reversible in
            let points = TeamScorer.compare(scoring, adding: second.candidate.addition, and: first?.candidate.addition)
            report.ranked.append(CompletionPair(requestID: request.id, fifth: first, sixth: second,
                                                reversible: reversible, quarterPoints: points,
                                                evidence: evidence, validation: validation))
        }
        report.evaluatedPairs = counts.evaluated
        report.speciesPairs = counts.species.count
        report.reasons = counts.rejected
        if report.ranked.isEmpty {
            try report.diagnose(pool: pool, goals: goals, catalog: catalog)
            report.message = goals.matchups.diagnose(report.message ?? "", rejected: counts.rejected)
        } else {
            try report.rankAndIndex()
        }
        try Task.checkCancellation()
        return report
    }

    private struct Assignment {
        let candidate: CompletionCandidate
        let fifth, sixth: CompletionBuild?

        init(_ candidate: CompletionCandidate, constraints: CompletionConstraints) {
            self.candidate = candidate
            let a = candidate.build(for: constraints.fifth)
            let b = candidate.build(for: constraints.sixth)
            fifth = constraints.fifth.accepts(a.source) ? a : nil
            sixth = constraints.sixth.accepts(b.source) ? b : nil
        }
    }

    struct Totals {
        var evaluated = 0, eligible = 0
        var species: Set<SpeciesPair> = []
        var rejected: [String: Int] = [:]
    }

    /// Every incoming source has passed the single-add validator against the
    /// original members. The only new cross-member conflicts in TeamValidator
    /// are Species Clause and duplicate nicknames. No original slot is edited.
    /// Preview and Apply repeat the full local checks for the actual six.
    static func enumerate(_ candidates: [CompletionCandidate], goals: CompletionGoals, pair: Bool,
                          accept: (CompletionBuild?, CompletionBuild, Bool) -> Void) throws -> Totals {
        var totals = Totals()
        let slots = try candidates.map { candidate in
            try Task.checkCancellation()
            return Assignment(candidate, constraints: goals.constraints)
        }
        func consider(_ a: Assignment?, _ b: Assignment) {
            totals.evaluated += 1
            let first: CompletionBuild?, second: CompletionBuild, reversible: Bool
            if let a {
                if a.candidate.number == b.candidate.number {
                    totals.rejected["Species Clause", default: 0] += 1
                    return
                }
                let nickname = a.candidate.sources[0].record.set.nickname
                if let nickname, !nickname.isEmpty, nickname == b.candidate.sources[0].record.set.nickname {
                    totals.rejected["Duplicate nickname", default: 0] += 1
                    return
                }
                if let fifth = a.fifth, let sixth = b.sixth {
                    first = fifth
                    second = sixth
                    reversible = b.fifth != nil && a.sixth != nil
                } else if let fifth = b.fifth, let sixth = a.sixth {
                    first = fifth
                    second = sixth
                    reversible = false
                } else {
                    totals.rejected["Fifth or sixth slot requirements", default: 0] += 1
                    return
                }
            } else if let sixth = b.sixth {
                first = nil
                second = sixth
                reversible = false
            } else {
                totals.rejected["Sixth slot requirements", default: 0] += 1
                return
            }
            if let reason = goals.failure(first?.candidate.goals, second.candidate.goals) {
                totals.rejected[reason, default: 0] += 1
                return
            }
            if !goals.matchups.isEmpty {
                var sets = goals.prefix
                if let first { sets.append(first.source.record.set) }
                sets.append(second.source.record.set)
                let failures = goals.matchups.failures(sets)
                for id in failures {
                    totals.rejected[RequiredMatchups.label(goals.matchups.name(id)), default: 0] += 1
                }
                guard failures.isEmpty else { return }
            }
            totals.eligible += 1
            totals.species.insert(SpeciesPair(first?.candidate.number, second.candidate.number))
            accept(first, second, reversible)
        }
        for (offset, candidate) in slots.enumerated() {
            try Task.checkCancellation()
            if pair {
                for partner in slots.dropFirst(offset + 1) {
                    try Task.checkCancellation()
                    consider(candidate, partner)
                }
            } else {
                consider(nil, candidate)
            }
        }
        return totals
    }
}

struct SpeciesPair: Hashable {
    let low, high: Int
    init(_ first: Int?, _ second: Int) {
        low = min(first ?? second, second)
        high = max(first ?? second, second)
    }
}

private extension CompletionReport {
    mutating func rankAndIndex() throws {
        // Neither Add action can lose a sole provider. All ties on score and
        // losses therefore use only canonical species and catalog identities.
        try ranked.sort { a, b in
            try Task.checkCancellation()
            if a.quarterPoints != b.quarterPoints { return a.quarterPoints > b.quarterPoints }
            let left = (a.fifth?.candidate.species ?? "", a.sixth.candidate.species,
                        a.fifth?.candidate.key ?? "", a.sixth.candidate.key)
            let right = (b.fifth?.candidate.species ?? "", b.sixth.candidate.species,
                         b.fifth?.candidate.key ?? "", b.sixth.candidate.key)
            return left < right
        }
        var numbers = [String: Set<Int>]()
        for (index, row) in ranked.enumerated() {
            try Task.checkCancellation()
            let partner = row.sixth.candidate
            if let fifth = row.fifth?.candidate {
                partnerRows[fifth.key, default: []].append(index)
                numbers[fifth.key, default: []].insert(partner.number)
                if row.reversible {
                    partnerRows[partner.key, default: []].append(index)
                    numbers[partner.key, default: []].insert(fifth.number)
                }
            }
        }
        speciesCounts = numbers.mapValues(\.count)
        try selectFeatured()
    }

    private enum Benefit: Hashable {
        case role(UtilityRole), coverage(PokeType), defense(PokeType)
    }

    /// Lead with the score winner. Prefer a different way of providing the two
    /// requested moves, then a new benefit actually absent from the other cards.
    /// Flexibility counts, item names and saved-source IDs never break ties.
    mutating func selectFeatured() throws {
        guard let best = ranked.first else { return }
        func species(_ pair: CompletionPair) -> SpeciesPair {
            SpeciesPair(pair.fifth?.candidate.number, pair.sixth.candidate.number)
        }
        func compressed(_ pair: CompletionPair) -> Bool {
            pair.fifth?.candidate.goals.moves == 3 || pair.sixth.candidate.goals.moves == 3
        }
        featured = [best]
        var shown: Set<SpeciesPair> = [species(best)]
        if moveIDs.count == 2, best.fifth != nil {
            let together = compressed(best)
            for pair in ranked.dropFirst() {
                try Task.checkCancellation()
                guard compressed(pair) != together, !shown.contains(species(pair)) else { continue }
                featured.append(pair)
                shown.insert(species(pair))
                break
            }
        }
        var included = Set(featured.flatMap { benefits(of: $0) })
        for pair in ranked.dropFirst() {
            try Task.checkCancellation()
            guard !shown.contains(species(pair)) else { continue }
            let gains = benefits(of: pair)
            guard !gains.isSubset(of: included) else { continue }
            included.formUnion(gains)
            shown.insert(species(pair))
            featured.append(pair)
            if featured.count == 3 { break }
        }
    }

    private func benefits(of row: CompletionPair) -> Set<Benefit> {
        var gains = Set<Benefit>()
        for pick in [row.fifth, row.sixth].compactMap({ $0 }) {
            let features = pick.source.features
            if readiness.evidence != .typesOnly {
                for role in features.utility.keys where baseline.roles[role] == nil {
                    gains.insert(.role(role))
                }
                for type in features.coverage.keys where baseline.offense[type]?.count == 0 {
                    gains.insert(.coverage(type))
                }
            }
            for (type, value) in features.incoming where value < 1 {
                if let old = baseline.defense[type], old.weak > 0, old.immune + old.resistant == 0 {
                    gains.insert(.defense(type))
                }
            }
        }
        return gains
    }
}
