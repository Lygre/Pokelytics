import Foundation
import PokelyticsCore

extension Lab {
    func probes() async throws {
        let c = catalog
        func row(_ name: String) -> Fixture { fixtures.first { $0.id == "core-" + name }! }
        func team(_ name: String) throws -> Team { try root(row(name)) }
        func save(_ id: String, _ result: JSON) throws {
            try encode(result, to: output.appendingPathComponent("\(id).probe.json"))
            note("probe " + id)
        }
        func solve(_ t: Team, _ g: Goal, _ pool: [CatalogSet]? = nil) throws -> (Exact, JSON) {
            let x = exhaust(t, goal: g, catalog: c, choices: pool ?? builds)
            var data = x.summary
            data["providers"] = x.providers
            data["immediate"] = x.maxima.map { decision($0, x) }
            if let winner = x.winners.first {
                let full = appended(t, winner)
                try legal(full, preserving: t)
                try check(g.accepts(full.members.map(\.set), additions: winner, catalog: c) && score(t, full) == x.best,
                          "probe expanded score or goal")
                data["export"] = ShowdownCodec.export(full, catalog: c)
            }
            return (x, data)
        }

        let utility = try team("core-utility-b")
        let haze = Goal(row("core-utility-b"))
        let (h, record) = try solve(utility, haze)
        try check(h.providers["haze"] == ["toxapex-haze"] && h.best == 63 && h.winners.count == 4 &&
                  h.maxima == ["quaquaval-spin", "tentacruel-spin"] && h.immediate["quaquaval-spin"] == 36 &&
                  h.after["quaquaval-spin"] == 41 && h.after["tentacruel-spin"] == 28 &&
                  h.after["toxapex-pool"] == nil, "Haze discrimination")
        let excluded = builds.filter { $0.id != "toxapex-haze" }
        let (empty, emptyData) = try solve(utility, haze, excluded)
        let forced = exhaust(utility, goal: haze, catalog: c, choices: builds, committed: [byID["toxapex-pool"]!])
        try check(empty.feasible == 0 && forced.best == nil && forced.ids.contains("toxapex-haze") == false, "wrong Toxapex")
        var exclude = haze.adaptive()
        exclude.completion.excludedSets.insert("toxapex-haze")
        var force = haze.adaptive()
        force.requiredBuilds = ["toxapex-pool"]
        var missing = haze.adaptive()
        missing.requiredBuilds = ["absent-chansey-control"]
        func negative(_ goals: AdaptiveGoals) async throws -> JSON {
            let request = CompletionRequest(team: utility, constraints: goals.completion)
            let p = try await AdaptiveEngine.bounded(request, goals: goals, catalog: c, index: index)
            try check(p.rows.isEmpty, "unexpected feasible negative")
            return ["examined": p.bounds!.examined, "message": nullable(p.message)]
        }
        let refused = try await negative(missing)
        try check(refused["examined"] as? Int == 0, "unavailable goal was searched")
        let stopped = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await AdaptiveEngine.bounded(CompletionRequest(team: utility), goals: .init(), catalog: c, index: index)
        }
        stopped.cancel()
        do { _ = try await stopped.value; throw Failure("cancelled plan returned a pool") }
        catch is CancellationError {}
        try save("haze", ["control":record, "excluded":emptyData, "excludedSearch":try await negative(exclude),
                          "forcedPool":forced.summary, "forcedSearch":try await negative(force),
                          "unavailableGoal":refused, "stopped":"CancellationError, explicit pre-cancel, no score",
                          "deadEnd":decision("toxapex-pool", h)])
        let a = try team("hazard-stack-a"), b = try team("hazard-stack-b")
        var single = a
        single.members[0].set.moves[3] = "spikes"
        let original = try root(row("hazard-stack-b"), local: true)
        let hazards = Goal(row("hazard-stack-a"))
        let (ha, va) = try solve(a, hazards), (hb, vb) = try solve(b, hazards)
        let (_, one) = try solve(single, hazards), (_, old) = try solve(original, hazards)
        try check(ha.feasible == 853344 && hb.feasible == 4029673, "Hazard Stack counts")
        var separate = hazards
        separate.distinct = true
        let (_, split) = try solve(a, separate)
        try save("hazard", ["a":va, "changeOnlyFourthMove":one, "b":vb, "localB":old,
                            "distinctProvidersA":split, "sameFirstAsB":single.members[0].set == b.members[0].set])

