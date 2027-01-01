import Foundation
import PokelyticsCore

extension Lab {
    /// One swap, or keep. Prove the permitted set by enumerating slots × catalog records
    /// directly. The ordered slot is part of identity, never a generated UUID.
    func swaps(_ six: Team, c: Catalog, frozen: Int, additions: [String], goal: Goal,
               origin: Team) async throws -> JSON {
        try check(six.members.count == 6, "keep only applies to six")
        let request = RecommendationRequest(team: six)
        let report = try await RecommendationEngine.search(request, catalog: c)
        let pool = try AdaptiveEngine.singles(report, request: request, goals: .init(), catalog: c)
        try check(pool.rows.filter(\.isCurrent).count == 1, "missing keep")
        var expected = [String:Int](), seen = [String:Int](), allowed = [String:Int]()
        var witness = [String:Team]()
        let before = TeamAnalyzer.analyze(six, catalog: c)
        func key(_ slot: Int, _ id: String) -> String { "\(slot+1)/\(id)" }
        func same(_ s: PokemonSet) -> PokemonSet {
            var value = ShowdownCodec.normalized(s, catalog: c)
            value.nickname = nil; value.shiny = nil; value.pokeball = nil
            return value
        }
        for (i, member) in six.members.enumerated() where !member.locked {
            let used = Set(six.members.indices.filter { $0 != i }.map { c.effectiveSpecies(for: six.members[$0].set)!.num })
            let oldSet = same(member.set)
            for next in c.sets where next.validated && !used.contains(c.effectiveSpecies(for: next.set)!.num) {
                if oldSet == same(next.set) { continue }
                var t = six
                t.members[i].set = next.set
                let action = key(i, next.id)
                let q = TeamScorer.compare(before: before, after: TeamAnalyzer.analyze(t, catalog: c)).quarterPoints
                expected[action] = q
                if i >= frozen {
                    var ids = additions
                    ids[i - frozen] = next.id
                    if goal.accepts(t.members.map(\.set), additions: ids, catalog: c) {
                        allowed[action] = q
                    }
                }
            }
        }
        for row in pool.rows where !row.isCurrent {
            let i = six.members.firstIndex { $0.id == row.outgoingID }!
            seen[key(i, row.incoming[0].id)] = row.quarterPoints
        }
        try check(seen == expected && pool.rows.count == expected.count + 1,
                  "swap identity/score mismatch \(seen.count)/\(expected.count) \(Set(seen.keys).symmetricDifference(expected.keys).sorted().prefix(4))")
        let baseline = score(origin, six)
        let keepPasses = goal.accepts(six.members.map(\.set), additions: additions, catalog: c)
        if keepPasses { allowed["keep"] = 0 }
        let best = allowed.values.max()
        let winners = allowed.keys.filter { allowed[$0] == best }.sorted()
        let unfiltered = max(0, expected.values.max() ?? 0)
        var choices = expected.filter { $0.value == unfiltered }.map(\.key)
        if unfiltered == 0 { choices.append("keep") }
        let wanted = Set(winners + choices)
        for row in pool.rows {
            let action = row.isCurrent ? "keep" :
                key(six.members.firstIndex { $0.id == row.outgoingID }!, row.incoming[0].id)
            if wanted.contains(action) {
                let t = try pool.proposed(row, team: six, catalog: c)
                try check(score(six, t) == row.quarterPoints, "swap proposal score")
                for i in six.members.indices where six.members[i].locked {
                    try check(t.members[i] == six.members[i], "broken swap lock")
                }
                witness[action] = t
            }
        }
        let bestTeam = winners.first.flatMap { witness[$0] }
        let actions = expected.keys.sorted().map { key in [key, String(expected[key]!), allowed[key] != nil ? "yes" : "no"] }
        return ["allPermitted": expected.count, "bestUnfilteredDeltaQ": unfiltered, "unfilteredTies": choices.sorted(),
                "fixedAndGoalSwaps": allowed.count - (keepPasses ? 1 : 0), "keepPasses": keepPasses,
                "keepGainQ": baseline, "bestFixedDeltaQ": nullable(best), "bestFixedTies": winners,
                "bestFixedGainQ": nullable(bestTeam.map { score(origin, $0) }),
                "exports": witness.keys.sorted().map { ShowdownCodec.export(witness[$0]!, catalog: c) },
                "actions": actions]
    }

