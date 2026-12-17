import Foundation
import XCTest
@testable import PokelyticsCore

@MainActor
final class RecommendationTests: XCTestCase {
    private let six = ["kingambit-endgame", "irontreads-support", "dragonite-dance",
                       "primarina-pivot", "dragapult-specs", "clefable-rocks"]

    private func team(_ ids: [String], _ catalog: Catalog) throws -> Team {
        let members = try ids.map { id in
            let record = try XCTUnwrap(catalog.sets.first(where: { $0.id == id && $0.validated }), id)
            return Member(set: record.set)
        }
        return Team(name: "Trial", catalogRevision: catalog.revision, members: members)
    }

    func testPreviewCancelApplyUndoAndStaleRejection() async throws {
        let catalog = try Catalog.bundled()
        var draft = try team(Array(six.prefix(3)), catalog)
        let original = draft
        var options = SearchOptions(mode: .swap)
        options.pinnedSet = "rillaboom-band"
        options.pinnedOutgoing = draft.members[0].id
        options.resist = [.ground]
        let request = RecommendationRequest(team: draft, options: options)
        let report = try await RecommendationEngine.search(request, catalog: catalog)
        let swap = try XCTUnwrap(report.ranked.first, report.message ?? "")
        XCTAssertEqual(report.ranked.count, 1)
        XCTAssertEqual(swap.before.defense[.ground]?.weak, 2)
        XCTAssertEqual(swap.before.defense[.ground]?.immune, 1)
        XCTAssertEqual(swap.after.defense[.ground]?.weak, 1)
        XCTAssertEqual(swap.after.defense[.ground]?.immune, 1)
        XCTAssertEqual(swap.after.defense[.ground]?.resistant, 1)
        XCTAssertEqual(swap.validation, .local)
        XCTAssertEqual(original, draft)

        // Revisiting identical controls gives a different identity even when no roster edit occurred.
        let reopened = RecommendationRequest(team: draft, options: options)
        XCTAssertThrowsError(try RecommendationEngine.apply(swap, currentRequest: reopened, team: &draft, catalog: catalog))
        let refreshed = try await RecommendationEngine.search(reopened, catalog: catalog)
        let fresh = try XCTUnwrap(refreshed.ranked.first)
        let undo = try RecommendationEngine.apply(fresh, currentRequest: reopened, team: &draft, catalog: catalog)
        XCTAssertEqual(draft.id, original.id)
        XCTAssertEqual(draft.members[0].id, undo.incomingID)
        XCTAssertNotEqual(draft.members[0].id, original.members[0].id)
        XCTAssertEqual(draft.members[1...], original.members[1...])
        XCTAssertEqual(TeamAnalyzer.analyze(draft, catalog: catalog), fresh.after)
        XCTAssertThrowsError(try RecommendationEngine.apply(fresh, currentRequest: reopened, team: &draft, catalog: catalog))
        let edited = draft
        draft.members[1].set.level = 50
        XCTAssertThrowsError(try undo.restore(team: &draft))
        draft = edited
        try undo.restore(team: &draft)
        XCTAssertEqual(draft.members, original.members)
        XCTAssertGreaterThan(draft.editRevision, edited.editRevision)
        XCTAssertThrowsError(try RecommendationEngine.apply(fresh, currentRequest: reopened, team: &draft, catalog: catalog))
    }

