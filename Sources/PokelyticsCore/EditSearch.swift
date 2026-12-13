import Foundation

public enum EditSearch {
    public static func quick(_ request: EditRequest, catalog: Catalog) async throws -> EditReport {
        var search = try EditEvaluation(request, catalog: catalog)
        if request.goal.gap(search.initial[0]) == 0 { return try search.finish(limits: "No changes needed.") }
        var lists: [[EditOption]] = []
        for member in search.unlocked {
            let pool = try search.options(for: member)
            for option in pool { try search.consider([option]) }
            let retained = search.shortlist(pool, limit: 12)
            search.progress.shortlisted += retained.count
            lists.append(retained)
        }
        search.progress.phase = "Checking pairs"
        for i in lists.indices {
            for j in lists.indices where j > i {
                for a in lists[i] {
                    for b in lists[j] { try search.consider([a, b]) }
                }
            }
        }
        return try search.finish(limits: "All single edits and bundles, then up to 12 choices per member for pairs (2,160 pairs maximum).")
    }

    /// Revalidate against the live request, including each slot's original value.
    /// UUID identity is intentional. Returning from A to B to A never revives A.
    public static func proposedTeam(for plan: EditPlan, current: EditRequest, team: Team, catalog: Catalog) throws -> Team {
        guard plan.requestID == current.id, current.team == team, !plan.edits.isEmpty,
              Set(plan.edits.map(\.memberID)).count == plan.edits.count else { throw EditError.stale }
        let search = try EditEvaluation(current, catalog: catalog)
        var result = team
        for edit in plan.edits {
            guard let i = team.members.firstIndex(where: { $0.id == edit.memberID }),
                  team.members[i].set == edit.original, current.permits(edit, catalog: catalog),
                  let rebuilt = MemberEdit(member: team.members[i], proposed: edit.proposed, catalog: catalog),
                  rebuilt.fields == edit.fields else { throw EditError.stale }
            result.members[i].set = edit.proposed
        }
        let fresh = try search.materialize(plan.edits)
        guard fresh.before == plan.before, fresh.after == plan.after,
              fresh.afterCount == plan.afterCount, fresh.beforeCount == plan.beforeCount,
              fresh.score == plan.score, fresh.warnings == plan.warnings else { throw EditError.stale }
        return result
    }
}

/// Per-request state is confined to one cancellable worker. The additive counts here
/// are numbers of distinct providers, never sums of single-edit team scores.
struct EditEvaluation {
    let request: EditRequest
    let catalog: Catalog
    let before: TeamReport
    let initial: [Int]
    let unlocked: [Member]
    let original: [UUID: MemberFeatures]
    let contributions: [UUID: [Int]]
    let started = ContinuousClock.now
    var best: [RankedEdits] = []
    var rejected = [String: Int]()
    var progress = SearchProgress()

    init(_ request: EditRequest, catalog: Catalog) throws {
        try Task.checkCancellation()
        try request.validate(catalog: catalog)
        self.request = request
        self.catalog = catalog
        let report = TeamReport.make(team: request.team, context: request.context, catalog: catalog)
        guard report.canSearch else { throw EditError.invalid("A scenario effect is unresolved. Return to base conditions.") }
        for goal in request.objectives {
            if case .attackers(let target) = goal.metric, report.threats[target]?.available != true {
                throw EditError.invalid("The selected opponent is unavailable. Choose a current set.")
            }
        }
        before = report
        initial = request.objectives.map { $0.count(in: report) }
        let members = request.team.members
        original = Dictionary(uniqueKeysWithValues: members.map { ($0.id, TeamAnalyzer.compile($0.set, catalog: catalog)) })
        contributions = Dictionary(uniqueKeysWithValues: members.map { member in
            (member.id, request.objectives.map { goal in
                guard goal.memberID == nil || goal.memberID == member.id else { return 0 }
                return EditGoal(metric: goal.metric, desired: 1, memberID: member.id).count(in: report)
            })
        })
        unlocked = members.filter { !$0.locked && !EditField.all.subtracting(request.protected[$0.id] ?? []).isEmpty }
            .sorted { ($0.set.species, $0.id.uuidString) < ($1.set.species, $1.id.uuidString) }
        progress.members = unlocked.count
        if unlocked.isEmpty { rejected["All members or fields are protected. Review protections."] = 1 }
        if request.allowed.isEmpty { rejected["Choose at least one kind of edit."] = 1 }
        if request.goal.gap(initial[0]) == 0 { rejected["The unchanged roster already meets the goal."] = 1 }
    }

