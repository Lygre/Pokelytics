import Foundation
import PokelyticsCore

/// Independent of Core's internal ranking and incremental scoring. Compare points
/// in reverse order directly so even Int.min can be compared without negation.
package struct ReferenceRank: Codable, Hashable, Comparable, Sendable {
    package let gap, members, lost, fields, points: Int
    package let key: String

    package init(gap: Int, members: Int, lost: Int, fields: Int, points: Int, key: String) {
        self.gap = gap
        self.members = members
        self.lost = lost
        self.fields = fields
        self.points = points
        self.key = key
    }

    package static func < (lhs: Self, rhs: Self) -> Bool {
        let a = (lhs.gap, lhs.members, lhs.lost, lhs.fields)
        let b = (rhs.gap, rhs.members, rhs.lost, rhs.fields)
        if a != b { return a < b }
        if lhs.points != rhs.points { return lhs.points > rhs.points }
        return lhs.key < rhs.key
    }
}

enum ReferenceError: Error {
    case invalid(String)
    case discrepancy(String)
    case stop(String)
}

/// Goal evaluation counts each UUID once, regardless of the number of moves or
/// ability sources supplying the same role. Weakness is the only upper bound.
private extension EditGoal {
    func provided(by id: UUID, in report: TeamReport) -> Bool {
        if let memberID, id != memberID { return false }
        switch metric {
        case .attackers(let target): return report.threats[target]?.attackerIDs.contains(id) == true
        case .resistance(let type): return (report.defense[type]?.multipliers[id] ?? 1) < 1
        case .weakness(let type): return (report.defense[type]?.multipliers[id] ?? 1) > 1
        case .role(let role): return report.roles[role]?[id]?.isEmpty == false
        case .speed(let benchmark):
            guard let speed = report.speeds[id]?.effective else { return false }
            return report.context.scenario.trickRoom ? speed < benchmark : speed > benchmark
        }
    }
}

extension EditGoal {
    var isUpperBound: Bool {
        if case .weakness = metric { return true }
        return false
    }

    func deficit(_ count: Int) -> Int {
        max(0, isUpperBound ? count - desired : desired - count)
    }
}

struct ReferenceEvidence {
    let request: EditRequest
    let catalog: Catalog
    let before: TeamReport
    let goals: [EditGoal]
    let initial: [Int]
    var initialGap: Int { request.goal.deficit(initial[0]) }

    init(_ request: EditRequest, catalog: Catalog) throws {
        let team = request.team
        guard team.catalogRevision == catalog.revision, request.analysisRevision == AnalysisContext.version else {
            throw ReferenceError.invalid("revision mismatch")
        }
        // Validate before building any ID-indexed maps, including those in reports.
        if let issue = TeamValidator.issues(team, catalog: catalog).first(where: { $0.severity != .warning }) {
            throw ReferenceError.invalid(issue.message)
        }
        let ids = Set(team.members.map(\.id))
        guard Set(request.movePool.keys).isSubset(of: ids),
              Set(request.protected.keys).isSubset(of: ids),
              request.protected.values.allSatisfy({ $0.isSubset(of: EditField.all) }),
              Set(request.context.scenario.speed.keys).isSubset(of: ids) else {
            throw ReferenceError.invalid("unknown member or field")
        }
        let goals = [request.goal] + request.constraints
        for goal in goals {
            let maximum = goal.memberID == nil ? team.members.count : 1
            guard (0...maximum).contains(goal.desired), goal.memberID.map(ids.contains) ?? true else {
                throw ReferenceError.invalid("invalid goal count or member")
            }
            switch goal.metric {
            case .speed(let value) where !(1...10_000).contains(value):
                throw ReferenceError.invalid("invalid speed")
            case .attackers(let target) where !request.context.targets.contains(target):
                throw ReferenceError.invalid("missing target")
            default: break
            }
        }
        let before = TeamReport.make(team: team, context: request.context, catalog: catalog)
        guard before.canSearch else { throw ReferenceError.invalid("blocked context") }
        self.request = request
        self.catalog = catalog
        self.before = before
        self.goals = goals
        initial = Self.counts(goals, in: before)
    }

    static func counts(_ goals: [EditGoal], in report: TeamReport) -> [Int] {
        goals.map { goal in report.team.members.count { goal.provided(by: $0.id, in: report) } }
    }