    func testFullRosterConstraintsCostsAndLocks() async throws {
        let catalog = try Catalog.bundled()
        let roster = try team(six, catalog)
        var options = SearchOptions()
        options.pinnedSet = "rillaboom-band"
        options.profile.typeWeights[.ground] = 2
        func retrieve(_ team: Team, _ options: SearchOptions) async throws -> SearchReport {
            try await RecommendationEngine.search(RecommendationRequest(team: team, options: options), catalog: catalog)
        }
        let open = try await retrieve(roster, options)
        XCTAssertEqual(open.ranked.map(\.score.quarterPoints), [12, 10, 8, -3, -4, -8])
        XCTAssertEqual(open.ranked.first?.outgoingID, roster.members[4].id)
        XCTAssertEqual(open.groups.count, 1)
        XCTAssertEqual(open.groups.first?.choices.count, 6)

        options.reduceWeaknesses.insert(.ground)
        let fewer = try await retrieve(roster, options)
        XCTAssertEqual(fewer.ranked.map(\.outgoingID), [roster.members[0].id, roster.members[1].id])
        options.profile.typeWeights[.ground] = 1
        let costs = try await retrieve(roster, options)
        XCTAssertEqual(costs.ranked.map(\.score.quarterPoints), [-2, -15])
        XCTAssertTrue(costs.message?.contains("Keeping this team scores 0") == true)

        options.requiredRoles = [.hazardRemoval]
        let retaining = try await retrieve(roster, options)
        XCTAssertEqual(retaining.ranked.map(\.outgoingID), [roster.members[0].id])
        var locked = roster
        locked.members[0].locked = true
        let impossible = try await retrieve(locked, options)
        XCTAssertTrue(impossible.ranked.isEmpty)
        XCTAssertEqual(impossible.restoredByRemoving[.teamRole(.hazardRemoval)], 1)
        XCTAssertNil(impossible.restoredByRemoving[.locked])
        for slot in locked.members.indices { locked.members[slot].locked = true }
        let none = try await retrieve(locked, options)
        XCTAssertEqual(none.message, "All slots are locked.")

        let seventh = try await retrieve(roster, SearchOptions(mode: .add))
        XCTAssertTrue(seventh.ranked.isEmpty)
    }

    func testPartialEvaluationStartersFiltersAndSavedSets() async throws {
        let catalog = try Catalog.bundled()
        let empty = Team(catalogRevision: catalog.revision)
        let saved = try team(["rillaboom-band"], catalog)
        var options = SearchOptions()
        options.scope = .saved
        options.resist = [.ground, .water]
        options.query = "Rillaboom"
        let verified = RecommendationRequest(team: empty, options: options, savedTeams: [saved])
        let starters = try await RecommendationEngine.search(verified, catalog: catalog)
        let choice = try XCTUnwrap(starters.ranked.first)
        XCTAssertNil(choice.quarterPoints)
        XCTAssertEqual(choice.validation, .full)
        XCTAssertTrue(choice.incoming.id.contains(saved.members[0].id.uuidString))
        var draft = empty
        _ = try RecommendationEngine.apply(choice, currentRequest: verified, team: &draft, catalog: catalog)
        XCTAssertEqual(draft.members[0].set, saved.members[0].set)

        var modified = saved
        modified.members[0].set.evs.hp = 1
        let unknown = RecommendationRequest(team: empty, options: options, savedTeams: [modified])
        let uncertified = try await RecommendationEngine.search(unknown, catalog: catalog)
        XCTAssertTrue(uncertified.ranked.isEmpty)
        XCTAssertEqual(uncertified.exclusions["Set lacks upstream validation"], 1)

        options.resist.insert(.fire)
        let resistance = RecommendationRequest(team: empty, options: options, savedTeams: [saved])
        let none = try await RecommendationEngine.search(resistance, catalog: catalog)
        XCTAssertTrue(none.ranked.isEmpty)
        XCTAssertEqual(none.restoredByRemoving[.resistance(.fire)], 1)

        draft.members[0].set.moves = ["unresolved"]
        let partial = try await RecommendationEngine.search(RecommendationRequest(team: draft), catalog: catalog)
        XCTAssertTrue(partial.ranked.isEmpty)
        XCTAssertFalse(partial.baseline.missing.isEmpty)
        XCTAssertEqual(partial.baseline.defense[.ground]?.resistant, 1)
    }

