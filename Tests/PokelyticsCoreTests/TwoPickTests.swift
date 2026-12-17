import Foundation
import XCTest
@testable import PokelyticsCore

@MainActor
final class TwoPickTests: XCTestCase {
    private struct Fixture {
        let catalog: Catalog
        init() throws { catalog = try Catalog.bundled() }

        func record(_ id: String) throws -> CatalogSet {
            try XCTUnwrap(catalog.sets.first { $0.id == id }, id)
        }

        func team(_ ids: [String]) throws -> Team {
            Team(catalogRevision: catalog.revision, members: try ids.map { Member(set: try record($0).set) })
        }

        func draft(_ species: String = "kingambit") -> Team {
            Team(catalogRevision: catalog.revision, members: [Member(set: PokemonSet(species: species), locked: true)])
        }

        func pool(_ builds: [CatalogSet]) -> Catalog {
            Catalog(revision: catalog.revision, species: catalog.species, moves: catalog.moves,
                    items: catalog.items, abilities: catalog.abilities, natures: catalog.natures,
                    sets: builds, learnsets: catalog.learnsets, aliases: catalog.aliases)
        }
    }

    func testEveryBundledBuildPairAndFrozenEvidence() async throws {
        let fixture = try Fixture(), catalog = fixture.catalog
        let index = RecommendationIndex(catalog: catalog)
        var team = fixture.draft()
        for evidence: RecommendationEvidence in [.typesOnly, .knownMoves, .complete] {
            var options = SearchOptions()
            if evidence == .knownMoves {
                team.members[0].set.moves = ["ironhead"]
                options.requiredRoles = [.hazards, .hazardRemoval]
            } else if evidence == .complete {
                team = try fixture.team(["dragonite-dance", "grimmsnarl-screens", "irontreads-support", "gholdengo-scarf"])
            }
            let request = RecommendationRequest(team: team, options: options)
            let report = try await RecommendationEngine.lookahead(request, catalog: catalog, index: index)
            let single = try await RecommendationEngine.search(request, catalog: catalog, index: index)
            XCTAssertEqual(report.requestID, request.id)
            XCTAssertEqual(report.bestSingle, single.ranked.first)
            XCTAssertEqual(report.greedy?.firstChoice, report.bestSingle)
            XCTAssertEqual(report.readiness, single.readiness)
            XCTAssertEqual(report.readiness.evidence, evidence)
            XCTAssertEqual(report.evaluatedPairs, 7_626)
            XCTAssertEqual(report.ranked.count, 10)
            let winner = try XCTUnwrap(report.ranked.first)
            let greedy = try XCTUnwrap(report.greedy)
            switch evidence {
            case .typesOnly:
                XCTAssertEqual(report.eligiblePairs, 7_331)
                XCTAssertEqual(winner.quarterPoints, 8)
                XCTAssertNil(winner.score.quarterPoints(for: .coverage))
                XCTAssertNil(winner.secondScore.quarterPoints(for: .role))
            case .knownMoves:
                XCTAssertEqual(report.eligiblePairs, 833)
                XCTAssertEqual(winner.quarterPoints, 90)
                XCTAssertEqual(winner.score.quarterPoints(for: .role), 28)
            case .complete:
                XCTAssertEqual(report.eligiblePairs, 6_510)
                XCTAssertEqual(winner.id, "corviknight-press|rotomwash-pivot")
                XCTAssertEqual(winner.quarterPoints, 16)
                XCTAssertEqual(greedy.quarterPoints, 11)
            default: XCTFail("Unexpected evidence")
            }
            var pairs = Set<Set<Int>>()
            for plan in report.ranked {
                let numbers = [plan.first, plan.second].compactMap { catalog.effectiveSpecies(for: $0.set)?.num }
                XCTAssertEqual(Set(numbers).count, 2)
                XCTAssertTrue(pairs.insert(Set(numbers)).inserted)
                XCTAssertEqual(plan.validation, evidence == .complete ? .local : .draft)
                XCTAssertEqual(plan.before, single.baseline)
                XCTAssertEqual(plan.evidence, evidence)
                XCTAssertEqual(plan.firstScore.evidence, evidence)
                XCTAssertEqual(plan.secondScore.evidence, evidence)
                XCTAssertEqual(plan.firstScore.quarterPoints + plan.secondScore.quarterPoints, plan.quarterPoints)
                XCTAssertTrue(options.requiredRoles.allSatisfy { plan.after.roles[$0]?.isEmpty == false })
                var copy = team
                copy.members.append(Member(id: plan.firstID, set: plan.first.set))
                XCTAssertEqual(plan.intermediate, TeamAnalyzer.analyze(copy, catalog: catalog))
                copy.members.append(Member(id: plan.secondID, set: plan.second.set))
                XCTAssertEqual(plan.after, TeamAnalyzer.analyze(copy, catalog: catalog))
                XCTAssertEqual(plan.score, TeamScorer.compare(before: single.baseline, after: plan.after,
                                                             profile: options.profile, evidence: evidence))
            }
        }
    }

