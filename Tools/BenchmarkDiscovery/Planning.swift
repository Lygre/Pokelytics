import Foundation
import PokelyticsCore

/// A pool is measured before diagnostics. All keys in deterministic reports omit transient handles.
func identity(_ row: PlanRow) -> [String] { row.incoming.map(\.id).sorted() }
func loss(_ best: Int?, _ attained: Int?) -> Any {
    guard let best, let attained else { return NSNull() }
    return best - attained
}
func outcome(_ optimum: Int?, _ actual: Int?) -> String {
    guard let optimum else { return "impossibleRoot" }
    guard let actual else { return "missedFeasible" }
    return actual == optimum ? "optimum" : "shortfall"
}
func decision(_ id: String, _ x: Exact) -> JSON {
    ["id": id, "immediateQ": nullable(x.immediate[id]), "bestAfterQ": nullable(x.after[id]),
     "regretQ": nullable(x.loss(id)), "witness": nullable(x.example[id]),
     "status": x.best == nil ? "impossibleRoot" : x.after[id] == nil ? "deadEnd" :
        x.loss(id) == 0 ? "optimumReachable" : "irreversibleLoss"]
}

func projectionSpeeds(_ team: Team, catalog: Catalog) -> [Int] {
    team.members.compactMap { SpeedAnalyzer.defaultLine(set: $0.set, catalog: catalog).effective }.sorted(by: >)
}

/// An all-pairs test on small pools checks vector membership including ties.
/// The four absolute axes are derived from expanded evidence again on diagnostic runs.
func projection(_ pool: AdaptivePool, team: Team, catalog: Catalog, expand: Bool) throws -> JSON {
    let axes = pool.supported
    if pool.rows.isEmpty || axes.isEmpty { return ["axes": axes.map(\.rawValue), "rows": 0] }
    let front = try pool.frontier(axes: axes)
    var groups = [PlanVector: [String]]()
    for row in pool.rows {
        guard let vector = row.vector(axes: axes) else { throw Failure("missing vector") }
        groups[vector, default: []].append(row.key)
        if expand {
            let t = try pool.proposed(row, team: team, catalog: catalog)
            let snapshot = TeamAnalyzer.analyze(t, catalog: catalog)
            let speeds = projectionSpeeds(t, catalog: catalog)
            let expected = axes.compactMap { axis -> Int? in
                switch axis {
                case .defense: return -snapshot.defense.values.reduce(0) { $0 + $1.risk }
                case .coverage: return snapshot.offense.values.reduce(0) { $0 + $1.quarterPoints }
                case .roles: return snapshot.roles.values.reduce(0) { $0 + min($1.count, 2) }
                case .speed: return speeds.count == t.members.count && speeds.count >= 2 ? speeds[1] : nil
                case .threats: return nil
                }
            }
            try check(expected == vector.values, "expanded vector \(expected) vs \(vector.values)")
        }
    }
    let vectors = Array(groups.keys)
    // Every omitted vector needs a dominating survivor. No survivors may dominate one another.
    func above(_ a: PlanVector, _ b: PlanVector) -> Bool {
        a != b && zip(a.values, b.values).allSatisfy { $0.0 >= $0.1 }
    }
    let domain = vectors.count <= 600 ? vectors : front.vectors
    let expected = Set(vectors.filter { v in !domain.contains { above($0, v) } })
    try check(expected == Set(front.vectors) && front.vectors.count == expected.count && groups.count == front.groups.count,
              "frontier membership")
    for (v, keys) in groups {
        try check(front.groups[v]?.map(\.key) == keys.sorted(), "lost vector tie \(v)")
    }
    let cards = front.explore()
    try check(cards.allSatisfy { expected.contains($0.vector(axes: axes)!) }, "Explore off frontier")
    var record: JSON = ["axes": axes.map(\.rawValue), "rows": pool.rows.count, "frontierRows": front.count,
                        "vectors": expected.count, "explore": cards.map(\.key),
                        "members": front.vectors.map { v in ["vector": v.values, "keys": groups[v]!.sorted()] as JSON }]
    if pool.readiness.evidence == .complete && axes.count >= 2 {
        let prior = try PreferencePosterior(axes: axes)
        let candidates = front.vectors.map { PreferenceCandidate(key: groups[$0]!.min()!, vector: $0) }
        let chosen = prior.leaders(candidates).map(\.key)
        try check(!chosen.isEmpty && prior.mean.allSatisfy { abs($0 - 1 / Double(axes.count)) < 1e-9 },
                  "preference prior changed")
        record["forYouNoAnswers"] = chosen
    } else { record["forYouNoAnswers"] = NSNull() }
    return record
}