    func counts(_ options: [EditOption]) -> [Int] {
        var result = initial
        for option in options {
            for i in result.indices { result[i] += option.counts[i] }
        }
        return result
    }

    func team(_ edits: [MemberEdit]) -> Team {
        var result = request.team
        for edit in edits {
            if let i = result.members.firstIndex(where: { $0.id == edit.memberID }) { result.members[i].set = edit.proposed }
        }
        return result
    }

    func ranking(_ options: [EditOption], gap: Int) -> EditRank {
        let snapshot = TeamAnalyzer.analyze(request.team.members.compactMap { member -> (UUID, MemberFeatures)? in
            let feature = options.first(where: { $0.edit.memberID == member.id })?.features ?? original[member.id]
            return feature.map { (member.id, $0) }
        })
        let score = TeamScorer.compare(before: before.base, after: snapshot, profile: request.profile)
        let extraLosses = TeamRole.allCases.filter { role in
            guard UtilityRole(rawValue: role.rawValue) == nil else { return false }
            guard let providers = before.roles[role], !providers.isEmpty else { return false }
            return providers.keys.allSatisfy { id in options.contains { $0.edit.memberID == id } }
                && !options.contains { $0.roles.contains(role) }
        }.count
        return EditRank(gap: gap, members: options.count, lost: score.lostSoleProviders + extraLosses,
                        fields: options.reduce(0) { $0 + $1.edit.fields.count }, points: score.quarterPoints,
                        key: options.map(\.edit.key).sorted().joined(separator: ";"))
    }

    func option(_ edit: MemberEdit) -> EditOption {
        let subteam = Team(members: [Member(id: edit.memberID, set: edit.proposed)])
        let report = TeamReport.make(team: subteam, context: request.context, catalog: catalog)
        let delta = request.objectives.enumerated().map { i, objective in
            objective.count(in: report) - (contributions[edit.memberID]?[i] ?? 0)
        }
        let speed = report.speeds[edit.memberID]?.effective
        let roles = Set(report.roles.compactMap { $0.value.isEmpty ? nil : $0.key })
        let features = TeamAnalyzer.compile(edit.proposed, catalog: catalog)
        let seed = EditRank(gap: 0, members: 1, lost: 0, fields: edit.fields.count, points: 0, key: edit.key)
        let preliminary = EditOption(edit: edit, features: features, counts: delta, roles: roles, speed: speed, rank: seed)
        let rank = ranking([preliminary], gap: request.goal.gap(initial[0] + delta[0]))
        return EditOption(edit: edit, features: features, counts: delta, roles: roles, speed: speed, rank: rank)
    }

    mutating func options(for member: Member) throws -> [EditOption] {
        let pool = try EditCandidates.generate(for: member, request: request, catalog: catalog)
        progress.generated += pool.count
        if pool.isEmpty { rejected["No permitted alternatives for \(before.base.names[member.id] ?? member.set.species).", default: 0] += 1 }
        return try pool.compactMap { edit in
            try Task.checkCancellation()
            let candidate = option(edit)
            guard candidate.speed != nil || request.context.scenario.speed[member.id] == nil else {
                rejected["The selected Speed modifiers no longer apply.", default: 0] += 1
                return nil
            }
            return candidate
        }
    }