    /// Always accept the exact first Builder row. Terminal goals are hidden from this API.
    func rollout(_ root: Team, goal: Goal, exact: Exact, first: (RecommendationRequest, SearchReport),
                 c: Catalog, choices: [CatalogSet], index: RecommendationIndex) async throws -> JSON {
        var team = root
        var steps = [JSON](), picks = [CatalogSet](), firstLoss: Int?, dead: Int?
        var prior = exact.best
        while team.members.count < 6 {
            let request = steps.isEmpty ? first.0 : RecommendationRequest(team: team)
            let report = steps.isEmpty ? first.1 : try await RecommendationEngine.search(request, catalog: c, index: index)
            guard let choice = report.ranked.first else {
                return ["status": "stopped", "steps": steps, "message": nullable(report.message), "gapQ": NSNull()]
            }
            let previous = team.members
            _ = try RecommendationEngine.apply(choice, currentRequest: request, team: &team, catalog: c)
            try check(team.members.dropLast().elementsEqual(previous) && team.members.last?.set == choice.incoming.set,
                      "Builder changed prefix")
            picks.append(choice.incoming)
            let remaining = picks.count == 1 ? nil :
                exhaust(root, goal: goal, catalog: c, choices: choices, committed: picks)
            let reachable = picks.count == 1 ? exact.after[choice.incoming.id] : remaining?.best
            if firstLoss == nil && prior != nil && (reachable == nil || reachable! < prior!) { firstLoss = team.members.count }
            if reachable == nil && dead == nil { dead = team.members.count }
            var step: JSON = ["slot": team.members.count, "pick": choice.incoming.id, "immediateQ": nullable(choice.quarterPoints),
                              "bestRemainingQ": nullable(reachable), "lostHereQ": loss(prior, reachable),
                              "candidates": report.ranked.count, "export": ShowdownCodec.export(team, catalog: c)]
            if let remaining, let best = remaining.winners.first {
                step["bestContinuation"] = best
            } else if picks.count == 1 {
                step["bestContinuation"] = nullable(exact.example[choice.incoming.id]?.filter { $0 != choice.incoming.id })
            }
            steps.append(step)
            prior = reachable
        }
        try legal(team, preserving: root)
        let ids = picks.map(\.id)
        let valid = goal.accepts(team.members.map(\.set), additions: ids, catalog: c)
        let q = score(root, team)
        try check(prior == (valid ? q : nil), "rollout terminal goal disagreement")
        let start = picks.first.flatMap { exact.after[$0.id] }
        return ["steps": steps, "status": valid ? outcome(exact.best, q) : "goalMiss",
                "additions": ids, "gainQ": q, "gapQ": valid ? loss(exact.best, q) : NSNull(),
                "laterGapQ": valid ? loss(start, q) : NSNull(), "firstIrreversibleSlot": nullable(firstLoss),
                "deadEndSlot": nullable(dead), "export": ShowdownCodec.export(team, catalog: c)]
    }

