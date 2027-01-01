import XCTest
@testable import PokelyticsCore

@MainActor
final class MatchupPlanningTests: XCTestCase {
    private let removal = MatchupTest(name: "Backup removal", rule: .init(kind: .resilience))

    private func pool(_ catalog: Catalog, _ ids: [String]) -> Catalog {
        Catalog(revision: catalog.revision, species: catalog.species, moves: catalog.moves,
                items: catalog.items, abilities: catalog.abilities, natures: catalog.natures,
                sets: catalog.sets.filter { ids.contains($0.id) }, learnsets: catalog.learnsets, aliases: catalog.aliases)
    }

    func testRequiredConditionsRejectStaleMetadataAndAmbiguousIdentities() async throws {
        let catalog = try Catalog.bundled()
        var team = try faultLine(catalog)
        team.matchupTests = [removal, removal]
        XCTAssertThrowsError(try MatchupRequirementCheck(team: team, required: [removal.id], catalog: catalog))
        team.matchupTests.removeLast()
        team.catalogRevision = "outdated"
        XCTAssertThrowsError(try MatchupRequirementCheck(team: team, required: [removal.id], catalog: catalog))
        XCTAssertNoThrow(try MatchupRequirementCheck(team: team, required: [], catalog: catalog))
    }

    func testAddSwapAndAdaptiveOnlyRankPassingRosters() async throws {
        let catalog = try Catalog.bundled()
        let candidates = pool(catalog, ["tentacruel-spin", "rillaboom-band", "corviknight-pivot"])
        var team = try faultLine(catalog)
        team.members.removeLast()
        for mode in ActionMode.allCases {
            team.matchupSuites = []
            var options = SearchOptions(mode: mode)
            let original = try await RecommendationEngine.search(.init(team: team, options: options), catalog: candidates)
            team.matchupSuites = [.init(name: "OU", tests: [removal])]
            let unfiltered = RecommendationRequest(team: team, options: options)
            let disabled = try await RecommendationEngine.search(unfiltered, catalog: candidates)
            XCTAssertEqual(original.ranked.map(\.id), disabled.ranked.map(\.id))
            // Provider evidence carries the unique incoming UUID of each request.
            XCTAssertEqual(original.ranked.map(\.quarterPoints), disabled.ranked.map(\.quarterPoints))
            XCTAssertEqual(original.ranked.map(\.score.lostSoleProviders), disabled.ranked.map(\.score.lostSoleProviders))
            options.requiredMatchupTests = [removal.id]
            let request = RecommendationRequest(team: team, options: options)
            let report = try await RecommendationEngine.search(request, catalog: candidates)
            let expected = original.ranked.filter {
                $0.incoming.id != "rillaboom-band" && $0.outgoingID != team.members[1].id
            }
            XCTAssertFalse(expected.isEmpty)
            XCTAssertFalse(report.currentPassesMatchups)
            XCTAssertEqual(report.ranked.map(\.id), expected.map(\.id))
            XCTAssertEqual(report.ranked.map(\.quarterPoints), expected.map(\.quarterPoints))
            XCTAssertEqual(report.ranked.map(\.score.lostSoleProviders), expected.map(\.score.lostSoleProviders))

            var goals = AdaptiveGoals()
            goals.completion.requiredMatchupTests = [removal.id]
            for (source, seed) in [(disabled, unfiltered), (report, request)] {
                let adaptive = try AdaptiveEngine.singles(source, request: seed, goals: goals, catalog: candidates)
                XCTAssertEqual(adaptive.rows.count, expected.count)
                XCTAssertFalse(adaptive.rows.contains(where: \.isCurrent))
                for row in adaptive.rows {
                    let next = try adaptive.proposed(row, team: team, catalog: candidates)
                    XCTAssertEqual(MatchupEvaluator(catalog: candidates).evaluate(removal, in: next).status, .pass)
                }
            }
            let choice = try XCTUnwrap(report.ranked.first)
            var changed = team
            changed.matchupSuites[0].tests[0].rule.role = .screens
            XCTAssertThrowsError(try RecommendationEngine.apply(choice, currentRequest: request, team: &changed, catalog: candidates))
            var live = team
            XCTAssertThrowsError(try RecommendationEngine.apply(choice, currentRequest: unfiltered, team: &live, catalog: candidates))
            _ = try RecommendationEngine.apply(choice, currentRequest: request, team: &live, catalog: candidates)
            XCTAssertEqual(live.allMatchupTests, [removal])
        }
    }