        let sand = try team("standard-sand-a")
        let separated = ["toxapex-pool","corviknight-pivot","clefable-wish","zoroarkhisui-plot"].map { byID[$0]! }
        let sandGoal = Goal(row("standard-sand-a"))
        let (no, data) = try solve(sand, sandGoal, separated)
        let matrix = separated.map { b in sandGoal.resist.map { $0.effectiveness(against: c.effectiveSpecies(for:b.set)!.types) } }
        try check(no.unrestricted == 1 && no.feasible == 0 && matrix[0][0] < 1 && matrix[1][1] < 1 &&
                  matrix.allSatisfy { $0.max()! >= 1 }, "same new provider")
        let narrow = subset(separated)
        let (test, _) = try await plan(sand, goal: sandGoal, exact: no, c: narrow, index: RecommendationIndex(catalog:narrow), width:12)
        try save("sand", ["gains":data, "order":["water","ground"], "builds":separated.map(\.id),
                          "multipliers":matrix, "native":test, "export":ShowdownCodec.export(appended(sand,separated.map(\.id)),catalog:c)])
        let screenA = try team("screens-ho-a"), screenB = try team("screens-ho-b")
        var edited = screenA.members.map(\.set)
        edited[1].nature = "modest"
        try check(edited == screenB.members.map(\.set), "screens changed more than nature")
        let speedA = SpeedAnalyzer.line(set: screenA.members[1].set, catalog: c)
        let speedB = SpeedAnalyzer.line(set: screenB.members[1].set, catalog: c)
        try check(speedA.effective == 298 && speedB.effective == 271 &&
                  SpeedAnalyzer.compare(speedA, speedB) == .earlier &&
                  SpeedAnalyzer.compare(speedA, speedB, trickRoom: true) == .later, "Speed reversal")
        var equal: JSON = [:]
        for slug in ["screens-ho","trick-room","garg-moltres"] {
            let left = try team(slug+"-a"), right = try team(slug+"-b")
            if slug != "screens-ho" {
                var sets = left.members.map(\.set)
                for i in sets.indices { sets[i].teraType = right.members[i].set.teraType }
                try check(sets == right.members.map(\.set), slug + " non-Tera change")
            }
            let x = exhaust(left, goal: Goal(row(slug+"-a")), catalog: c, choices: builds)
            let y = exhaust(right, goal: Goal(row(slug+"-b")), catalog: c, choices: builds)
            try check(x.winners == y.winners && x.best == y.best && x.after == y.after && x.immediate == y.immediate,
                      slug + " base score changed")
            if slug == "screens-ho" { try check(x.best == 58, "screens gain") }
            equal[slug] = x.summary
        }
        try save("speed", ["equalBaseScores":equal, "timid":speedA.effective!, "modest":speedB.effective!,
                           "benchmark":280, "normal":"Timid first", "trickRoom":"Modest first"])

