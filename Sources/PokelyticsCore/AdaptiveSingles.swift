import Foundation

extension AdaptiveEngine {
    /// Adapt the full Add or Swap report, preserving the request's immediate
    /// filters and Standard tie breaks. The additional requirements apply once,
    /// to the resulting roster. Keep current is a reference with no incoming set.
    public static func singles(_ report: SearchReport, request: RecommendationRequest,
                               goals: AdaptiveGoals, pins: [ThreatTarget] = [], catalog: Catalog) throws -> AdaptivePool {
        try singles(report, request: request, goals: goals, pins: pins, catalog: catalog, diagnose: true)
    }

    private static func singles(_ report: SearchReport, request: RecommendationRequest, goals: AdaptiveGoals,
                                pins: [ThreatTarget], catalog: Catalog, diagnose: Bool) throws -> AdaptivePool {
        try Task.checkCancellation()
        let team = request.team
        guard request.id == report.requestID, team.catalogRevision == catalog.revision else {
            throw RecommendationFailure.stale
        }
        guard goals.completion.fifth == CompletionSlot(), goals.completion.sixth == CompletionSlot() else {
            throw PlanError.invalidGoal("Choose Finish the Six or Plan the remaining slots for a fifth or sixth slot requirement.")
        }
        let context = try PlanContext(goals, pins: pins, tier: report.readiness.evidence, catalog: catalog,
                                      savedTeams: request.savedTeams, resolveAliases: request.options.scope != .catalog)
        let roster = context.original(team), original = PlanCounts(roster)
        var pool = AdaptivePool(sourceRequestID: request.id, team: team, context: context, original: original, readiness: report.readiness) { row, catalog in
            var result = team
            if !row.isCurrent {
                _ = try RecommendationEngine.apply(report.ranked[row.index], currentRequest: request, team: &result, catalog: catalog)
            }
            return result
        }
        guard !team.members.isEmpty else {
            pool.message = "Choose a favorite before comparing plans."
            return pool
        }
        let options = request.options
        // A cached Standard report can have fewer requirements than this projection.
        // Its candidates already satisfy the originating filters.
        let additional = goals.completion.requiredMatchupTests.subtracting(options.requiredMatchupTests)
        let matchups = try RequiredMatchups(additional, team: team, catalog: catalog)
        var excluded = [String: Int]()
        var keep = request.mode == .swap && options.reduceWeaknesses.isEmpty
            && report.currentPassesMatchups && matchups.passes(team.members.map(\.set))
            && options.requiredRoles.allSatisfy { original.confirmed.roles.contains($0) }
            && options.keepCoverage.allSatisfy { original.confirmed.coverage.contains($0) }
            && TeamValidator.issues(team, catalog: catalog).allSatisfy {
                $0.severity == .warning || report.readiness.pending.contains($0)
            }
            && original.meetsRequirements(context) && pool.acceptsCaps(original)
        func appendCurrent() {
            pool.append([], key: "keep-current", evidence: pool.baseline, points: 0, index: -1)
            keep = false
        }
        var cache = [String: PlanSource]()
        for (index, choice) in report.ranked.enumerated() {
            try Task.checkCancellation()
            let build = choice.incoming
            let source: PlanSource
            if let cached = cache[build.id] { source = cached }
            else {
                source = context.source(build)
                cache[build.id] = source
            }
            let outgoing = choice.outgoingID.flatMap { id in team.members.firstIndex { $0.id == id } }
            var after = roster
            if let outgoing { after[outgoing] = source } else { after.append(source) }
            let counts = PlanCounts(after)
            if !matchups.isEmpty {
                let failures = matchups.failures(after.map(\.record.set))
                for id in failures { excluded[RequiredMatchups.label(matchups.name(id)), default: 0] += 1 }
                guard failures.isEmpty else { continue }
            }
            guard counts.meetsRequirements(context), pool.acceptsCaps(counts), let points = choice.quarterPoints else { continue }
            if keep && points <= 0 { appendCurrent() }
            let alias = source.key == build.id ? "" : "|" + build.id
            let key = source.key + alias + (choice.outgoingID.map { "|" + $0.uuidString } ?? "")
            pool.append([source], key: key, evidence: counts.evidence(context), points: points,
                        index: index, outgoing: choice.outgoingID)
        }
        if keep { appendCurrent() }
        if pool.rows.isEmpty {
            pool.redundantCaps.removeAll()
            pool.message = report.ranked.isEmpty ? report.message : "No confirmed option meets all the requirements."
            if !report.ranked.isEmpty {
                let combined = try RequiredMatchups(options.requiredMatchupTests.union(additional), team: team, catalog: catalog)
                if !combined.isEmpty {
                    pool.message = combined.diagnose(pool.message ?? "", rejected: excluded.merging(report.exclusions, uniquingKeysWith: +))
                }
            }
            if diagnose {
                for change in goals.relaxations(catalog: catalog) {
                    let revised = try singles(report, request: request, goals: change.goals, pins: [], catalog: catalog, diagnose: false)
                    guard !revised.rows.isEmpty else { continue }
                    pool.repairs.append(AdaptiveRepair(id: change.id, title: change.title, count: revised.rows.count,
                                                       speciesCount: Set(revised.rows.map(\.speciesKey)).count, goals: change.goals))
                }
            }
        }
        return pool
    }
}