    /// A deliberately small independent reference: validate full teams, derive
    /// snapshots afresh and score every pair. No compact counts or index here.
    func testIndependentEnumerationVersusGreedy() async throws {
        let fixture = try Fixture()
        let team = try fixture.team(["dragonite-dance", "grimmsnarl-screens", "irontreads-support", "gholdengo-scarf"])
        let builds = try ["corviknight-press", "corviknight-pivot", "rotomwash-pivot", "rotomwash-scarf",
                          "pelipper-specs", "dragapult-specs", "greattusk-bulky", "ironvaliant-mixed",
                          "primarina-pivot", "meowscarada-scarf", "rillaboom-band", "scizor-band",
                          "thundurustherian-plot", "azumarill-drum", "porygon2-room"].map(fixture.record)
        let catalog = fixture.pool(builds)
        let before = TeamAnalyzer.analyze(team, catalog: catalog)
        for profile in [ScoringProfile(), ScoringProfile(typeWeights: [.ground: 3, .fire: 0], roleWeights: [.hazards: 9])] {
            var options = SearchOptions()
            options.profile = profile
            let request = RecommendationRequest(team: team, options: options)
            let report = try await RecommendationEngine.lookahead(request, catalog: catalog)
            func points(_ additions: [CatalogSet]) -> Int? {
                var copy = team
                copy.members += additions.map { Member(set: $0.set) }
                guard TeamValidator.issues(copy, catalog: catalog).allSatisfy({ $0.severity == .warning }) else { return nil }
                let after = TeamAnalyzer.analyze(copy, catalog: catalog)
                return TeamScorer.compare(before: before, after: after, profile: profile).quarterPoints
            }
            let singles = try builds.map { ($0, try XCTUnwrap(points([$0]))) }.sorted {
                if $0.1 != $1.1 { return $0.1 > $1.1 }
                return ($0.0.set.species, $0.0.id) < ($1.0.set.species, $1.0.id)
            }
            var scores = [Set<String>: Int]()
            var best = [Set<String>: Int]()
            for (i, a) in singles.enumerated() {
                for b in singles.dropFirst(i + 1) {
                    guard let total = points([a.0, b.0]) else { continue }
                    scores[[a.0.id, b.0.id]] = total
                    let species: Set<String> = [a.0.set.species, b.0.set.species]
                    best[species] = max(best[species] ?? Int.min, total)
                }
            }
            let first = try XCTUnwrap(singles.first?.0)
            let greedy = try XCTUnwrap(report.greedy)
            XCTAssertEqual(report.eligiblePairs, scores.count)
            XCTAssertEqual(report.ranked.map(\.quarterPoints), Array(best.values.sorted(by: >).prefix(10)))
            for pair in report.ranked {
                XCTAssertEqual(pair.quarterPoints, scores[[pair.first.id, pair.second.id]])
            }
            XCTAssertEqual(greedy.first, first)
            XCTAssertEqual(greedy.quarterPoints, scores.filter { $0.key.contains(first.id) }.values.max())
            if profile == ScoringProfile() {
                XCTAssertLessThan(greedy.quarterPoints, try XCTUnwrap(report.ranked.first?.quarterPoints), first.id)
            }
            let reordered = try await RecommendationEngine.lookahead(request, catalog: fixture.pool(builds.reversed()))
            XCTAssertEqual(report.ranked, reordered.ranked)
        }
    }

