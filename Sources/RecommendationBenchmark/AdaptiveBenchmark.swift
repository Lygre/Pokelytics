import Foundation
import PokelyticsCore

extension Benchmark {
    /// Measure the engine separately from SwiftUI publication and any language
    /// adapter. The clock stops before reference, stability and replay checks.
    static func adaptive(_ catalog: Catalog, _ index: RecommendationIndex, runs: Int) async throws {
        print("Adaptive engine only · excludes UI and language model · warm n=\(runs) per workload")
        let member = Member(set: .init(species: "dragonite"))
        let draft = Team(catalogRevision: catalog.revision, members: [member])
        let anchor = try BuildAnchor(team: draft, memberID: member.id, catalog: catalog)
        let plan = try BuildAroundPlan(team: draft, anchor: anchor, choice: .strategy(.dance), catalog: catalog)
        let four = plan.proposed
        func measure(_ label: String, _ goals: AdaptiveGoals, pins: [ThreatTarget] = []) async throws {
            var totals = [Double](), solver = [Double](), adaptation = [Double](), projection = [Double]()
            var counts = [Int](), leaders = [String]()
            var prior: PreferencePosterior?, options = [PreferenceCandidate]()
            for trial in 0...runs {
                let request = CompletionRequest(team: four, constraints: goals.completion)
                let start = ContinuousClock.now
                let report = try await CompletionEngine.search(request, catalog: catalog, index: index)
                let solved = ContinuousClock.now
                let pool = try AdaptiveEngine.finishes(report, goals: goals, pins: pins)
                let adapted = ContinuousClock.now
                let frontier = try pool.frontier(axes: pool.supported)
                let cards = frontier.explore()
                let end = ContinuousClock.now
                let numbers = [report.evaluatedPairs, pool.rows.count, frontier.groups.count, frontier.vectors.count, frontier.count]
                guard pool.supported.count == (pins.isEmpty ? 4 : 5), report.requestID == request.id else {
                    throw Failure(pool.threatLimitation ?? "Invalid axes or stale result in \(label).")
                }
                if trial == 0 {
                    counts = numbers
                    leaders = cards.map(\.key)
                    totals.append(milliseconds(start.duration(to: end)))
                    if let card = cards.first {
                        let checked = try pool.proposed(card, team: four, catalog: catalog)
                        guard checked.members.count == 6 else { throw Failure("Missing completed roster.") }
                        prior = try PreferencePosterior(axes: pool.supported, pinCount: pool.pins.count)
                        options = frontier.vectors.flatMap { vector in
                            (frontier.groups[vector] ?? []).map { PreferenceCandidate(key: $0.key, vector: vector) }
                        }
                    } else {
                        guard pool.rows.isEmpty, pool.repairs.contains(where: {
                            !$0.goals.completion.differentProviders && $0.goals.completion.moves.count == 2 && $0.speciesCount > 0
                        }) else { throw Failure("Missing a confirmed recovery in \(label).") }
                    }
                } else {
                    guard counts == numbers, leaders == cards.map(\.key) else { throw Failure("Unstable results in \(label).") }
                    totals.append(milliseconds(start.duration(to: end)))
                    solver.append(milliseconds(start.duration(to: solved)))
                    adaptation.append(milliseconds(solved.duration(to: adapted)))
                    projection.append(milliseconds(adapted.duration(to: end)))
                }
            }
            print("Adaptive · \(label) · first=\(format(totals.removeFirst())) \(summary(totals)) · "
                  + "tested=\(counts[0]) eligible=\(counts[1]) distinct=\(counts[2]) vectors=\(counts[3]) "
                  + "efficient=\(counts[4]) peakRSS=\(try peakRSS())")
            print("  solver \(summary(solver)) · adapt \(summary(adaptation)) · frontier and cards \(summary(projection))")
            if let prior { try rankAndAsk(prior, options: options, vectors: counts[3], runs: runs) }
        }

        var goals = AdaptiveGoals()
        try await measure("unrestricted", goals)
        goals.completion.moves = ["stealthrock", "rapidspin"]
        try await measure("Rock + Spin", goals)
        goals.completion.differentProviders = true
        try await measure("separate providers", goals)
        goals.weaknessCaps[.ground] = 2
        try await measure("separate providers and at most two Ground weaknesses", goals)
        goals.weaknessCaps = [:]
        goals.completion.fifth.pinnedSet = "rotomwash-pivot"
        try await measure("empty with Rotom-Wash fifth", goals)

        // Explicit benchmark exclusions keep a varying fifth axis measurable.
        // An unknown attacker could otherwise change the capped Water total.
        let target = ThreatTarget.types([.water])
        var five = AdaptiveGoals()
        for record in catalog.sets {
            let single = Team(catalogRevision: catalog.revision, members: [Member(set: record.set)])
            if !ThreatAnalyzer.report(team: single, target: target, catalog: catalog).unknownIDs.isEmpty {
                five.completion.excludedSets.insert(record.id)
            }
        }
        print("Five-axis synthetic scope · exclude \(five.completion.excludedSets.count) builds with unresolved Water attacks")
        try await measure("five axes", five, pins: [.species("dragonite"), .template("torkoal-sun"), target])
        try await bounded(catalog, index, runs: runs)
    }

