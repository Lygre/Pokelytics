import Foundation
import PokelyticsCore

/// Remove candidates in deterministic chunks and then singly. Keep a reduction
/// only when an independent exhaustive solve and both real searches still show
/// the same mechanism. No exclusions or changes are made to the app catalog.
extension Lab {
    func reduce(_ label: String, _ t: Team, _ g: Goal, _ choices: [CatalogSet]) async throws {
        let webs = label == "webs"
        let widths = webs ? [12,24] : [1,12]
        let reference = exhaust(t, goal:g, catalog:catalog, choices:choices)
        var attempts = 0
        func reproduce(_ builds: [CatalogSet]) async throws -> JSON? {
            attempts += 1
            guard builds.count >= 6 - t.members.count else { return nil }
            let c = subset(builds), index = RecommendationIndex(catalog:c)
            let x = exhaust(t,goal:g,catalog:c,choices:builds)
            guard x.best != nil else { return nil }
            if webs {
                // Preserve both reference ties, including both Clefable builds.
                guard x.winners == reference.winners else { return nil }
            } else {
                guard x.providers["haze"] == ["toxapex-haze"], x.ids.contains("toxapex-pool"),
                      x.after["toxapex-pool"] == nil else { return nil }
                let rank = try await RecommendationEngine.search(RecommendationRequest(team:t),catalog:c,index:index)
                guard rank.ranked.first?.incoming.id == "toxapex-pool" else { return nil }
            }
            let (a,_) = try await plan(t,goal:g,exact:x,c:c,index:index,width:widths[0])
            if webs && a["status"] as? String != "optimum" { return nil }
            if !webs && a["status"] as? String != "missedFeasible" { return nil }
            let (b,_) = try await plan(t,goal:g,exact:x,c:c,index:index,width:widths[1])
            if webs {
                guard b["status"] as? String == "shortfall", b["lostAllPaths"] as? Bool == true else { return nil }
            } else {
                guard b["gainQ"] is Int else { return nil }
            }
            return ["pool":builds.map(\.id), "exact":x.summary, "narrower":a, "wider":b,
                    "export": ShowdownCodec.export(t, catalog:c)]
        }
        var current = choices.sorted { $0.id < $1.id }
        guard var witness = try await reproduce(current) else {
            try encode(["status":"changed, re-evaluate original discrepancy"],to:output.appendingPathComponent(label+".reduction.json"))
            return
        }
        var steps = [current.count]
        var width = current.count / 2
        while width >= 1 {
            var i = 0
            while i < current.count {
                var trial = current
                trial.removeSubrange(i..<min(current.count,i+width))
                if let hit = try await reproduce(trial) {
                    current = trial
                    witness = hit
                    steps.append(current.count)
                    note("reduce \(label): \(current.count) remaining after \(attempts) trials")
                    if width == 1 { i = 0 }
                } else { i += width }
            }
            width /= 2
        }
        witness["attempts"] = attempts
        witness["sizes"] = steps
        witness["status"] = "one-deletion minimal for stated predicate"
        try encode(witness,to:output.appendingPathComponent(label+".reduction.json"))
    }

    func shrink() async throws {
        let all = try read([Scenario].self, output.appendingPathComponent("scenarios.json"))
        let s = all.first { $0.id == "adv-core-utility-04" }!
        var g = Goal()
        g.moves = s.moves
        try await reduce("haze", materialize(s), g, s.pool.map { byID[$0]! })
        let r = fixtures.first { $0.id == "core-webs-ho-b" }!
        try await reduce("webs", root(r), Goal(r), builds)
    }
}