    func testPairCanSatisfyRequirementsNeitherBuildMeetsAlone() async throws {
        let fixture = try Fixture()
        let catalog = try fixture.pool(["corviknight-pivot", "clefable-rocks"].map(fixture.record))
        var options = SearchOptions()
        options.requiredRoles = [.hazards, .hazardRemoval]
        options.candidateRoles = [.hazards, .hazardRemoval]
        options.keepCoverage = [.normal, .dragon]
        options.resist = [.dark, .ground]
        var team = fixture.draft()
        let request = RecommendationRequest(team: team, options: options)
        let report = try await RecommendationEngine.lookahead(request, catalog: catalog)
        let plan = try XCTUnwrap(report.ranked.first, report.message ?? "")
        XCTAssertEqual(report.evaluatedPairs, 1)
        XCTAssertEqual(report.eligiblePairs, 1)
        XCTAssertNil(report.bestSingle)
        XCTAssertNil(report.greedy)
        XCTAssertNil(plan.firstChoice)
        XCTAssertEqual(plan.evidence, .typesOnly)
        XCTAssertNil(plan.score.quarterPoints(for: .role))
        _ = try RecommendationEngine.apply(plan, currentRequest: request, team: &team, catalog: catalog)
        XCTAssertEqual(team.members.count, 3)
        XCTAssertTrue(team.members[0].locked)
    }

    func testRecoveryRespectsJointFiltersAndOneMatchingIdentity() async throws {
        let fixture = try Fixture()
        let catalog = try fixture.pool(["corviknight-pivot", "clefable-rocks"].map(fixture.record))
        var options = SearchOptions()
        options.query = "clefable"
        options.pinnedSet = "corviknight-pivot"
        let team = fixture.draft()
        let request = RecommendationRequest(team: team, options: options)
        let conflict = try await RecommendationEngine.lookahead(request, catalog: catalog)
        XCTAssertTrue(conflict.ranked.isEmpty)
        XCTAssertEqual(conflict.restoredByRemoving, [.name: 1, .pin("corviknight-pivot"): 1])
        let changes = conflict.filterChanges(for: request, catalog: catalog)
        XCTAssertEqual(changes.count, 2)
        for change in changes {
            let next = RecommendationRequest(team: team, options: change.options)
            let repaired = try await RecommendationEngine.lookahead(next, catalog: catalog)
            XCTAssertEqual(repaired.eligiblePairs, change.count)
            XCTAssertTrue(conflict.filterChanges(for: next, catalog: catalog).isEmpty)
        }

        options.query = ""
        options.excludedSpecies = ["Clefable"]
        func blocked(_ filters: SearchOptions) async throws -> TwoPickReport {
            let request = RecommendationRequest(team: team, options: filters)
            return try await RecommendationEngine.lookahead(request, catalog: catalog)
        }
        let excluded = try await blocked(options)
        XCTAssertEqual(excluded.restoredByRemoving, [.excludedSpecies("clefable"): 1])
        options.reduceWeaknesses = [.ground]
        let twoReasons = try await blocked(options)
        XCTAssertTrue(twoReasons.restoredByRemoving.isEmpty)
        options.excludedSpecies.removeAll()
        let impossible = try await blocked(options)
        XCTAssertEqual(impossible.restoredByRemoving, [.fewerWeaknesses(.ground): 1])
    }
}