    /// Follow the existing core journey's explicit partner and Rain exception. Commit
    /// only the fifth on a copy, then test sixth-slot search against the same goals.
    func nativeJourney(_ row: Fixture, _ base: Team, _ exact: Exact) async throws -> JSON {
        let c = catalog, rule = Goal(row, native: true)
        var team = base
        let anchor = row.variant == "B" ? try BuildAnchor(team: base, memberID: base.members[0].id, policy: .exact, catalog: c) : nil
        var goals = rule.adaptive()
        var matchStatus = "not requested"
        if row.features.contains("Required matchup test") {
            var speed = MatchupRule(kind: .speed)
            speed.subject = team.members[0].set.species
            speed.benchmark = row.slug == "screens-ho" ? 420 : 100
            let test = MatchupTest(name: "Speed", rule: speed)
            team.matchupTests = [test]
            goals.completion.requiredMatchupTests = [test.id]
            try check(MatchupEvaluator(catalog: c).evaluate(test, in: team).status == .pass, row.id + " speed")
            matchStatus = "pass, fixed slot 1 over \(speed.benchmark!)"
        }
        var committed = [CatalogSet](), overrides = [String]()
        while team.members.count < 4 {
            let request = RecommendationRequest(team: team)
            let search = try await RecommendationEngine.search(request, catalog: c, index: index)
            guard let first = search.ranked.first else { throw Failure("no early choice \(row.id)") }
            var id = committed.isEmpty ? row.support ?? first.incoming.id : first.incoming.id
            if row.slug == "standard-rain" && first.speciesID == "zapdos" && !first.incoming.set.moves.contains("thunder") {
                id = "zapdos-rain"
            }
            if id != first.incoming.id { overrides.append(first.incoming.id + " -> " + id) }
            guard let choice = search.ranked.first(where: { $0.incoming.id == id }) else { throw Failure(id + " unavailable") }
            _ = try RecommendationEngine.apply(choice, currentRequest: request, team: &team, catalog: c)
            committed.append(choice.incoming)
        }
        var finish = [JSON](), solutions = [Team](), finalIDs = [String]()
        for size in [4, 5] {
            let oracle = exhaust(base, goal: rule, catalog: c, choices: builds, committed: committed)
            let request = CompletionRequest(team: team, constraints: goals.completion, anchor: anchor)
            let result = try await CompletionEngine.search(request, catalog: c, index: index)
            let pool = try AdaptiveEngine.finishes(result, goals: goals)
            try check(result.ranked.count == pool.rows.count && pool.rows.count == oracle.feasible,
                      "\(row.id) size \(size) pair count \(result.ranked.count) adapted \(pool.rows.count) expected \(oracle.feasible)")
            guard let leader = pool.rows.first else {
                try check(oracle.best == nil, "\(row.id) missed exact finish")
                return ["status": "stopped", "size": size, "reason": nullable(result.message),
                        "committed": committed.map(\.id), "gapQ": NSNull()]
            }
            let pair = result.ranked[leader.index]
            let preview = try result.preview(pair)
            let resolved = try pool.proposed(leader, team: team, catalog: c)
            try legal(resolved, preserving: base)
            let q = score(base, resolved)
            let ties = Set(pool.rows.prefix { $0.quarterPoints == leader.quarterPoints }.map(identity))
            try check(q == oracle.best && ties == Set(oracle.winners) && preview.score.quarterPoints == leader.quarterPoints,
                      "\(row.id) Finish the Six \(size) discrepancy")
            finalIDs = committed.map(\.id) + leader.incoming.map(\.id)
            try check(rule.accepts(resolved.members.map(\.set), additions: finalIDs, catalog: c), row.id + " goals")
            if let anchor { try check(anchor.matches(resolved, catalog: c), "favorite changed") }
            solutions.append(resolved)
            var entry: JSON = ["size": size, "committed": committed.map(\.id), "examined": result.evaluatedPairs,
                               "eligible": result.eligiblePairs, "bestGainQ": q, "rootGapQ": loss(exact.best, q),
                               "tiedTails": oracle.winners, "selected": leader.incoming.map(\.id),
                               "export": ShowdownCodec.export(resolved, catalog: c)]
            if size == 5 || row.id == "core-core-utility-b" {
                entry["projection"] = try projection(pool, team: team, catalog: c, expand: pool.rows.count <= 200)
            }
            finish.append(entry)
            if size == 4 {
                try result.apply(pair, currentRequest: request, team: &team, catalog: c, firstOnly: true)
                committed.append(pair.first!)
            }
        }
        try check(score(base, solutions[0]) == score(base, solutions[1]), "fifth lost original finish")
        let final = solutions[1]
        let text = try restore(final, label: row.id, file: output.appendingPathComponent("native.tmp"))
        try FileManager.default.removeItem(at: output.appendingPathComponent("native.tmp"))
        let swap = try await swaps(final, c: c, frozen: row.members, additions: finalIDs, goal: Goal(row), origin: base)
        return ["status": "completed", "finishMoves": row.finishMoves, "overrides": overrides, "matchup": matchStatus,
                "finish": finish, "additions": finalIDs, "gainQ": score(base, final), "export": text,
                "gapQ": loss(exact.best, score(base, final)), "swaps": swap]
    }
}
