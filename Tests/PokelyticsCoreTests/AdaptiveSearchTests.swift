import Foundation
import XCTest
@testable import PokelyticsCore

@MainActor
final class AdaptiveSearchTests: XCTestCase {
    private let starters = ["primarina-pivot", "kingambit-endgame", "dragonite-dance"]
    private let candidates = ["dragapult-specs", "rotomwash-pivot", "torkoal-sun", "tentacruel-spin",
                              "blissey-support", "irontreads-support"]
    private func team(_ ids: [String], _ catalog: Catalog) throws -> Team {
        Team(catalogRevision: catalog.revision, members: try ids.map { id in
            Member(set: try XCTUnwrap(catalog.sets.first { $0.id == id }?.set, id))
        })
    }

    private func tiny(_ c: Catalog, reversed: Bool = false) -> Catalog {
        let sets = c.sets.filter { candidates.contains($0.id) }
        return Catalog(revision: c.revision, species: c.species, moves: c.moves, items: c.items, abilities: c.abilities,
                       natures: c.natures, sets: reversed ? sets.reversed() : sets, learnsets: c.learnsets, aliases: c.aliases)
    }

    func testEveryTinyCompletionAgainstExhaustiveCombinationsAndOriginalScore() async throws {
        let c = try Catalog.bundled()
        for size in 1...3 {
            var draft = try team(Array(starters.prefix(size)), c)
            draft.members[0].set.nickname = "Favorite"
            draft.members[0].locked = true
            if size > 1 { draft.members[1].locked = true }
            if size == 2 { draft.members[1].set = PokemonSet(species: "kingambit") }
            let anchor = try BuildAnchor(team: draft, memberID: draft.members[0].id, catalog: c)
            let request = CompletionRequest(team: draft, anchor: anchor)
            let catalog = tiny(c)
            let pool = try await AdaptiveEngine.bounded(request, goals: .init(), catalog: catalog, width: 32)
            let expected = (0..<(1 << candidates.count)).filter { $0.nonzeroBitCount == 6 - size }.map { subset in
                candidates.enumerated().compactMap { i, id in subset & (1 << i) != 0 ? id : nil }.sorted().joined(separator: "|")
            }
            XCTAssertEqual(pool.rows.map(\.key).sorted(), expected.sorted())
            XCTAssertEqual(pool.bounds?.skipped, 0)
            XCTAssertEqual(pool.readiness.evidence, size == 2 ? .knownMoves : .complete)
            let reverse = try await AdaptiveEngine.bounded(request, goals: .init(), catalog: tiny(c, reversed: true), width: 32)
            XCTAssertEqual(pool.rows.map(\.key), reverse.rows.map(\.key))
            let before = TeamAnalyzer.analyze(draft, catalog: catalog)
            for row in pool.rows {
                let after = try pool.proposed(row, team: draft, catalog: catalog)
                XCTAssertEqual(after, try pool.proposed(row, team: draft, catalog: catalog))
                XCTAssertEqual(Array(after.members.prefix(size)), draft.members)
                XCTAssertEqual(after.editRevision, draft.editRevision + 1)
                XCTAssertEqual(after.members.count, 6)
                XCTAssertEqual(Set(after.members.map(\.id)).count, 6)
                XCTAssertTrue(anchor.matches(after, catalog: catalog))
                let score = TeamScorer.compare(before: before, after: TeamAnalyzer.analyze(after, catalog: catalog),
                                               evidence: size == 2 ? .knownMoves : .complete)
                XCTAssertEqual(score.quarterPoints, row.quarterPoints)
                var edited = draft
                edited.editRevision += 2
                XCTAssertThrowsError(try pool.proposed(row, team: edited, catalog: catalog))
            }
            let narrow = try await AdaptiveEngine.bounded(request, goals: .init(), catalog: catalog, width: 1)
            XCTAssertGreaterThan(narrow.bounds?.skipped ?? 0, 0)
            XCTAssertFalse(narrow.rows.isEmpty)
            XCTAssertTrue(Set(narrow.rows.map(\.key)).isStrictSubset(of: Set(expected)))
        }
    }