    func testExplicitDefaultsDoNotProposeIdenticalSwap() async throws {
        let catalog = try Catalog.bundled()
        var saved = try team(["rillaboom-band"], catalog)
        saved.members[0].set.explicitEVStats = Set(Stat.allCases)
        saved.members[0].set.explicitIVStats = Set(Stat.allCases)
        saved.members[0].set.explicitLevel = true
        saved.members[0].set.shiny = false
        saved.members[0].set.happiness = 255
        var options = SearchOptions(mode: .swap)
        options.pinnedSet = "rillaboom-band"
        let request = RecommendationRequest(team: saved, options: options)
        let report = try await RecommendationEngine.search(request, catalog: catalog)
        XCTAssertTrue(report.ranked.isEmpty)
        XCTAssertEqual(report.reasons[.identical], 1)

        options = SearchOptions(mode: .add)
        options.scope = .saved
        let empty = Team(catalogRevision: catalog.revision)
        let imported = RecommendationRequest(team: empty, options: options, savedTeams: [saved])
        let reused = try await RecommendationEngine.search(imported, catalog: catalog)
        XCTAssertEqual(reused.ranked.first?.incoming.set, saved.members[0].set)
    }

    func testChangingCollectionExplainsUnavailablePinsAndCountsOnlyEligibleRestorations() async throws {
        let catalog = try Catalog.bundled()
        var roster = try team(Array(six.prefix(3)), catalog)
        roster.members[1].locked = true
        let saved = try team(["rillaboom-band"], catalog)
        var options = SearchOptions(mode: .swap)
        options.scope = .saved
        options.pinnedSet = "rillaboom-band"
        options.reduceWeaknesses = [.ground]

        func search(_ options: SearchOptions) async throws -> SearchReport {
            let request = RecommendationRequest(team: roster, options: options, savedTeams: [saved])
            return try await RecommendationEngine.search(request, catalog: catalog)
        }

        // Removing the collection limit permits only Kingambit. Iron Treads stays
        // locked and replacing Dragonite would not reduce Ground weaknesses.
        let hidden = try await search(options)
        XCTAssertTrue(hidden.ranked.isEmpty)
        XCTAssertTrue(hidden.message?.contains("outside") == true)
        XCTAssertEqual(hidden.restoredByRemoving[.pin("rillaboom-band")], 1)
        XCTAssertEqual(hidden.relaxations["Saved teams only"], 1)

        options.scope = .all
        let expanded = try await search(options)
        XCTAssertEqual(expanded.ranked.map(\.outgoingID), [roster.members[0].id])

        options.scope = .catalog
        options.pinnedSet = "saved/\(saved.id.uuidString)/\(saved.members[0].id.uuidString)"
        let reverse = try await search(options)
        XCTAssertEqual(reverse.relaxations["Catalog only"], 1)
        options.resist = [.fire]
        let conflict = try await search(options)
        XCTAssertTrue(conflict.ranked.isEmpty)
        XCTAssertNil(conflict.relaxations["Catalog only"])
        XCTAssertNil(conflict.restoredByRemoving[.resistance(.fire)])

        options.pinnedSet = "saved/deleted"
        let deleted = try await search(options)
        XCTAssertTrue(deleted.message?.contains("no longer available") == true)
        XCTAssertNil(deleted.relaxations["Catalog only"])
    }