    private static func rankAndAsk(_ prior: PreferencePosterior, options: [PreferenceCandidate], vectors: Int,
                                   runs: Int) throws {
        var samples = [Double](), updated = [Double]()
        let limit = min(24, vectors), expected = limit * (limit - 1) / 2
        for _ in 0...runs {
            let start = ContinuousClock.now
            let balanced = prior.ranked(options)
            let initial = QuestionSelector.best(in: options, posterior: prior)
            samples.append(milliseconds(start.duration(to: .now)))
            guard let initial, initial.pairCount == expected else { throw Failure("Unexpected shortlist.") }
            var posterior = prior
            let answer = ContinuousClock.now
            try posterior.observe(winner: initial.b.vector, loser: initial.a.vector)
            let ranked = posterior.ranked(options)
            let next = QuestionSelector.best(in: options, posterior: posterior, excluding: [initial.pair])
            updated.append(milliseconds(answer.duration(to: .now)))
            guard balanced.count == options.count, ranked.count == balanced.count, let next, next.pair != initial.pair else {
                throw Failure("Failed to rerank or advance to an unseen question.")
            }
        }
        print("  cached rank + question · hypotheses=\(prior.mass.count) shortlist=\(limit) pairs=\(expected) "
              + "first=\(format(samples.removeFirst())) \(summary(samples)) · "
              + "answer + rerank + next first=\(format(updated.removeFirst())) \(summary(updated))")
    }

    private static func bounded(_ catalog: Catalog, _ index: RecommendationIndex, runs: Int) async throws {
        guard let build = catalog.sets.first(where: { $0.id == "rotomwash-pivot" }) else {
            throw Failure("Missing the early favorite.")
        }
        let favorite = Member(set: build.set)
        let team = Team(catalogRevision: catalog.revision, members: [favorite])
        let anchor = try BuildAnchor(team: team, memberID: favorite.id, catalog: catalog)
        var times = [Double](), discovery = [Double](), solver = [Double](), counters = "", leaders = [String]()
        for trial in 0...runs {
            let request = CompletionRequest(team: team, anchor: anchor)
            let (events, stream) = AsyncStream<ContinuousClock.Instant>.makeStream()
            let start = ContinuousClock.now
            let pool = try await AdaptiveEngine.bounded(request, goals: .init(), catalog: catalog, index: index) { _ in
                stream.yield(.now)
            }
            let solved = ContinuousClock.now
            let front = try pool.frontier(axes: pool.supported)
            let cards = front.explore()
            times.append(milliseconds(start.duration(to: .now)))
            stream.finish()
            var iterator = events.makeAsyncIterator()
            guard let first = await iterator.next(), let bounds = pool.bounds, let card = cards.first else {
                throw Failure(pool.message ?? "Missing complete plan.")
            }
            solver.append(milliseconds(start.duration(to: solved)))
            discovery.append(milliseconds(start.duration(to: first)))
            let details = "width=\(bounds.width) cores=\(bounds.cores) examined=\(bounds.examined) skipped=\(bounds.skipped) "
                + "eligible=\(pool.rows.count) distinct=\(front.groups.count) vectors=\(front.vectors.count) efficient=\(front.count)"
            if trial == 0 {
                let final = try pool.proposed(card, team: team, catalog: catalog)
                guard final.members.count == 6, final.members.first == favorite else { throw Failure("Favorite changed.") }
                counters = details
                leaders = cards.map(\.key)
            }
            guard counters == details, leaders == cards.map(\.key) else { throw Failure("Unstable bounded result.") }
        }
        print("Bounded · \(build.id) · \(counters) peakRSS=\(try peakRSS())")
        print("  first eligible discovery first=\(format(discovery.removeFirst())) \(summary(discovery)) · "
              + "pool first=\(format(solver.removeFirst())) \(summary(solver)) · "
              + "through frontier and cards first=\(format(times.removeFirst())) \(summary(times))")

        // Synchronize on actual discovery so startup and already completed work
        // cannot masquerade as a successful cancellation.
        var cancellation = [Double]()
        for _ in 0...runs {
            let request = CompletionRequest(team: team, anchor: anchor)
            let (events, stream) = AsyncStream<Void>.makeStream()
            let worker = Task.detached {
                defer { stream.finish() }
                return try await AdaptiveEngine.bounded(request, goals: .init(), catalog: catalog, index: index) { _ in
                    stream.yield(())
                }
            }
            for await _ in events { break }
            let start = ContinuousClock.now
            worker.cancel()
            do {
                _ = try await worker.value
                throw Failure("Bounded search ended before cancellation.")
            } catch is CancellationError {
                cancellation.append(milliseconds(start.duration(to: .now)))
            }
        }
        print("Bounded cancellation after first eligible · first=\(format(cancellation.removeFirst())) \(summary(cancellation))")
    }
}