extension TwoPickTests {
    func testSavedSourcesValidationProvenanceAndMixedRecovery() async throws {
        let fixture = try Fixture()
        let ids = ["corviknight-pivot", "clefable-rocks", "dragonite-band"]
        let catalog = try fixture.pool(ids.map(fixture.record))
        var saved = try fixture.team(ids)
        saved.members[2].set.level = 99  // Still a legal level, but no longer the proven set.
        let team = fixture.draft("primarina")
        var options = SearchOptions()
        options.scope = .saved
        let request = RecommendationRequest(team: team, options: options, savedTeams: [saved])
        let report = try await RecommendationEngine.lookahead(request, catalog: catalog)
        let plan = try XCTUnwrap(report.ranked.first)
        XCTAssertEqual(report.evaluatedPairs, 3)
        XCTAssertEqual(report.eligiblePairs, 1)
        XCTAssertTrue(plan.first.id.hasPrefix("saved/"))
        XCTAssertTrue(plan.second.id.hasPrefix("saved/"))
        XCTAssertEqual(Set([plan.first.set, plan.second.set]), Set(saved.members.prefix(2).map(\.set)))
        var copy = team
        _ = try RecommendationEngine.apply(plan, currentRequest: request, team: &copy, catalog: catalog)
        XCTAssertEqual(copy.members.suffix(2).map(\.set), [plan.first.set, plan.second.set])

        // A pinned saved build has exactly two eligible partners outside the
        // collection. Do not count a same-species variant or a hidden-only pair.
        saved.members.removeLast(2)
        options.pinnedSet = "saved/\(saved.id.uuidString)/\(saved.members[0].id.uuidString)"
        let pinned = RecommendationRequest(team: team, options: options, savedTeams: [saved])
        let hidden = try await RecommendationEngine.lookahead(pinned, catalog: catalog)
        XCTAssertEqual(hidden.evaluatedPairs, 0)
        XCTAssertEqual(hidden.restoredByRemoving, [.savedOnly: 2])
        let change = try XCTUnwrap(hidden.filterChanges(for: pinned, catalog: catalog).first)
        let all = RecommendationRequest(team: team, options: change.options, savedTeams: [saved])
        let expanded = try await RecommendationEngine.lookahead(all, catalog: catalog)
        XCTAssertEqual(expanded.eligiblePairs, change.count)
        XCTAssertTrue(expanded.ranked.allSatisfy { $0.first.id == options.pinnedSet || $0.second.id == options.pinnedSet })

        options.scope = .catalog
        let catalogOnly = RecommendationRequest(team: team, options: options, savedTeams: [saved])
        let reversed = try await RecommendationEngine.lookahead(catalogOnly, catalog: catalog)
        XCTAssertEqual(reversed.restoredByRemoving[.catalogOnly], 2)
        XCTAssertTrue(reversed.message?.contains("outside") == true)
    }

    func testAtomicApplyAndUndoAndIndependentFirstPick() async throws {
        let fixture = try Fixture()
        let records = try ["corviknight-pivot", "clefable-rocks"].map(fixture.record)
        let catalog = fixture.pool(records)
        let before = fixture.draft()
        let request = RecommendationRequest(team: before)
        let report = try await RecommendationEngine.lookahead(request, catalog: catalog)
        let plan = try XCTUnwrap(report.ranked.first)
        var copy = before
        let reopened = RecommendationRequest(team: before)
        XCTAssertThrowsError(try RecommendationEngine.apply(plan, currentRequest: reopened, team: &copy, catalog: catalog))
        let retired = fixture.pool([plan.first])
        XCTAssertThrowsError(try RecommendationEngine.apply(plan, currentRequest: request, team: &copy, catalog: retired))
        XCTAssertEqual(copy, before)
        copy.members[0].locked = false
        let changed = copy
        XCTAssertThrowsError(try RecommendationEngine.apply(plan, currentRequest: request, team: &copy, catalog: catalog))
        XCTAssertEqual(copy, changed)

        var single = before
        let first = try XCTUnwrap(plan.firstChoice)
        _ = try RecommendationEngine.apply(first, currentRequest: request, team: &single, catalog: catalog)
        XCTAssertEqual(TeamAnalyzer.analyze(single, catalog: catalog), plan.intermediate)
        XCTAssertEqual(single.members.last?.id, plan.firstID)

        copy = before
        let undo = try RecommendationEngine.apply(plan, currentRequest: request, team: &copy, catalog: catalog)
        XCTAssertEqual(copy.members.first, before.members.first)
        XCTAssertEqual(copy.members.suffix(2).map(\.id), [plan.firstID, plan.secondID])
        XCTAssertEqual(copy.members.suffix(2).map(\.set), [plan.first.set, plan.second.set])
        XCTAssertNotEqual(plan.firstID, plan.secondID)
        XCTAssertEqual(undo.incomingID, plan.secondID)
        XCTAssertEqual(copy.editRevision, before.editRevision + 1)
        XCTAssertEqual(TeamAnalyzer.analyze(copy, catalog: catalog), plan.after)
        XCTAssertThrowsError(try RecommendationEngine.apply(plan, currentRequest: request, team: &copy, catalog: catalog))
        var edited = copy
        edited.members[2].locked = true
        XCTAssertThrowsError(try undo.restore(team: &edited))
        try undo.restore(team: &copy)
        XCTAssertEqual(copy.members, before.members)
        XCTAssertEqual(copy.editRevision, before.editRevision + 2)
        XCTAssertThrowsError(try RecommendationEngine.apply(plan, currentRequest: request, team: &copy, catalog: catalog))
    }

