import Foundation

/// The two additions share one frozen evidence level. The displayed second
/// score is marginal, while the total compares the complete pair to the draft.
public struct TwoPickPlan: Identifiable, Equatable, Sendable {
    public let requestID: UUID
    public let first, second: CatalogSet
    public let firstID, secondID: UUID
    public let before, intermediate, after: TeamSnapshot
    public let firstScore, secondScore, score: ScoreBreakdown
    public let validation: ValidationStatus
    /// Nil when the partner is needed to satisfy one or more constraints.
    public let firstChoice: Recommendation?
    public var id: String { first.id + "|" + second.id }
    public var quarterPoints: Int { score.quarterPoints }
    public var evidence: RecommendationEvidence { score.evidence }
}

public struct TwoPickReport: Sendable {
    public let requestID: UUID
    public let baseline: TeamSnapshot
    public let readiness: RecommendationReadiness
    /// The best ten distinct species pairs after evaluating every build pair.
    public fileprivate(set) var ranked: [TwoPickPlan] = []
    public fileprivate(set) var bestSingle: Recommendation?
    /// Best eligible completion with the ordinary Add winner fixed in slot one.
    public fileprivate(set) var greedy: TwoPickPlan?
    public fileprivate(set) var evaluatedPairs = 0
    public fileprivate(set) var eligiblePairs = 0
    public fileprivate(set) var message: String?
    public fileprivate(set) var reasons: [Rejection: Int] = [:]
    public fileprivate(set) var restoredByRemoving: [Rejection: Int] = [:]
    public var isPartial: Bool { readiness.evidence.isProvisional }

    public func filterChanges(for request: RecommendationRequest, catalog: Catalog) -> [FilterChange] {
        guard ranked.isEmpty, request.id == requestID, request.team.catalogRevision == catalog.revision else { return [] }
        return request.filterChanges(restoredByRemoving, isPartial: isPartial, catalog: catalog)
    }

    fileprivate mutating func reject(_ failures: Set<Rejection>, alternatives: Set<Rejection> = []) {
        for reason in failures { reasons[reason, default: 0] += 1 }
        if !alternatives.isEmpty {
            for reason in alternatives { restoredByRemoving[reason, default: 0] += 1 }
        } else if failures.count == 1, let reason = failures.first, reason.relaxable {
            restoredByRemoving[reason, default: 0] += 1
        }
    }
}

extension RecommendationEngine {
    /// Evaluate each unordered pair once. The candidates are sorted by their
    /// independent Add score so ties prefer the stronger immediate first pick,
    /// then canonical species and set IDs, independent of database row order.
    public static func lookahead(_ request: RecommendationRequest, catalog: Catalog,
                                 index: RecommendationIndex? = nil) async throws -> TwoPickReport {
        try Task.checkCancellation()
        if let index, index.revision != catalog.revision { throw RecommendationFailure.stale }
        let comparison = Comparison(request, catalog: catalog)
        let readiness = comparison.readiness
        var report = TwoPickReport(requestID: request.id, baseline: comparison.baseline, readiness: readiness)
        guard request.mode == .add, (1...4).contains(request.team.members.count), readiness.canEvaluate(.add) else {
            let reason: String
            if request.team.members.isEmpty { reason = "Choose a first member to compare pairs." }
            else if request.team.members.count > 4 { reason = "Two picks need at least two open slots." }
            else if request.mode != .add { reason = "Choose Add to compare pairs." }
            else { reason = readiness.diagnostics(for: comparison.baseline) }
            report.message = reason
            report.reject([.team(reason)])
            return report
        }

        let pool = index ?? RecommendationIndex(catalog: catalog)
        let scope = request.options.scope
        let scoring = TwoPickScoring(before: comparison.baseline, evidence: readiness.evidence, profile: request.options.profile)
        func saved() throws -> [CompiledCandidate] {
            guard !request.savedTeams.isEmpty else { return [] }
            return try savedCandidates(request, catalog: catalog).map {
                try Task.checkCancellation()
                return CompiledCandidate($0, catalog: catalog)
            }
        }
        func prepare(_ candidate: CompiledCandidate) throws -> Pick {
            try Task.checkCancellation()
            return Pick(candidate, request: request, comparison: comparison, catalog: catalog, scoring: scoring)
        }
        var builds = scope == .saved ? [] : pool.candidates
        if scope != .catalog { builds += try saved() }
        let picks = try builds.map(prepare).sorted(by: Pick.precedes)
        let single = picks.firstIndex(where: \.qualifiesAlone)
        if let single, case .success(let best) = evaluate(request, candidate: picks[single].candidate, slot: nil,
                                                         comparison: comparison, catalog: catalog) {
            report.bestSingle = best
        }

        var finalists = [RankedPair]()
        var greedy: RankedPair?
        for i in picks.indices {
            for j in picks.indices where j > i {
                try Task.checkCancellation()
                report.evaluatedPairs += 1
                let first = picks[i], second = picks[j]
                if let rejection = first.rejection(with: second) {
                    report.reject(rejection.failures, alternatives: rejection.repairs)
                    continue
                }
                report.eligiblePairs += 1
                let points = scoring.points(first.addition, second.addition)
                let pair = RankedPair(first: i, second: j, points: points)
                if (i == single || j == single), points > (greedy?.points ?? Int.min) {
                    greedy = i == single ? pair : RankedPair(first: j, second: i, points: points)
                }
                // Scanning in tie-break order makes equal scores stable. A
                // variant can replace its species pair only for a better score.
                if finalists.count == 10, let last = finalists.last, points <= last.points { continue }
                if let match = finalists.firstIndex(where: { $0.matches(pair, in: picks) }) {
                    guard points > finalists[match].points else { continue }
                    finalists.remove(at: match)
                }
                let position = finalists.firstIndex { points > $0.points } ?? finalists.endIndex
                finalists.insert(pair, at: position)
                if finalists.count > 10 { finalists.removeLast() }
            }
        }

        func preview(_ pair: RankedPair) throws -> TwoPickPlan {
            try Task.checkCancellation()
            let plan = try materialize(request, first: picks[pair.first], second: picks[pair.second],
                                       comparison: comparison, catalog: catalog)
            guard plan.quarterPoints == pair.points else { throw RecommendationFailure.noLongerEligible }
            return plan
        }
        report.ranked = try finalists.map(preview)
        report.greedy = try greedy.map(preview)
        if report.ranked.isEmpty {
            // Check pairs crossing the collection boundary too. Releasing this
            // one filter allows catalog + saved as well as two hidden builds.
            let hidden: [CompiledCandidate]
            switch scope {
            case .all: hidden = []
            case .catalog: hidden = try saved()
            case .saved: hidden = pool.candidates
            }
            var expanded = picks
            for candidate in hidden {
                let pick = try prepare(candidate)
                for previous in expanded {
                    try Task.checkCancellation()
                    if pick.rejection(with: previous) == nil {
                        report.reject([scope == .catalog ? .catalogOnly : .savedOnly])
                    }
                }
                expanded.append(pick)
            }
            if request.options.pinnedSet != nil || builds.isEmpty {
                report.message = emptyMessage(request, candidates: builds, hidden: hidden)
            } else {
                report.message = "No pair meets these requirements. Allow two different species with eligible builds."
            }
        } else if let best = report.ranked.first, best.quarterPoints <= 0 {
            report.message = "No eligible pair raises the score under these preferences. Review the trade-offs before adding both."
        }
        try Task.checkCancellation()
        return report
    }