    func testReservedTailSavedAliasAndRequirementSatisfiedOnlyBySixth() async throws {
        let c = try Catalog.bundled(), draft = try team([starters[0]], c)
        let catalog = tiny(c)
        var saved = try team(candidates, c)
        let last = try XCTUnwrap(saved.members.first)
        let alias = "saved/\(saved.id.uuidString)/\(last.id.uuidString)"
        var goals = AdaptiveGoals()
        goals.completion.scope = .all
        goals.completion.fifth.pinnedSet = "tentacruel-spin"
        goals.completion.sixth.pinnedSet = alias
        goals.completion.moves = ["Rapid Spin", "Stealth Rock"]
        goals.completion.differentProviders = true
        goals.requiredSpecies = ["Primarina"]
        goals.requiredBuilds = ["dragapult-specs", "blissey-support"]
        goals.fastSpecial = FastSpecialGoal(threshold: 420, inclusive: false)
        func run() async throws -> AdaptivePool {
            let request = CompletionRequest(team: draft, constraints: goals.completion, savedTeams: [saved])
            return try await AdaptiveEngine.bounded(request, goals: goals, catalog: catalog)
        }
        let pool = try await run()
        XCTAssertEqual(pool.rows.count, 3)
        for row in pool.rows {
            XCTAssertEqual(row.incoming[3].id, "tentacruel-spin")
            XCTAssertEqual(row.incoming[4].id, alias)
            XCTAssertTrue(row.incoming.contains { $0.id == "blissey-support" })
            XCTAssertEqual(try pool.proposed(row, team: draft, catalog: catalog).members.last?.set, last.set)
        }
        goals.fastSpecial?.threshold = 421
        let strict = try await run()
        XCTAssertTrue(strict.rows.isEmpty)
        goals.fastSpecial?.inclusive = true
        let inclusive = try await run()
        XCTAssertEqual(inclusive.rows.count, 3)
        saved.members[0].set.moves.removeLast()
        let unproven = try await run()
        XCTAssertTrue(unproven.rows.isEmpty)
        goals.requiredBuilds.insert("missing")
        let impossible = try await run()
        XCTAssertTrue(impossible.rows.isEmpty)
        XCTAssertEqual(impossible.bounds?.examined, 0)
    }

    func testSwapsKeepReferenceAndNoStarterTraining() async throws {
        let c = try Catalog.bundled()
        var draft = try team(starters + ["dragapult-specs", "blissey-support", "tentacruel-spin"], c)
        draft.members[0].locked = true
        var goals = AdaptiveGoals()
        goals.completion.moves = ["Stealth Rock", "Rapid Spin"]
        goals.completion.differentProviders = true
        goals.requiredBuilds = ["blissey-support"]
        goals.weaknessCaps[.ground] = 2
        let request = RecommendationRequest(team: draft)
        let report = try await RecommendationEngine.search(request, catalog: c)
        let pool = try AdaptiveEngine.singles(report, request: request, goals: goals, catalog: c)
        XCTAssertEqual(Set(pool.rows.map(\.key)).count, pool.rows.count)
        let keep = try XCTUnwrap(pool.rows.first(where: \.isCurrent))
        XCTAssertEqual(try pool.proposed(keep, team: draft, catalog: c), draft)
        XCTAssertFalse(pool.rows.contains { $0.outgoingID == draft.members[0].id || $0.outgoingID == draft.members[4].id })
        let swap = try XCTUnwrap(pool.rows.first { !$0.isCurrent })
        XCTAssertEqual(try pool.proposed(swap, team: draft, catalog: c).members.count, 6)
        goals.weaknessCaps[.ground] = 1
        let changed = try AdaptiveEngine.singles(report, request: request, goals: goals, catalog: c)
        XCTAssertFalse(changed.rows.contains(where: \.isCurrent))
        XCTAssertFalse(changed.contains(swap))
        let starter = RecommendationRequest(team: Team(catalogRevision: c.revision))
        let starterReport = try await RecommendationEngine.search(starter, catalog: c)
        let empty = try AdaptiveEngine.singles(starterReport, request: starter, goals: .init(), catalog: c)
        XCTAssertTrue(empty.rows.isEmpty)
        XCTAssertTrue(empty.supported.isEmpty)
    }