extension Lab {
    func plan(_ team: Team, goal: Goal, exact: Exact, c: Catalog, index: RecommendationIndex,
              width: Int, tier: RecommendationEvidence = .complete, auditFront: Bool = false,
              absoluteFrom: Team? = nil, anchor: BuildAnchor? = nil) async throws -> (JSON, Double) {
        let goals = goal.adaptive()
        let request = CompletionRequest(team: team, constraints: goals.completion, anchor: anchor)
        let start = now()
        let pool: AdaptivePool
        var evaluated = 0
        if team.members.count <= 3 {
            pool = try await AdaptiveEngine.bounded(request, goals: goals, catalog: c, index: index, width: width)
            evaluated = pool.bounds!.examined
        } else {
            let solved = try await CompletionEngine.search(request, catalog: c, index: index)
            pool = try AdaptiveEngine.finishes(solved, goals: goals)
            evaluated = solved.evaluatedPairs
        }
        let duration = elapsed(start)
        let reference = absoluteFrom ?? team
        try check(pool.readiness.evidence == tier, "evidence \(pool.readiness.evidence) vs \(tier)")
        let top = pool.rows.first
        let leader = top.map { $0.incoming.map(\.id) }
        let optimal = Set(exact.winners)
        var bestTies = Set<[String]>()
        var present = Set<[String]>()
        var prefix = Set<[String]>()
        for row in pool.rows {
            if row.quarterPoints == top?.quarterPoints { bestTies.insert(identity(row)) }
            if row.quarterPoints == exact.best || team.members.count >= 4 {
                if optimal.contains(identity(row)) { present.insert(identity(row)) }
            }
            if let b = pool.bounds, prefix.count < b.cores {
                prefix.insert(row.incoming.prefix(4-team.members.count).map(\.id).sorted())
            }
        }
        var value: Int?
        var output: JSON = ["width": nullable(pool.bounds?.width), "examined": evaluated,
                            "skipped": pool.bounds?.skipped ?? 0, "retainedCores": pool.bounds?.cores ?? 0,
                            "rows": pool.rows.count, "additions": nullable(leader),
                            "bestTies": bestTies.sorted { $0.lexicographicallyPrecedes($1) },
                            "optimaPresent": present.sorted { $0.lexicographicallyPrecedes($1) },
                            "prefixesWithResults": prefix.sorted { $0.lexicographicallyPrecedes($1) },
                            "reason": nullable(pool.message), "evidence": tier.rawValue]
        if let top, let leader {
            let proposed = try pool.proposed(top, team: team, catalog: c)
            try check(proposed.members.count == 6 && proposed.members.prefix(team.members.count).elementsEqual(team.members),
                      "prefix changed or incomplete plan")
            try check(goal.accepts(proposed.members.map(\.set), additions: leader, catalog: c), "plan violates hard goal")
            try check(score(team, proposed, tier) == top.quarterPoints, "PlanCounts vs TeamScorer")
            let q = score(reference, proposed, tier)
            try check(exact.best != nil && q <= exact.best!, "planner beat exhaustive optimum \(q), \(String(describing: exact.best))")
            try check((q == exact.best) == optimal.contains(leader.sorted()), "tied identity mismatch")
            value = q
            if tier == .complete {
                try legal(proposed, preserving: team)
                output["export"] = ShowdownCodec.export(proposed, catalog: c)
            }
        }
        if pool.bounds == nil {
            try check(value == exact.best && optimal == bestTies && pool.rows.count == exact.feasible,
                      "finish mismatch, Swift \(pool.rows.count) exact \(exact.feasible), values \(String(describing:value)) \(String(describing:exact.best))")
        }
        output["gainQ"] = nullable(value)
        output["gapQ"] = loss(exact.best, value)
        output["status"] = outcome(exact.best, value)
        // Enumerate every assignment of fifth/sixth on every optimal roster, independently.
        // Existence of one compatible assignment is sufficient to refute a pruning diagnosis.
        if let b = pool.bounds, !optimal.isEmpty {
            var routes = Set<[String]>()
            let source = Dictionary(uniqueKeysWithValues:c.sets.map { ($0.id,$0.set) })
            for winner in optimal {
                for fifth in winner {
                    for sixth in winner where fifth != sixth {
                        if !goal.resist.isEmpty {
                            let types = c.effectiveSpecies(for:source[sixth]!)!.types
                            if goal.resist.contains(where: { $0.effectiveness(against:types) >= 1 }) { continue }
                        }
                        routes.insert(winner.filter { $0 != fifth && $0 != sixth })
                    }
                }
            }
            try check(!routes.isEmpty, "missing legal path to oracle winner")
            let surviving = routes.intersection(prefix)
            output["optimalPrefixes"] = routes.sorted { $0.lexicographicallyPrecedes($1) }
            output["observedOptimalPrefixes"] = surviving.sorted { $0.lexicographicallyPrecedes($1) }
            if b.cores > 0 && b.skipped > 0 && prefix.count == b.cores && present.isEmpty && surviving.isEmpty {
                output["lostAllPaths"] = true
            }
        }
        if auditFront {
            output["projection"] = try projection(pool, team: team, catalog: c, expand: pool.rows.count <= 200)
        }
        return (output, duration)
    }

    func ranking(_ report: SearchReport, exact: Exact) throws -> JSON {
        let ranked = report.ranked
        try check(ranked.count == exact.ids.count && Set(ranked.map(\.incoming.id)) == Set(exact.ids),
                  "catalog vs recommendation candidates \(ranked.count) vs \(exact.ids.count) \(report.exclusions)")
        for choice in ranked {
            try check(choice.quarterPoints == exact.immediate[choice.incoming.id], "immediate \(choice.incoming.id)")
        }
        try check(ranked.map { $0.score.quarterPoints } == ranked.map { $0.score.quarterPoints }.sorted(by: >),
                  "ranking worsened")
        let raw = ranked.prefix(3).map(\.incoming.id)
        let visible = report.groups.prefix(3).compactMap { $0.choices.first?.incoming.id }
        let best = visible.compactMap { exact.after[$0] }.max()
        let first = visible.first
        try check(raw.first == first, "group displaced Builder")
        return ["rawTop3": raw, "visible": visible.map { decision($0, exact) },
                "first": nullable(first), "firstRegretQ": nullable(first.flatMap { exact.loss($0) }),
                "top3RegretQ": loss(exact.best, best), "bestVisibleAfterQ": nullable(best),
                "immediateMaximizers": exact.maxima, "status": nullable(first.map { decision($0, exact)["status"]! }),
                "groups": report.groups.count, "rankedCount": ranked.count, "evidence": report.readiness.evidence.rawValue]
    }
}
