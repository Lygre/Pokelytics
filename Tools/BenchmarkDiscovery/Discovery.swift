import Foundation
import PokelyticsCore

struct Scenario: Decodable {
    let id, family, style, seed, split, transform, evidence: String
    let parent: String?
    let anchors, pool, moves: [String]
    let size: Int
    let distinct: Bool
    let locks, imported: [Int]
}

extension Lab {
    func materialize(_ s: Scenario) throws -> Team {
        var team = Team(catalogRevision: catalog.revision)
        if let parent = s.parent {
            guard let r = fixtures.first(where: { $0.id == parent && $0.slug == s.family }) else { throw Failure(s.id) }
            let source = try root(r)
            team.members = s.imported.map { source.members[$0] }
        }
        team = appended(team, s.anchors)
        for i in s.locks { team.members[i].locked = true }
        if s.evidence == "typesOnly" { team.members[0].set = PokemonSet(species: team.members[0].set.species) }
        if s.evidence == "knownMoves" { team.members[0].set.nature = nil }
        let numbers = team.members.map { catalog.effectiveSpecies(for: $0.set)!.num }
        try check(team.members.count == s.size && Set(numbers).count == s.size, s.id + " invalid seed")
        try check(TeamValidator.issues(team, catalog: catalog).allSatisfy { $0.severity != .error }, s.id + " illegal seed")
        return team
    }

    func scenarios(_ split: String, _ ids: Set<String>) async throws {
        let all = try read([Scenario].self, output.appendingPathComponent("scenarios.json"))
        let selected = all.filter { $0.split == split && (ids.isEmpty || ids.contains($0.id)) }
        try check(!selected.isEmpty && (ids.isEmpty || selected.count == ids.count), "unknown scenario")
        for s in selected {
            let t = try materialize(s)
            let builds = s.pool.map { byID[$0]! }, c = subset(builds)
            let index = RecommendationIndex(catalog: c)
            var rule = Goal()
            rule.moves = s.moves
            rule.distinct = s.distinct
            let tier = RecommendationEvidence(rawValue: s.evidence)!
            var data: JSON = ["id":s.id,"split":s.split,"family":s.family,"size":s.size,"evidence":s.evidence,
                              "seed":s.seed,"locks":s.locks,"fields":t.members.map { ShowdownCodec.export($0.set,catalog:c) }]
            var timing: JSON = [:]
            if tier == .complete { data["export"] = ShowdownCodec.export(t, catalog:c) }
            if s.size == 6 {
                let start = now()
                let x = try await swaps(t,c:c,frozen:s.imported.count,additions:s.anchors,goal:rule,origin:t)
                timing["swapWithOracle"] = elapsed(start)
                data["swaps"] = x
                data["status"] = "verifiedSwapSet"
                data["bestGainQ"] = x["bestFixedDeltaQ"]
            } else {
                let start = now()
                let exact = exhaust(t, goal:rule, catalog:c, choices:builds, tier:tier)
                timing["oracle"] = elapsed(start)
                let request = RecommendationRequest(team:t)
                let singleStart = now()
                let report = try await RecommendationEngine.search(request, catalog:c, index:index)
                timing["recommendation"] = elapsed(singleStart)
                try check(report.readiness.evidence == tier, s.id + " tier \(report.readiness.evidence)")
                data["display"] = try ranking(report, exact:exact)
                data["exact"] = exact.summary
                data["bestGainQ"] = nullable(exact.best)
                data["status"] = exact.best == nil ? "impossibleRoot" : "feasible"
                data["deadEnds"] = exact.best == nil ? [] : exact.ids.filter { exact.after[$0] == nil }
                if let winner = exact.winners.first {
                    let full = appended(t,winner)
                    try check(score(t,full,tier) == exact.best, s.id + " compact mismatch")
                    if tier == .complete {
                        try legal(full, preserving:t)
                        data["exports"] = [ShowdownCodec.export(full,catalog:c)]
                    }
                }
                var plans = [JSON]()
                for width in s.size < 4 ? [1,12,24] : [0] {
                    let (result,ms) = try await plan(t,goal:rule,exact:exact,c:c,index:index,
                                                     width:width,tier:tier,auditFront:width == 12 || width == 0)
                    timing[width == 0 ? "finish" : "width\(width)"] = ms
                    plans.append(result)
                }
                data["plans"] = plans
                // Reverse catalog enumeration without changing member positions, pins or goal order.
                let rev = subset(builds.reversed())
                let reverseIndex = RecommendationIndex(catalog:rev)
                let reversed = try await RecommendationEngine.search(request,catalog:rev,index:reverseIndex)
                try check(report.ranked.map(\.incoming.id) == reversed.ranked.map(\.incoming.id), s.id + " enumeration order")
                let (other,_) = try await plan(t,goal:rule,exact:exact,c:rev,index:reverseIndex,width:12,tier:tier)
                let baseline = plans.count == 1 ? plans[0] : plans[1]
                for name in ["additions","gainQ","bestTies","rows","status"] {
                    let a = try JSONSerialization.data(withJSONObject:[baseline[name]!])
                    let b = try JSONSerialization.data(withJSONObject:[other[name]!])
                    try check(a == b,s.id + " reversed \(name)")
                }
                // These goals have no slot semantics. Preserve the same members and locks.
                var reverseTeam = t
                reverseTeam.members.reverse()
                let permuted = try await RecommendationEngine.search(RecommendationRequest(team:reverseTeam),catalog:c,index:index)
                try check(report.ranked.map(\.incoming.id) == permuted.ranked.map(\.incoming.id), s.id + " roster permutation")
                data["permutation"] = "catalog and position-neutral roster checked"
                if tier == .complete {
                    data["greedy"] = try await rollout(t,goal:rule,exact:exact,first:(request,report),
                                                       c:c,choices:builds,index:index)
                } else {
                    // A fresh single-add request can upgrade evidence after the first step.
                    data["greedy"] = ["status":"evidenceBoundary","gapQ":NSNull()] as JSON
                    let provisional = try AdaptiveEngine.singles(report,request:request,goals:.init(),catalog:c)
                    try check(!provisional.supported.contains(.speed) &&
                              (tier != .typesOnly || provisional.supported == [.defense]), s.id + " unavailable axis")
                    data["singleProjection"] = try projection(provisional,team:t,catalog:c,expand:true)
                }
            }
            try encode(data,to:output.appendingPathComponent(s.id+".scenario.json"))
            try encode(timing,to:output.appendingPathComponent(s.id+".timing.json"))
            note("scenario \(s.id) \(data["status"]!)")
        }
    }
}