    /// Re-resolve both sources and reproduce the exact preview before writing.
    /// A later draft edit, changed saved build or stale filter session fails as
    /// a unit. The original members, including their locks, remain untouched.
    public static func apply(_ plan: TwoPickPlan, currentRequest request: RecommendationRequest,
                             team: inout Team, catalog: Catalog) throws -> UndoChange {
        guard request.id == plan.requestID, team == request.team,
              team.catalogRevision == catalog.revision else { throw RecommendationFailure.stale }
        let comparison = Comparison(request, catalog: catalog)
        guard request.mode == .add, (1...4).contains(team.members.count),
              comparison.readiness.canEvaluate(.add) else { throw RecommendationFailure.noLongerEligible }
        let scoring = TwoPickScoring(before: comparison.baseline, evidence: comparison.readiness.evidence,
                                     profile: request.options.profile)
        let scope = request.options.scope
        let saved = scope == .catalog ? [] : savedCandidates(request, catalog: catalog)
        func resolve(_ source: CatalogSet) throws -> Pick {
            let fromSaved = source.id.hasPrefix("saved/")
            let records = fromSaved ? saved : catalog.sets
            guard scope == .all || scope == (fromSaved ? .saved : .catalog),
                  let current = records.first(where: { $0.id == source.id }), current == source else {
                throw RecommendationFailure.noLongerEligible
            }
            return Pick(CompiledCandidate(current, catalog: catalog), request: request,
                        comparison: comparison, catalog: catalog, scoring: scoring)
        }
        let first = try resolve(plan.first), second = try resolve(plan.second)
        guard first.rejection(with: second) == nil,
              try materialize(request, first: first, second: second, comparison: comparison, catalog: catalog) == plan else {
            throw RecommendationFailure.noLongerEligible
        }
        var applied = proposedPair(request, first: first, second: second)
        applied.editRevision += 1
        let undo = UndoChange(before: team, applied: applied, incomingID: request.secondIncomingID, outgoingID: nil)
        team = applied
        return undo
    }

    private static func proposedPair(_ request: RecommendationRequest, first: Pick, second: Pick) -> Team {
        var result = request.team
        result.members.append(Member(id: request.incomingID, set: first.candidate.record.set))
        result.members.append(Member(id: request.secondIncomingID, set: second.candidate.record.set))
        return result
    }