    func testNoQualifiersNamesOnlyActualBlockersAndRecoveryRecounts() async throws {
        let catalog = try Catalog.bundled()
        let candidates = pool(catalog, ["rillaboom-band", "dragapult-specs"])
        var team = try faultLine(catalog)
        team.members.removeLast(2)
        var speed = MatchupRule(kind: .speed)
        speed.subject = "dragonite"
        speed.benchmark = 200
        let benchmark = MatchupTest(name: "Dragonite Speed", rule: speed)
        team.matchupTests = [removal, benchmark]
        var options = SearchOptions()
        options.requiredMatchupTests = [removal.id, benchmark.id]
        let request = RecommendationRequest(team: team, options: options)
        let report = try await RecommendationEngine.search(request, catalog: candidates)
        XCTAssertTrue(report.ranked.isEmpty)
        XCTAssertTrue(report.message?.contains(removal.name) == true)
        XCTAssertFalse(report.message?.contains(benchmark.name) == true)
        let changes = report.filterChanges(for: request, catalog: candidates)
        XCTAssertEqual(changes.count, 1)
        XCTAssertEqual(changes.first?.options.requiredMatchupTests, [benchmark.id])
        XCTAssertEqual(changes.first?.count, 2)

        var goals = AdaptiveGoals()
        goals.completion.requiredMatchupTests = options.requiredMatchupTests
        let completion = CompletionRequest(team: team, constraints: goals.completion)
        let result = try await CompletionEngine.search(completion, catalog: candidates)
        XCTAssertTrue(result.ranked.isEmpty)
        XCTAssertTrue(result.message?.contains(removal.name) == true)
        XCTAssertEqual(result.repairs.map(\.count), [1])
        XCTAssertEqual(result.repairs.first?.constraints.requiredMatchupTests, [benchmark.id])
        goals.requiredSpecies = ["dragapult"]
        let adaptive = try AdaptiveEngine.finishes(result, goals: goals)
        XCTAssertTrue(adaptive.rows.isEmpty)
        XCTAssertTrue(adaptive.message?.contains(removal.name) == true)
        XCTAssertEqual(adaptive.repairs.first?.goals.completion.requiredMatchupTests, [benchmark.id])

        team.members[2].set.nature = nil
        options.requiredMatchupTests = [benchmark.id]
        let unresolved = try await RecommendationEngine.search(.init(team: team, options: options), catalog: candidates)
        XCTAssertTrue(unresolved.ranked.isEmpty)
        XCTAssertTrue(unresolved.message?.contains(benchmark.name) == true)
        XCTAssertThrowsError(try RequiredMatchups([UUID()], team: team, catalog: candidates))
    }