    func testSpeciesClauseNicknameAndPendingMetadata() async throws {
        let fixture = try Fixture()
        func modified(_ id: String, validated: Bool = true, _ edit: (inout PokemonSet) -> Void = { _ in }) throws -> CatalogSet {
            var set = try fixture.record(id).set
            edit(&set)
            return CatalogSet(id: id, purpose: "", set: set, validated: validated)
        }
        let builds = try [
            modified("corviknight-pivot") { $0.nickname = "Twin" },
            modified("clefable-rocks") { $0.nickname = "Twin" },
            modified("clefable-wish"),
            modified("rotomwash-pivot") { $0.nature = nil },
            modified("dragonite-band", validated: false),
            modified("kingambit-endgame")
        ]
        let catalog = fixture.pool(builds)
        let request = RecommendationRequest(team: fixture.draft())
        let report = try await RecommendationEngine.lookahead(request, catalog: catalog)
        XCTAssertEqual(report.evaluatedPairs, 15)
        XCTAssertEqual(report.eligiblePairs, 1)
        let pair = try XCTUnwrap(report.ranked.first)
        XCTAssertEqual(Set([pair.first.id, pair.second.id]), ["clefable-wish", "corviknight-pivot"])
        XCTAssertTrue(report.restoredByRemoving.isEmpty)
        XCTAssertEqual(report.reasons[.team("Each nickname must be unique.")], 1)
    }

    func testOpenSlotsModeHardErrorsStaleIndexAndCancellation() async throws {
        let fixture = try Fixture(), catalog = fixture.catalog
        let sample = try fixture.team(["kingambit-endgame", "dragonite-band", "irontreads-support",
                                      "clefable-rocks", "primarina-pivot", "dragapult-specs"])
        for size in 0...6 {
            var team = sample
            team.members = Array(team.members.prefix(size))
            let result = try await RecommendationEngine.lookahead(RecommendationRequest(team: team), catalog: catalog)
            XCTAssertEqual(result.ranked.isEmpty, !(1...4).contains(size))
            if size == 0 || size > 4 {
                XCTAssertEqual(result.evaluatedPairs, 0)
                XCTAssertNotNil(result.message)
            }
        }
        let swap = RecommendationRequest(team: fixture.draft(), options: .init(mode: .swap))
        let wrongMode = try await RecommendationEngine.lookahead(swap, catalog: catalog)
        XCTAssertTrue(wrongMode.ranked.isEmpty)
        var draft = fixture.draft()
        draft.members[0].set.moves = ["unresolved"]
        let denied = try await RecommendationEngine.lookahead(RecommendationRequest(team: draft), catalog: catalog)
        XCTAssertEqual(denied.readiness.blocking.first?.memberID, draft.members[0].id)
        XCTAssertEqual(denied.evaluatedPairs, 0)
        let request = RecommendationRequest(team: fixture.draft())
        let stale = RecommendationIndex(catalog: Catalog(revision: "old"))
        do {
            _ = try await RecommendationEngine.lookahead(request, catalog: catalog, index: stale)
            XCTFail("Accepted stale index")
        } catch RecommendationFailure.stale {}
        let task = Task {
            try await RecommendationEngine.lookahead(request, catalog: catalog)
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Returned a cancelled ranking")
        } catch is CancellationError {}
    }
}
