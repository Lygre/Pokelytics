import Foundation
import PokelyticsCore

extension Lab {
    func production(_ ids: Set<String>) async throws {
        let selected = fixtures.filter { ids.isEmpty || ids.contains($0.id) }
        try check(!selected.isEmpty && (ids.isEmpty || selected.count == ids.count), "unknown production fixture")
        let firstID = "core-core-utility-b"
        for r in selected.filter({ $0.id == firstID }) + selected.filter({ $0.id != firstID }) {
            let id = r.id
            let base = try root(r)
            let structural = Goal(r), native = Goal(r, native: true)
            let start = now()
            let x = exhaust(base, goal: structural, catalog: catalog, choices: builds)
            let solveMS = elapsed(start)
            // Bind the pass to this invocation's independently verified controls.
            let path = output.appendingPathComponent(id + ".control.json")
            let control = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as! JSON
            try check(control["bestGainQ"] as? Int == x.best && control["tiedAdditions"] as? [[String]] == x.winners,
                      "\(id) unverified or stale controls")
            let y = r.resist.isEmpty && r.support == nil ? x :
                exhaust(base, goal: native, catalog: catalog, choices: builds)
            let request = RecommendationRequest(team: base)
            let t = now()
            let report = try await RecommendationEngine.search(request, catalog: catalog, index: index)
            let immediateMS = elapsed(t)
            let display = try ranking(report, exact: x)
            let nativeDisplay = try ranking(report, exact: y)
            let single = try AdaptiveEngine.singles(report, request: request, goals: .init(), catalog: catalog)
            try check(single.rows.map { $0.incoming[0].id } == report.ranked.map(\.incoming.id),
                      id + " adaptive single ordering")
            let trajectory = try await rollout(base, goal: structural, exact: x, first: (request, report),
                                              c: catalog, choices: builds, index: index)
            let journey = try await nativeJourney(r, base, y)
            var plans = [JSON](), times: JSON = ["oracle": solveMS, "recommendation": immediateMS]
            for width in [1, 12, 24] {
                let (result, ms) = try await plan(base, goal: native, exact: y, c: catalog, index: index, width: width)
                var plan = result
                if let additions = result["additions"] as? [String] {
                    let finished = appended(base, additions)
                    try check(structural.accepts(finished.members.map(\.set), additions: additions, catalog: catalog),
                              id + " native choice violates structural goal")
                }
                plan["structuralGapQ"] = loss(x.best, result["gainQ"] as? Int)
                plans.append(plan)
                times["width\(width)"] = ms
            }
            let oneStep = try projection(single, team: base, catalog: catalog, expand: true)
            var nativeSummary = y.summary
            nativeSummary["display"] = nativeDisplay
            nativeSummary["moves"] = native.moves
            nativeSummary["sixthResist"] = r.resist
            nativeSummary["partners"] = native.partners.sorted()
            let changed = x.ids.filter { x.after[$0] != y.after[$0] }
            nativeSummary["changedContinuations"] = changed.map { decision($0, y) }
            let data: JSON = ["id": id, "display": display, "singleProjection": oneStep, "greedy": trajectory,
                              "native": nativeSummary, "plans": plans, "journey": journey]
            try encode(data, to: output.appendingPathComponent(id + ".production.json"))
            try encode(times, to: output.appendingPathComponent(id + ".timing.json"))
            note("production \(id) visible \(display["first"]!) first gap \(display["firstRegretQ"]!) greedy \(trajectory["status"]!) plan gaps \(plans.map { $0["gapQ"]! })")
        }
    }
}