    func testSwapPinsExplainLockedAndRemovedMembersWithoutBlockingAdditions() async throws {
        let catalog = try Catalog.bundled()
        var roster = try team(Array(six.prefix(3)), catalog)
        roster.members[0].locked = true
        var options = SearchOptions(mode: .swap)
        options.pinnedSet = "rillaboom-band"
        options.pinnedOutgoing = roster.members[0].id
        func search(_ options: SearchOptions) async throws -> SearchReport {
            try await RecommendationEngine.search(RecommendationRequest(team: roster, options: options), catalog: catalog)
        }
        let locked = try await search(options)
        XCTAssertTrue(locked.ranked.isEmpty)
        XCTAssertTrue(locked.message?.contains("locked") == true)
        XCTAssertEqual(locked.restoredByRemoving[.pinOutgoing], 2)
        XCTAssertNil(locked.restoredByRemoving[.locked])

        options.pinnedOutgoing = UUID()
        let removed = try await search(options)
        XCTAssertTrue(removed.ranked.isEmpty)
        XCTAssertTrue(removed.message?.contains("no longer on the team") == true)
        XCTAssertEqual(removed.restoredByRemoving[.pinOutgoing], 2)

        options.mode = .add
        let additions = try await search(options)
        XCTAssertEqual(additions.ranked.map(\.change), [.add("rillaboom-band")])
    }

    func testSpeciesAliasesShareSearchGroupsAndExclusions() async throws {
        let catalog = try Catalog.bundled()
        let roster = try team(["kingambit-endgame"], catalog)
        var saved = try team(["rotomwash-pivot"], catalog)
        saved.members[0].set.species = "rotomw"
        var options = SearchOptions()
        options.scope = .all
        func search(_ options: SearchOptions) async throws -> SearchReport {
            let request = RecommendationRequest(team: roster, options: options, savedTeams: [saved])
            return try await RecommendationEngine.search(request, catalog: catalog)
        }
        options.query = "Rotom Wash"
        options.species = "Rotom-W"
        let matches = try await search(options)
        XCTAssertEqual(matches.groups.map(\.species), ["rotomwash"])
        let verified = catalog.sets.filter { $0.validated && $0.set.species == "rotomwash" }
        let choices = try XCTUnwrap(matches.groups.first?.choices)
        XCTAssertEqual(choices.count, verified.count + 1)
        XCTAssertTrue(Set(verified.map(\.id)).isSubset(of: Set(choices.map(\.incoming.id))))
        XCTAssertTrue(choices.contains { $0.incoming.id.contains(saved.members[0].id.uuidString) })

        options.query = ""
        options.species = nil
        options.excludedSpecies = ["rotomwash"]
        let filtered = try await search(options)
        XCTAssertEqual(filtered.reasons[.excludedSpecies("rotomwash")], verified.count + 1)
        XCTAssertFalse(filtered.ranked.contains { catalog.resolve($0.incoming.set.species) == "rotomwash" })
    }

    func testIncompleteRosterNamesMissingBuildFieldsAlongsideUnknownMoves() async throws {
        let catalog = try Catalog.bundled()
        var draft = try team(Array(six.prefix(2)), catalog)
        draft.members[0].set.ability = nil
        draft.members[1].set.nature = nil
        draft.members[1].set.moves = ["missing-move"]
        let report = try await RecommendationEngine.search(RecommendationRequest(team: draft), catalog: catalog)
        XCTAssertTrue(report.isPartial)
        XCTAssertTrue(report.ranked.isEmpty)
        let message = try XCTUnwrap(report.message)
        XCTAssertTrue(message.contains("Kingambit · Choose an ability."))
        XCTAssertTrue(message.contains("Iron Treads · Choose a nature"))
        XCTAssertTrue(message.contains("Iron Treads has an unresolved move"))
        XCTAssertEqual(report.baseline.defense[.ground]?.weak, 2)
    }