    func testVerifiedRepairsRecheckAllGoalsAndRedundantCaps() async throws {
        let c = try Catalog.bundled(), draft = try team(starters + ["dragapult-specs"], c)
        var goals = AdaptiveGoals()
        goals.completion.moves = ["stealthrock", "rapidspin"]
        goals.completion.differentProviders = true
        goals.requiredBuilds = ["blissey-support"]
        goals.weaknessCaps[.ground] = 2
        let request = CompletionRequest(team: draft, constraints: goals.completion)
        let report = try await CompletionEngine.search(request, catalog: c)
        let pool = try AdaptiveEngine.finishes(report, goals: goals)
        XCTAssertEqual(pool.rows.count, 8)
        XCTAssertEqual(try pool.frontier(axes: pool.supported).count, 5)
        XCTAssertEqual(pool.redundantCaps, [.ground])
        goals.weaknessCaps[.ground] = 0
        let over = try AdaptiveEngine.finishes(report, goals: goals)
        XCTAssertTrue(over.rows.isEmpty)
        XCTAssertEqual(over.repairs.first { $0.goals.weaknessCaps.isEmpty }?.count, 8)
        goals.completion.fifth.pinnedSet = "rotomwash-pivot"
        goals.weaknessCaps.removeAll()
        let fixed = CompletionRequest(team: draft, constraints: goals.completion)
        let noPartners = try await CompletionEngine.search(fixed, catalog: c)
        let blocked = try AdaptiveEngine.finishes(noPartners, goals: goals)
        XCTAssertFalse(blocked.repairs.contains { !$0.goals.completion.differentProviders && $0.goals.completion.moves.count == 2 })
        goals.requiredBuilds.removeAll()
        let repairable = try AdaptiveEngine.finishes(noPartners, goals: goals)
        let shared = try XCTUnwrap(repairable.repairs.first { !$0.goals.completion.differentProviders && $0.goals.completion.moves.count == 2 })
        XCTAssertEqual(shared.count, 4)
        XCTAssertEqual(shared.speciesCount, 4)
    }
}

extension AdaptiveSearchTests {
    func testRequiredSavedAliasMatchesOnlyAProvenBuildAndReplaysTheSelectedSource() async throws {
        let c = try Catalog.bundled()
        var draft = try team(starters, c)
        var saved = try team(["blissey-support", "tentacruel-spin"], c)
        let alias = "saved/\(saved.id.uuidString)/\(saved.members[0].id.uuidString)"
        var options = SearchOptions(mode: .add)
        options.scope = .all
        var goals = AdaptiveGoals()
        goals.completion.scope = .all
        goals.requiredBuilds = [alias]
        func add() async throws -> AdaptivePool {
            let request = RecommendationRequest(team: draft, options: options, savedTeams: [saved])
            let report = try await RecommendationEngine.search(request, catalog: c)
            return try AdaptiveEngine.singles(report, request: request, goals: goals, catalog: c)
        }
        let singles = try await add()
        XCTAssertEqual(singles.rows.count, 2)
        XCTAssertEqual(Set(singles.rows.map(\.key)), ["blissey-support", "blissey-support|" + alias])
        let incoming = try XCTUnwrap(singles.rows.first { $0.incoming.first?.id == alias })
        draft = try singles.proposed(incoming, team: draft, catalog: c)
        XCTAssertEqual(draft.members.last?.set, saved.members.first?.set)
        // The equivalent exact set already present on the roster satisfies
        // the requirement in any slot, without re-adding that species.
        let request = CompletionRequest(team: draft, constraints: goals.completion, savedTeams: [saved])
        let report = try await CompletionEngine.search(request, catalog: c)
        let pool = try AdaptiveEngine.finishes(report, goals: goals)
        XCTAssertGreaterThan(report.ranked.count, 0)
        XCTAssertEqual(pool.rows.count, report.ranked.count)
        saved.members[0].set.moves.removeLast()
        let unproven = try await add()
        XCTAssertTrue(unproven.rows.isEmpty)
    }

    func testCancelledBoundedSearchThrowsAfterFindingARealTail() async throws {
        let c = try Catalog.bundled(), draft = try team([starters[0]], c)
        let request = CompletionRequest(team: draft)
        let work = Task {
            try await AdaptiveEngine.bounded(request, goals: .init(), catalog: c) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            _ = try await work.value
            XCTFail("Expected cancellation, never a partially published frontier.")
        } catch is CancellationError {}
    }
}

