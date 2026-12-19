import XCTest
@testable import PokelyticsCore

extension AdaptiveEngineTests {
    private func rockSpinGoals(split: Bool = true) -> AdaptiveGoals {
        var goals = AdaptiveGoals()
        goals.completion.moves = ["stealthrock", "rapidspin"]
        goals.completion.differentProviders = split
        return goals
    }

    func testCapSearchCountsEveryWitnessAndHistoricalIsolation() async throws {
        let catalog = try Catalog.bundled(), team = try roster(core, catalog)
        var goals = rockSpinGoals()
        let report = try await CompletionEngine.search(.init(team: team, constraints: goals.completion), catalog: catalog)
        let old = try AdaptiveEngine.finishes(report, goals: goals)
        let axes = old.supported, before = try old.frontier(axes: axes)
        let baseline = try XCTUnwrap(CapSearchBaseline(pool: old, frontier: before))
        goals.weaknessCaps[.ground] = 2
        let pool = try AdaptiveEngine.finishes(report, goals: goals)
        let after = try pool.frontier(axes: axes)
        let result = try XCTUnwrap(baseline.difference(to: pool, frontier: after))
        XCTAssertEqual([result.previousEligible, result.currentEligible, result.previousEfficient, result.currentEfficient],
                       [124, 91, 19, 22])
        XCTAssertEqual([result.removedPairs, result.retainedEfficient, result.removedEfficient, result.newlyEfficient],
                       [33, 12, 7, 10])
        XCTAssertEqual(result.type, .ground)
        XCTAssertEqual(result.limit, 2)
        XCTAssertNil(result.previousLimit)
        let example = try XCTUnwrap(result.examples.first)
        XCTAssertEqual(example.current.key, "glimmora-lead|greattusk-offensive")
        XCTAssertEqual(example.historicalSetIDs.sorted(), ["irontreads-lead", "torkoal-sun"])
        XCTAssertEqual(example.historicalVector.values, [-21, 101, 3, 342])
        XCTAssertEqual(example.currentVector.values, [-24, 100, 3, 300])
        XCTAssertEqual(example.historicalWeaknesses, 3)
        XCTAssertEqual(Set(result.examples.map(\.current.key)).count, 10)
        for proof in result.examples {
            let prior = try XCTUnwrap(old.rows.first { $0.key == proof.current.key })
            let witness = try XCTUnwrap(old.rows.first { $0.incoming.map(\.id) == proof.historicalSetIDs })
            XCTAssertEqual(prior.evidence, proof.current.evidence)
            XCTAssertEqual(prior.vector(axes: axes), proof.currentVector)
            XCTAssertEqual(witness.vector(axes: axes), proof.historicalVector)
            XCTAssertTrue(before.vectors.contains(proof.historicalVector))
            XCTAssertTrue(proof.historicalVector.dominates(proof.currentVector))
            XCTAssertGreaterThan(proof.historicalWeaknesses, 2)
            XCTAssertLessThanOrEqual(proof.currentWeaknesses, 2)
            XCTAssertFalse(pool.rows.contains { $0.vector(axes: axes)?.dominates(proof.currentVector) == true })
            XCTAssertFalse(pool.contains(prior))
            XCTAssertThrowsError(try pool.proposed(witness, team: team, catalog: catalog))
            XCTAssertNoThrow(try pool.proposed(proof.current, team: team, catalog: catalog))
        }
        // A fresh solve with different request identities gives the same
        // order and witnesses, including when traversal order changes.
        let otherReport = try await CompletionEngine.search(.init(team: team, constraints: goals.completion), catalog: catalog)
        var reordered = try AdaptiveEngine.finishes(otherReport, goals: goals)
        reordered.rows.reverse()
        let again = try XCTUnwrap(baseline.difference(to: reordered, frontier: reordered.frontier(axes: axes)))
        XCTAssertEqual(again.examples.map(\.current.key), result.examples.map(\.current.key))
        XCTAssertEqual(again.examples.map(\.historicalSetIDs), result.examples.map(\.historicalSetIDs))
        XCTAssertNil(try baseline.difference(to: reordered, frontier: after))
    }