    private static func materialize(_ request: RecommendationRequest, first: Pick, second: Pick,
                                    comparison: Comparison, catalog: Catalog) throws -> TwoPickPlan {
        let team = proposedPair(request, first: first, second: second)
        let readiness = comparison.readiness
        for issue in TeamValidator.issues(team, catalog: catalog) where issue.severity != .warning {
            guard issue.memberID != request.secondIncomingID, readiness.permits(issue, incomingID: request.incomingID)
            else { throw RecommendationFailure.noLongerEligible }
        }
        var roster = comparison.roster
        roster.append((request.incomingID, first.candidate.features))
        let intermediate = TeamAnalyzer.analyze(roster)
        roster.append((request.secondIncomingID, second.candidate.features))
        let after = TeamAnalyzer.analyze(roster)
        func compare(_ before: TeamSnapshot, _ after: TeamSnapshot) -> ScoreBreakdown {
            TeamScorer.compare(before: before, after: after, profile: request.options.profile, evidence: readiness.evidence)
        }
        let firstScore = compare(comparison.baseline, intermediate)
        let validation: ValidationStatus = readiness.pending.isEmpty ? .local : .draft
        let choice = first.qualifiesAlone ? Recommendation(requestID: request.id, incoming: first.candidate.record,
            speciesID: first.candidate.speciesID, outgoingID: nil, before: comparison.baseline, after: intermediate,
            score: firstScore, validation: validation) : nil
        return TwoPickPlan(requestID: request.id, first: first.candidate.record, second: second.candidate.record,
                           firstID: request.incomingID, secondID: request.secondIncomingID, before: comparison.baseline,
                           intermediate: intermediate, after: after, firstScore: firstScore,
                           secondScore: compare(intermediate, after), score: compare(comparison.baseline, after),
                           validation: validation, firstChoice: choice)
    }
}

private struct RankedPair {
    let first, second, points: Int

    func matches(_ other: RankedPair, in picks: [Pick]) -> Bool {
        let a = picks[first].number, b = picks[second].number
        let x = picks[other.first].number, y = picks[other.second].number
        return (a == x && b == y) || (a == y && b == x)
    }
}

private struct Pick {
    let candidate: CompiledCandidate
    let addition: TwoPickScoring.Addition
    let number: Int?
    let points: Int
    private var fixed = Set<Rejection>()
    private var shared = Set<Rejection>()
    private var identity = Set<Rejection>()
    var qualifiesAlone: Bool { fixed.isEmpty && shared.isEmpty && identity.isEmpty }

    init(_ candidate: CompiledCandidate, request: RecommendationRequest, comparison: RecommendationEngine.Comparison,
         catalog: Catalog, scoring: TwoPickScoring) {
        self.candidate = candidate
        number = catalog.species[candidate.speciesID]?.num
        addition = TwoPickScoring.Addition(candidate.features)
        points = scoring.points(addition)
        if case .rejected(let reasons) = RecommendationEngine.eligibility(request, candidate: candidate, slot: nil,
                                                                          comparison: comparison, catalog: catalog) {
            for reason in reasons {
                switch reason {
                case .name, .pin, .species: identity.insert(reason)
                case .coverage, .teamRole, .candidateRole, .resistance, .fewerWeaknesses: shared.insert(reason)
                default: fixed.insert(reason)
                }
            }
        }
    }

    static func precedes(_ lhs: Pick, _ rhs: Pick) -> Bool {
        if lhs.points != rhs.points { return lhs.points > rhs.points }
        if lhs.candidate.speciesID != rhs.candidate.speciesID { return lhs.candidate.speciesID < rhs.candidate.speciesID }
        return lhs.candidate.record.id < rhs.candidate.record.id
    }

    /// Each build was already checked against the draft. Only Species Clause
    /// and nickname uniqueness can newly fail when the additions meet. Team
    /// coverage and roles are unions. A raw weakness count can never shrink
    /// by adding members, so a fewer-weaknesses request always fails both.
    func rejection(with other: Pick) -> (failures: Set<Rejection>, repairs: Set<Rejection>)? {
        if let number, number == other.number {
            return ([.team("Species Clause allows only one member with species number \(number).")], [])
        }
        if let nickname = candidate.record.set.nickname, !nickname.isEmpty, nickname == other.candidate.record.set.nickname {
            return ([.team("Each nickname must be unique.")], [])
        }
        var failures = fixed.union(other.fixed)
        failures.formUnion(shared.intersection(other.shared))
        // A pin, species choice and name search must describe the same set.
        // Two different relaxations can each restore a pair, e.g. clearing a
        // query for one partner or releasing a pin on the other.
        if !identity.isEmpty && !other.identity.isEmpty {
            var repairs = Set<Rejection>()
            if failures.isEmpty {
                if identity.count == 1 { repairs.formUnion(identity) }
                if other.identity.count == 1 { repairs.formUnion(other.identity) }
            }
            failures.formUnion(identity)
            failures.formUnion(other.identity)
            return (failures, repairs)
        }
        return failures.isEmpty ? nil : (failures, [])
    }
}