extension AdaptiveSearchTests {
    func testBeamAndRawFeaturesDoNotDependOnStandardPrioritiesOrPinSelection() async throws {
        let c = try Catalog.bundled(), catalog = tiny(c)
        let draft = try team([starters[0]], c)
        let defaultPool = try await AdaptiveEngine.bounded(.init(team: draft), goals: .init(), catalog: catalog, width: 2)
        var goals = AdaptiveGoals()
        goals.completion.profile = ScoringProfile(typeWeights: [.ground: 10, .water: 0],
                                                   roleWeights: [.teamStatusRemoval: 30, .hazards: 0])
        let request = CompletionRequest(team: draft, constraints: goals.completion)
        let weighted = try await AdaptiveEngine.bounded(request, goals: goals, pins: [.species("dragonite")],
                                                        catalog: catalog, width: 2)
        XCTAssertEqual(Set(defaultPool.rows.map(\.key)), Set(weighted.rows.map(\.key)))
        let baseline = TeamAnalyzer.analyze(draft, catalog: catalog)
        var changed = false
        for row in weighted.rows {
            let old = try XCTUnwrap(defaultPool.rows.first { $0.key == row.key })
            XCTAssertEqual(old.vector(axes: defaultPool.supported), row.vector(axes: defaultPool.supported))
            let proposed = try weighted.proposed(row, team: draft, catalog: catalog)
            let expanded = TeamScorer.compare(before: baseline, after: TeamAnalyzer.analyze(proposed, catalog: catalog),
                                               profile: goals.completion.profile)
            XCTAssertEqual(expanded.quarterPoints, row.quarterPoints)
            if old.quarterPoints != row.quarterPoints { changed = true }
        }
        XCTAssertTrue(changed)
    }

    func testFastSpecialRequiresOrdinaryDamageAndEnoughProviders() async throws {
        let catalog = try Catalog.bundled()
        var draft = try team(starters + ["dragapult-specs"], catalog)
        var goals = AdaptiveGoals()
        goals.completion.fifth.pinnedSet = "blissey-support"
        goals.completion.sixth.pinnedSet = "tentacruel-spin"
        goals.fastSpecial = FastSpecialGoal(threshold: 350, inclusive: false)
        func results() async throws -> AdaptivePool {
            let request = CompletionRequest(team: draft, constraints: goals.completion)
            let report = try await CompletionEngine.search(request, catalog: catalog)
            XCTAssertEqual(report.ranked.count, 1)
            return try AdaptiveEngine.finishes(report, goals: goals)
        }
        let ordinary = try await results()
        XCTAssertEqual(ordinary.rows.count, 1)
        goals.fastSpecial?.count = 2
        let insufficient = try await results()
        XCTAssertTrue(insufficient.rows.isEmpty)
        goals.fastSpecial?.count = 1
        draft.members[3].set.moves = ["nightshade", "uturn"]
        let uncertain = try await results()
        XCTAssertTrue(uncertain.rows.isEmpty)
    }
}

extension AdaptiveSearchTests {
    func testNarrowBeamReservesTheOnlyProviderOfASlotRole() async throws {
        let c = try Catalog.bundled()
        let draft = try team([starters[0]], c)
        var goals = AdaptiveGoals()
        goals.completion.sixth.roles = [.teamStatusRemoval]
        // Progress on this anywhere requirement must not consume the only
        // candidate capable of filling the sixth slot.
        goals.requiredBuilds = ["blissey-support"]
        let request = CompletionRequest(team: draft, constraints: goals.completion)
        let pool = try await AdaptiveEngine.bounded(request, goals: goals, catalog: tiny(c), width: 1)
        XCTAssertFalse(pool.rows.isEmpty)
        XCTAssertTrue(pool.rows.allSatisfy { $0.incoming.last?.id == "blissey-support" })
    }
}

extension AdaptiveSearchTests {
    func testNextTeammateCannotIgnoreASixthSlotCondition() async throws {
        let catalog = try Catalog.bundled()
        let team = Team(catalogRevision: catalog.revision, members: [Member(set: try XCTUnwrap(catalog.sets.first).set)])
        let request = RecommendationRequest(team: team)
        let report = try await RecommendationEngine.search(request, catalog: catalog)
        var goals = AdaptiveGoals()
        goals.completion.sixth.pinnedSet = "blissey-support"
        XCTAssertThrowsError(try AdaptiveEngine.singles(report, request: request, goals: goals, catalog: catalog))
    }
}