    func testCompiledFiltersMatchFullRosterAnalysis() async throws {
        let catalog = try Catalog.bundled()
        let index = RecommendationIndex(catalog: catalog)
        for record in catalog.sets {
            let features = TeamAnalyzer.compile(record.set, catalog: catalog)
            for type in PokeType.allCases {
                XCTAssertEqual(features.coverageMask.contains(type), features.coverage[type] != nil)
                XCTAssertEqual(features.stabMask.contains(type), features.stab[type] != nil)
            }
            for role in UtilityRole.allCases {
                XCTAssertEqual(features.roleMask.contains(role), features.utility[role] != nil)
            }
        }

        // Independently rebuild the applied roster for every legal, unlocked
        // action. Filtering that evidence must give exactly the indexed results.
        for (count, mode) in [(3, ActionMode.add), (3, .swap), (6, .swap)] {
            var roster = try team(Array(six.prefix(count)), catalog)
            roster.members[2].locked = true
            let request = RecommendationRequest(team: roster, options: SearchOptions(mode: mode))
            let all = try await RecommendationEngine.search(request, catalog: catalog, index: index)
            XCTAssertFalse(all.ranked.isEmpty)
            for choice in all.ranked {
                var copy = roster
                _ = try RecommendationEngine.apply(choice, currentRequest: request, team: &copy, catalog: catalog)
                let recomputed = TeamAnalyzer.analyze(copy, catalog: catalog)
                XCTAssertEqual(choice.after, recomputed)
                XCTAssertEqual(choice.score, TeamScorer.compare(before: all.baseline, after: recomputed))
                for row in recomputed.defense.values {
                    XCTAssertEqual(row.weak, row.providers(taking: 2).count + row.providers(taking: 4).count)
                    XCTAssertEqual(row.fourfold, row.providers(taking: 4).count)
                    XCTAssertEqual(row.resistant, row.providers(taking: 0.25).count + row.providers(taking: 0.5).count)
                    XCTAssertEqual(row.immune, row.providers(taking: 0).count)
                    XCTAssertEqual(row.neutral, row.providers(taking: 1).count)
                }
            }
            var filters: [SearchOptions] = []
            for role in UtilityRole.allCases {
                var options = request.options
                options.requiredRoles = [role]
                filters.append(options)
            }
            var mixed = request.options
            mixed.keepCoverage = [.water, .fairy]
            mixed.requiredRoles = [.hazardRemoval, .hazards]
            filters.append(mixed)
            mixed.reduceWeaknesses = [.ground]
            filters.append(mixed)
            for options in filters {
                let narrowed = RecommendationRequest(team: roster, options: options)
                let actual = try await RecommendationEngine.search(narrowed, catalog: catalog, index: index)
                let expected = all.ranked.filter { choice in
                    options.requiredRoles.allSatisfy { choice.after.roles[$0]?.isEmpty == false }
                        && options.keepCoverage.allSatisfy { (choice.after.offense[$0]?.count ?? 0) > 0 }
                        && options.reduceWeaknesses.allSatisfy {
                            (choice.after.defense[$0]?.weak ?? 0) < (all.baseline.defense[$0]?.weak ?? 0)
                        }
                }
                XCTAssertEqual(actual.ranked.map(\.id), expected.map(\.id))
                XCTAssertEqual(actual.ranked.map(\.quarterPoints), expected.map(\.quarterPoints))
            }
        }
    }

    func testConcurrentRequestsAndCancellation() async throws {
        let catalog = try Catalog.bundled()
        let roster = try team(six, catalog)
        var options = SearchOptions()
        options.pinnedSet = "rillaboom-band"
        let first = RecommendationRequest(team: roster, options: options)
        let second = RecommendationRequest(team: roster, options: options)
        let index = RecommendationIndex(catalog: catalog)
        async let one = RecommendationEngine.search(first, catalog: catalog, index: index)
        async let two = RecommendationEngine.search(second, catalog: catalog, index: index)
        let (a, b) = try await (one, two)
        XCTAssertNotEqual(a.requestID, b.requestID)
        XCTAssertEqual(a.ranked.map(\.id), b.ranked.map(\.id))
        XCTAssertEqual(a.ranked.map(\.score.quarterPoints), b.ranked.map(\.score.quarterPoints))
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await RecommendationEngine.search(first, catalog: catalog, index: index)
        }
        do {
            _ = try await cancelled.value
            XCTFail("Superseded search returned results.")
        } catch is CancellationError {}
    }
}