    /// Keep repairs that don't improve the primary goal on their own.
    mutating func shortlist(_ pool: [EditOption], limit: Int) -> [EditOption] {
        let sorted = pool.sorted { $0.rank < $1.rank }
        guard sorted.count > limit else { return sorted }
        var buckets = request.objectives.enumerated().map { i, objective in
            sorted.filter { objective.decreasing ? $0.counts[i] < 0 : $0.counts[i] > 0 }
        }
        buckets.append(sorted.filter { $0.rank.lost == 0 })
        buckets.append(sorted)
        var result: [EditOption] = [], seen = Set<PokemonSet>()
        for i in sorted.indices {
            for bucket in buckets where i < bucket.count && result.count < limit {
                if seen.insert(bucket[i].edit.proposed).inserted { result.append(bucket[i]) }
            }
            if result.count == limit { break }
        }
        progress.pruned += pool.count - result.count
        return result
    }

    mutating func consider(_ options: [EditOption]) throws {
        try Task.checkCancellation()
        progress.evaluated += 1
        progress.depth = max(progress.depth, options.count)
        guard options.allSatisfy({ $0.speed != nil || request.context.scenario.speed[$0.edit.memberID] == nil }) else {
            rejected["The selected Speed modifiers no longer apply.", default: 0] += 1
            return
        }
        let values = counts(options)
        let gap = request.goal.gap(values[0])
        guard gap < request.goal.gap(initial[0]) else {
            rejected["No improvement over the current roster", default: 0] += 1
            return
        }
        for (i, requirement) in request.constraints.enumerated() where requirement.gap(values[i + 1]) != 0 {
            let label = requirement.label(catalog: catalog, trickRoom: request.context.scenario.trickRoom)
            rejected["\(label) · needs \(requirement.desired)", default: 0] += 1
            return
        }
        let ordered = options.map(\.edit).sorted { $0.key < $1.key }
        guard TeamValidator.issues(team(ordered), catalog: catalog).allSatisfy({ $0.severity == .warning }) else {
            rejected["Does not pass local checks", default: 0] += 1
            return
        }
        let rank = options.count == 1 ? options[0].rank : ranking(options, gap: gap)
        guard !best.contains(where: { $0.rank.key == rank.key }) else { return }
        if gap == 0, progress.firstResultSeconds == nil {
            let duration = started.duration(to: .now).components
            progress.firstResultSeconds = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
        }
        best.append(RankedEdits(edits: ordered, rank: rank))
        best.sort { $0.rank < $1.rank }
        if best.count > 5 { best.removeLast() }
    }

    func materialize(_ edits: [MemberEdit]) throws -> EditPlan {
        let proposed = team(edits)
        let issues = TeamValidator.issues(proposed, catalog: catalog)
        let after = TeamReport.make(team: proposed, context: request.context, catalog: catalog)
        let count = request.goal.count(in: after)
        guard issues.allSatisfy({ $0.severity == .warning }), after.canSearch,
              request.goal.gap(count) < request.goal.gap(initial[0]),
              request.constraints.allSatisfy({ $0.gap($0.count(in: after)) == 0 }) else { throw EditError.stale }
        let score = TeamScorer.compare(before: before.base, after: after.base, profile: request.profile)
        var warnings = issues.map(\.message)
        for role in TeamRole.allCases {
            let old = before.roles[role]?.count ?? 0, new = after.roles[role]?.count ?? 0
            if new < old { warnings.append("\(role.label) · \(old) → \(new)") }
        }
        return EditPlan(requestID: request.id, edits: edits, before: before, after: after,
                        beforeCount: initial[0], afterCount: count, score: score, warnings: warnings)
    }

    func finish(limits: String) throws -> EditReport {
        try Task.checkCancellation()
        let complete = best.filter { $0.rank.gap == 0 }
        let proposals = try (complete.isEmpty ? best : complete).map { try materialize($0.edits) }
        return EditReport(requestID: request.id, baseline: before,
                          results: complete.isEmpty ? [] : proposals, partials: complete.isEmpty ? proposals : [],
                          rejected: rejected, progress: progress, limits: limits)
    }
}