    func testFifthCanFailUntilSixthAndBoundedDoesNotFilterPartialCores() async throws {
        let catalog = try Catalog.bundled()
        let candidates = pool(catalog, ["tentacruel-spin", "irontreads-support", "dragapult-specs", "rillaboom-band"])
        var team = try faultLine(catalog)
        team.members = [0, 2, 3, 5].map { team.members[$0] }
        team.matchupTests = [removal]
        var goals = AdaptiveGoals()
        goals.completion.requiredMatchupTests = [removal.id]
        let request = CompletionRequest(team: team, constraints: goals.completion)
        let result = try await CompletionEngine.search(request, catalog: candidates)
        XCTAssertEqual(result.eligiblePairs, 1)
        XCTAssertEqual(result.featured.count, 1)
        XCTAssertEqual(result.partners(for: "rillaboom-band").count, 0)
        let pair = try XCTUnwrap(result.partners(for: "irontreads-support").first)
        XCTAssertEqual(pair.second.id, "tentacruel-spin")
        let adaptive = try AdaptiveEngine.finishes(result, goals: goals)
        XCTAssertEqual(adaptive.rows.count, 1)
        XCTAssertEqual(try adaptive.frontier(axes: [.defense]).count, 1)
        let evaluator = MatchupEvaluator(catalog: catalog)
        var fifth = team
        try result.apply(pair, currentRequest: request, team: &fifth, catalog: candidates, firstOnly: true)
        XCTAssertEqual(evaluator.evaluate(removal, in: fifth).status, .fail)
        let tail = CompletionRequest(team: fifth, constraints: goals.completion)
        let sixth = try await CompletionEngine.search(tail, catalog: candidates)
        XCTAssertEqual(sixth.ranked.map(\.second.id), ["tentacruel-spin"])
        try sixth.apply(XCTUnwrap(sixth.ranked.first), currentRequest: tail, team: &fifth, catalog: candidates)
        XCTAssertEqual(evaluator.evaluate(removal, in: fifth).status, .pass)
        var changed = team
        changed.matchupTests.removeAll()
        XCTAssertThrowsError(try result.apply(pair, currentRequest: request, team: &changed, catalog: candidates))

        team.members.removeLast()
        goals.completion.fifth.pinnedSet = "irontreads-support"
        goals.completion.sixth.pinnedSet = "tentacruel-spin"
        let bounded = try await AdaptiveEngine.bounded(.init(team: team, constraints: goals.completion),
                                                        goals: goals, catalog: candidates)
        XCTAssertEqual(bounded.rows.count, 2)
        for row in bounded.rows {
            let next = try bounded.proposed(row, team: team, catalog: candidates)
            XCTAssertEqual(evaluator.evaluate(removal, in: next).status, .pass)
        }
        goals.completion.sixth.pinnedSet = "rillaboom-band"
        goals.completion.fifth.pinnedSet = "dragapult-specs"
        let none = try await AdaptiveEngine.bounded(.init(team: team, constraints: goals.completion),
                                                     goals: goals, catalog: candidates)
        XCTAssertTrue(none.rows.isEmpty)
        XCTAssertTrue(none.message?.contains(removal.name) == true)
    }

    func testQuickAndDeepCanRepairDifferentTestsInDifferentEdits() async throws {
        let catalog = try Catalog.bundled()
        let original = try faultLine(catalog)
        for depth in 2...3 {
            var team = original
            for i in team.members.indices {
                team.members[i].locked = i >= depth
                guard i < depth else { continue }
                let set = team.members[i].set
                var speed = MatchupRule(kind: .speed)
                speed.subject = set.species
                speed.benchmark = try XCTUnwrap(SpeedAnalyzer.line(set: set, catalog: catalog).effective)
                team.matchupTests.append(.init(name: set.species, rule: speed))
            }
            let tests = Set(team.matchupTests.map(\.id))
            // The primary goal already passes. Each selected member needs a
            // Speed boost. Iron Treads can use Booster Energy or a Choice Scarf.
            let request = EditRequest(team: team, goal: .init(metric: .role(.hazards), desired: 1),
                                      allowed: [.item], requiredMatchupTests: tests)
            let quick = try await EditSearch.quick(request, catalog: catalog)
            let deep = try await DeepEditSearch.run(request, catalog: catalog)
            if depth == 3 {
                XCTAssertTrue(quick.results.isEmpty && quick.partials.isEmpty)
                XCTAssertTrue(quick.rejected.keys.contains { $0.contains("dragonite") })
            }
            let plan = try XCTUnwrap((depth == 2 ? quick : deep).results.first)
            XCTAssertEqual(plan.edits.count, depth)
            let next = try EditSearch.proposedTeam(for: plan, current: request, team: team, catalog: catalog)
            let evaluator = MatchupEvaluator(catalog: catalog)
            for (index, test) in next.matchupTests.enumerated() {
                let set = next.members[index].set
                let items = index == 1 ? ["choicescarf", "boosterenergy"] : ["choicescarf"]
                XCTAssertTrue(items.contains(set.item ?? ""), "\(set.species) · \(String(describing: set.item))")
                XCTAssertEqual(SpeedAnalyzer.line(set: set, catalog: catalog).effective, [204, 513, 388][index])
                XCTAssertEqual(evaluator.evaluate(test, in: next).status, .pass)
            }
            team.matchupTests[0].rule.benchmark = 10_000
            XCTAssertThrowsError(try EditSearch.proposedTeam(for: plan, current: request, team: team, catalog: catalog))
        }
    }