    /// Compute envelopes only from full reports. Verify that replacing this
    /// member alone gives the same totals as exchanging its provider bits.
    func vector(for id: UUID, in report: TeamReport) throws -> [Int] {
        let counts = Self.counts(goals, in: report)
        return try goals.enumerated().map { i, goal in
            let value = goal.provided(by: id, in: report) ? 1 : 0
            let old = goal.provided(by: id, in: before) ? 1 : 0
            guard counts[i] == initial[i] - old + value else {
                throw ReferenceError.discrepancy("non-additive objective \(i)")
            }
            return value
        }
    }

    /// Only this routine can admit a roster to the answer set. Every result
    /// comes from the joint roster's full evidence, including the loss ledger.
    func evaluate(_ team: Team, predicted: [Int]? = nil, plan: EditPlan? = nil) throws -> ReferenceRank? {
        var reconstructed = request.team
        guard team.members.count == reconstructed.members.count else { throw EditError.stale }
        var keys: [String] = []
        var fieldCount = 0
        for (i, member) in team.members.enumerated() where member.set != request.team.members[i].set {
            guard let change = change(from: request.team.members[i], to: member.set) else {
                throw ReferenceError.discrepancy("illegal projection for \(member.id)")
            }
            reconstructed.members[i].set = member.set
            keys.append(change.key)
            fieldCount += change.fields.count
        }
        guard reconstructed == team else { throw ReferenceError.discrepancy("roster identity changed") }
        guard !keys.isEmpty, TeamValidator.issues(team, catalog: catalog).allSatisfy({ $0.severity == .warning }) else {
            return nil
        }
        let after = TeamReport.make(team: team, context: request.context, catalog: catalog)
        guard after.canSearch else { return nil }
        for (old, new) in zip(request.team.members, team.members) where old != new {
            guard speedAllowed(new.id, in: after) else { return nil }
        }
        let counts = Self.counts(goals, in: after)
        if let predicted, predicted != counts { throw ReferenceError.discrepancy("provider vector drift") }
        let gap = request.goal.deficit(counts[0])
        guard gap < initialGap, goals.indices.dropFirst().allSatisfy({ goals[$0].deficit(counts[$0]) == 0 }) else {
            return nil
        }
        let score = TeamScorer.compare(before: before.base, after: after.base, profile: request.profile)
        let base = before.base.roles.count { !$1.isEmpty && after.base.roles[$0]?.isEmpty != false }
        let contextual = before.roles.count { !$1.isEmpty && after.roles[$0]?.isEmpty != false }
        let rank = ReferenceRank(gap: gap, members: keys.count,
                                 lost: score.lostSoleProviders - base + contextual,
                                 fields: fieldCount, points: score.quarterPoints,
                                 key: keys.sorted().joined(separator: ";"))
        if let plan {
            guard rank.key == plan.id, rank.fields == plan.fieldCount, rank.members == plan.edits.count,
                  plan.before == before, plan.after == after, plan.score == score,
                  plan.beforeCount == initial[0], plan.afterCount == counts[0] else {
                throw ReferenceError.discrepancy("plan evidence differs for \(plan.id)")
            }
        }
        return rank
    }

    func speedAllowed(_ id: UUID, in report: TeamReport) -> Bool {
        request.context.scenario.speed[id] == nil || report.speeds[id]?.effective != nil
    }
}

extension ReferenceResult {
    /// Return the actual emission order. An incomplete traversal with complete
    /// domains can still verify structural, legality and ordering invariants.
    package func validate(_ report: EditReport, request: EditRequest, catalog: Catalog) throws -> [ReferenceRank] {
        let evidence = try ReferenceEvidence(request, catalog: catalog)
        let plans = report.results + report.partials
        guard report.requestID == request.id, evidence.before == report.baseline,
              plans.count <= 5, report.results.isEmpty || report.partials.isEmpty,
              Set(plans.map(\.id)).count == plans.count else {
            throw ReferenceError.discrepancy("mixed, duplicate or stale report")
        }
        if evidence.initialGap == 0 && plans.isEmpty { return [] }
        guard proof.domainsComplete else { throw ReferenceError.stop("domain incomplete") }
        let ranks: [ReferenceRank] = try plans.map { plan in
            let team = try EditSearch.proposedTeam(for: plan, current: request, team: request.team, catalog: catalog)
            guard team.members.allSatisfy({ domains[$0.id]?.contains($0.set) == true }),
                  let rank = try evidence.evaluate(team, plan: plan),
                  (rank.gap == 0) == !report.results.isEmpty,
                  !proof.fullRanks || (rank.gap == 0 ? complete : partial).contains(rank) else {
                throw ReferenceError.discrepancy("out of domain, wrong class or rank for \(plan.id)")
            }
            return rank
        }
        guard ranks == ranks.sorted() else { throw ReferenceError.discrepancy("emission order differs") }
        return ranks
    }
}