    func testCapSearchRedundantWithBlisseyAndRejectsCompoundChanges() async throws {
        let catalog = try Catalog.bundled(), team = try roster(core, catalog)
        var goals = rockSpinGoals()
        let report = try await CompletionEngine.search(.init(team: team, constraints: goals.completion), catalog: catalog)
        let all = try AdaptiveEngine.finishes(report, goals: goals)
        let axes = all.supported
        let allBaseline = try XCTUnwrap(CapSearchBaseline(pool: all, frontier: all.frontier(axes: axes)))
        goals.requiredBuilds = ["blissey-support"]
        let fixed = try AdaptiveEngine.finishes(report, goals: goals)
        let baseline = try XCTUnwrap(CapSearchBaseline(pool: fixed, frontier: fixed.frontier(axes: axes)))
        goals.weaknessCaps[.ground] = 2
        let capped = try AdaptiveEngine.finishes(report, goals: goals)
        let frontier = try capped.frontier(axes: axes)
        XCTAssertNil(try allBaseline.difference(to: capped, frontier: frontier))
        let result = try XCTUnwrap(baseline.difference(to: capped, frontier: frontier))
        XCTAssertEqual([result.previousEligible, result.currentEligible, result.previousEfficient, result.currentEfficient],
                       [8, 8, 5, 5])
        XCTAssertEqual(result.summary, "The cap removed no pairs.")
        XCTAssertTrue(result.examples.isEmpty)
        XCTAssertNil(try baseline.difference(to: capped, frontier: capped.frontier(axes: [.defense])))
        let pinned = try AdaptiveEngine.finishes(report, goals: goals, pins: [.species("dragonite")])
        XCTAssertNil(try baseline.difference(to: pinned, frontier: pinned.frontier(axes: axes)))
        var changed = team
        changed.editRevision += 1
        let newReport = try await CompletionEngine.search(.init(team: changed, constraints: goals.completion), catalog: catalog)
        let edited = try AdaptiveEngine.finishes(newReport, goals: goals)
        XCTAssertNil(try baseline.difference(to: edited, frontier: edited.frontier(axes: axes)))
        var two = goals
        two.weaknessCaps[.water] = 2
        XCTAssertFalse(baseline.accepts(two))
        var different = goals
        different.completion.fifth.pinnedSet = "blissey-support"
        XCTAssertFalse(baseline.accepts(different))
        different = goals
        different.completion.scope = .all
        XCTAssertFalse(baseline.accepts(different))
        let scoped = try await CompletionEngine.search(.init(team: team, constraints: different.completion), catalog: catalog)
        let combined = try AdaptiveEngine.finishes(scoped, goals: different)
        XCTAssertNil(try CapSearchBaseline(pool: combined, frontier: combined.frontier(axes: axes)))
    }

    func testCapSearchPreservesTiedBuildsAndExistingLimits() async throws {
        let catalog = try Catalog.bundled(), team = try roster(core, catalog)
        var goals = rockSpinGoals(split: false)
        goals.weaknessCaps[.ground] = 6
        let report = try await CompletionEngine.search(.init(team: team, constraints: goals.completion), catalog: catalog)
        let old = try AdaptiveEngine.finishes(report, goals: goals)
        let axes = old.supported, before = try old.frontier(axes: axes)
        XCTAssertEqual(old.rows.count, 499)
        XCTAssertEqual(before.count, 27)
        XCTAssertLessThan(before.vectors.count, before.count)
        let baseline = try XCTUnwrap(CapSearchBaseline(pool: old, frontier: before))
        XCTAssertFalse(baseline.accepts(goals))
        goals.weaknessCaps[.ground] = nil
        XCTAssertFalse(baseline.accepts(goals))
        goals.weaknessCaps[.ground] = 2
        let pool = try AdaptiveEngine.finishes(report, goals: goals)
        let frontier = try pool.frontier(axes: axes)
        let result = try XCTUnwrap(baseline.difference(to: pool, frontier: frontier))
        XCTAssertEqual(result.previousLimit, 6)
        let oldKeys = Set(before.vectors.flatMap { before.groups[$0] ?? [] }.map(\.key))
        let newKeys = Set(frontier.vectors.flatMap { frontier.groups[$0] ?? [] }.map(\.key))
        XCTAssertEqual(result.retainedEfficient, oldKeys.intersection(newKeys).count)
        XCTAssertEqual(Set(result.examples.map(\.current.key)), newKeys.subtracting(oldKeys))
        let next = try XCTUnwrap(CapSearchBaseline(pool: pool, frontier: frontier))
        goals.weaknessCaps[.ground] = 3
        XCTAssertFalse(next.accepts(goals))
        goals.weaknessCaps[.ground] = 0
        let empty = try AdaptiveEngine.finishes(report, goals: goals)
        let none = try XCTUnwrap(next.difference(to: empty, frontier: empty.frontier(axes: axes)))
        XCTAssertEqual(none.currentEligible, 0)
        XCTAssertEqual(none.removedEfficient, result.currentEfficient)
        XCTAssertTrue(none.examples.isEmpty)
    }
}