    func testSelectedSpeedTestCanFindANatureOutsideTemplates() async throws {
        let catalog = try Catalog.bundled()
        let candidates = pool(catalog, ["dragonite-dance"])
        var team = try faultLine(catalog)
        for i in team.members.indices { team.members[i].locked = i != 2 }
        var speed = MatchupRule(kind: .speed)
        speed.subject = "dragonite"
        speed.benchmark = 270
        let test = MatchupTest(name: "Faster Dragonite", rule: speed)
        team.matchupTests = [test]
        let request = EditRequest(team: team, goal: .init(metric: .role(.hazards), desired: 1),
                                  allowed: [.nature], requiredMatchupTests: [test.id])
        let quick = try await EditSearch.quick(request, catalog: candidates)
        XCTAssertTrue(quick.results.contains { $0.edits.first?.proposed.nature == "jolly" })
        XCTAssertTrue(quick.results.allSatisfy { ($0.after.speeds[team.members[2].id]?.effective ?? 0) > 270 })
    }

    #if canImport(JavaScriptCore)
    func testCachedCombatProofsFollowEditedSetsAndIndependentSupport() throws {
        let catalog = try Catalog.bundled()
        var team = try faultLine(catalog)
        team.members[2].set.nature = "jolly"
        var speed = MatchupRule(kind: .speed)
        speed.subject = "dragonite"
        speed.benchmark = 270
        var survival = MatchupRule(kind: .survival)
        survival.subject = "dragonite"
        survival.target = .set(team.members[4].set)
        survival.incomingMove = "Draco Meteor"
        var answer = MatchupRule(kind: .answers)
        answer.standard = .surviveKO
        answer.target = .set(team.members[4].set)
        answer.incomingMove = "Shadow Ball"
        var endgame = MatchupRule(kind: .endgame)
        endgame.subject = "dragonite"
        endgame.support = [.hazardRemoval]
        var conditions = MatchupConditions()
        conditions.own.boosts = Stats(atk: 1, spe: 1)
        endgame.finishes = [.init(target: .set(team.members[4].set), move: "Ice Spinner",
                                  incomingMove: "Shadow Ball", conditions: conditions)]
        team.matchupTests = [speed, survival, answer, endgame].map { MatchupTest(name: $0.kind.label, rule: $0) }
        let tests = team.matchupTests
        let checker = try MatchupRequirementCheck(team: team, required: Set(tests.map(\.id)), catalog: catalog)
        let evaluator = MatchupEvaluator(catalog: catalog)
        func verify(_ team: Team, failed: [UUID]) {
            let expected = tests.filter { evaluator.evaluate($0, in: team).status != .pass }.map(\.id)
            XCTAssertEqual(expected, failed)
            XCTAssertEqual(checker.failures(team.members.map(\.set)), failed)
        }
        verify(team, failed: [])
        var edited = team
        edited.members.remove(at: 1)
        verify(edited, failed: [tests[3].id])
        edited = team
        edited.members[2].set.nature = "adamant"
        verify(edited, failed: [tests[0].id, tests[3].id])
        verify(team, failed: [])
    }
    #endif
}