        for r in fixtures where r.support != nil {
            let t = try root(r)
            var other = Goal(r)
            let providers = builds.filter { b in
                switch r.slug {
                case "trick-room": return b.set.moves.contains("trickroom")
                case "standard-sun": return b.set.ability == "chlorophyll" && b.set.moves.contains("growth")
                case "grassy-terrain-bo": return b.set.species == "hawlucha" && b.set.item == "grassyseed" && b.set.ability == "unburden"
                default: return false
                }
            }
            other.partners = Set(providers.map(\.id))
            let (pinned, p) = try solve(t, Goal(r))
            let (any, q) = try solve(t, other)
            var justMove = Goal()
            justMove.moves = r.finishMoves
            let (_, m) = try solve(t, justMove)
            try check(any.best! >= pinned.best!, "relaxing support lost a team")
            if r.slug == "grassy-terrain-bo" {
                try check(t.members.count == 3 && pinned.best! < 0, "negative required six")
            }
            if r.slug == "trick-room" {
                let expected: Set<String> = ["armarouge-room","porygon2-room","cresselia-room"]
                try check(Set(any.providers.values.first ?? []) == expected, "second setter domain")
            }
            try save(r.id+"-support", ["pin":p,"anyProvider":q,"finishMoveOnly":m,"feasibleGainQ":any.best!-pinned.best!])
        }
        try await backUp()
    }

    private func backUp() async throws {
        let r = fixtures.first { $0.id == "core-hydrapple-fwg-a" }!
        let three = try root(r)
        var two = three
        let omitted = two.members.removeLast()
        let goal = Goal(r), c = catalog
        try check(!builds.contains { ShowdownCodec.semanticallyEqual($0.set, omitted.set, catalog: c) }, "restore available")
        let inject = CatalogSet(id: "injected-exact-cinderace", purpose: "Pinned validator, source member 3",
                                set: omitted.set, validated: true, source: r.id)
        let pool = builds + [inject]
        let counter = subset(pool)
        let original = exhaust(two, goal: goal, catalog: c, choices: builds)
        let plus = exhaust(two, goal: goal, catalog: counter, choices: pool)
        let forced = exhaust(two, goal: goal, catalog: counter, choices: pool, committed: [inject])
        try check(plus.after[inject.id] == forced.best && forced.feasible > 0, "injection reachability")
        let request = RecommendationRequest(team: two)
        let first = try await RecommendationEngine.search(request, catalog: c, index: index)
        let injected = try await RecommendationEngine.search(request, catalog: counter, index: RecommendationIndex(catalog:counter))
        let (normal, _) = try await plan(two, goal: goal, exact: original, c: c, index: index, width:12)
        let (added, _) = try await plan(two, goal: goal, exact: plus, c: counter, index: RecommendationIndex(catalog:counter), width:12)
        let third = exhaust(three, goal: goal, catalog: c, choices: builds)
        let choices = try await RecommendationEngine.search(RecommendationRequest(team: three), catalog: c, index: index)
        let (all, _) = try await plan(three, goal:goal, exact:third, c:c, index:index, width:12)
        let fixed = "scizor-dance"
        var pairs = [JSON]()
        for id in [fixed, choices.ranked.first!.incoming.id] {
            let four = appended(three,[id])
            let tail = exhaust(three, goal:goal, catalog:c, choices:builds, committed:[byID[id]!])
            try check(tail.best == third.after[id], "fourth decision")
            let (result, _) = try await plan(four, goal:goal, exact:tail, c:c, index:index, width:0, absoluteFrom:three)
            pairs.append(["fourth":decision(id,third),"pair":result])
        }
        let restored = appended(three, forced.winners.first!)
        try check(score(two, restored) == forced.best, "restored score")
        let value: JSON = ["parent":r.id,"omitted":"Cinderace","availability":"out of scope, no exact authored set",
                           "catalog":original.summary, "catalogDisplay":try ranking(first, exact:original), "catalogPlan":normal,
                           "injected":plus.summary, "injectedDisplay":try ranking(injected, exact:plus), "injectedPlan":added,
                           "restore":decision(inject.id,plus),"export":ShowdownCodec.export(restored,catalog:c),
                           "three":third.summary,"threePlan":all,"repeatFourth":pairs]
        try encode(value,to:output.appendingPathComponent("back-up.probe.json"))
        note("probe back-up")
    }
}
