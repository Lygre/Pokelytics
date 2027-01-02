import Foundation
import XCTest
@testable import PokelyticsCore

@MainActor
final class ProgressiveRecommendationTests: XCTestCase {
    private struct Fixture {
        let catalog: Catalog
        let index: RecommendationIndex

        init() throws {
            catalog = try Catalog.bundled()
            index = RecommendationIndex(catalog: catalog)
        }

        func team(_ species: String...) -> Team {
            Team(catalogRevision: catalog.revision, members: species.map { Member(set: PokemonSet(species: $0)) })
        }

        func build(_ id: String) throws -> PokemonSet {
            try XCTUnwrap(catalog.sets.first { $0.id == id && $0.validated }?.set, id)
        }

        func search(_ team: Team, _ options: SearchOptions = .init(), saved: [Team] = []) async throws -> SearchReport {
            let request = RecommendationRequest(team: team, options: options, savedTeams: saved)
            return try await RecommendationEngine.search(request, catalog: catalog, index: index)
        }
    }

    func testOnlyFourMovesPerMemberDisplayCompleteWithoutChangingTheScoringTier() async throws {
        let f = try Fixture()
        var team = f.team()
        let blank = try await f.search(team)
        XCTAssertEqual(blank.readiness.displayEvidence, .starter)
        let king = try f.build("kingambit-endgame")
        team.members = [Member(set: king)]
        for count in [0, 1, 2, 3, 4, 3] {
            team.members[0].set.moves = Array(king.moves.prefix(count))
            let report = try await f.search(team)
            let displayed: RecommendationEvidence = count == 0 ? .typesOnly : (count == 4 ? .complete : .knownMoves)
            XCTAssertEqual(report.readiness.displayEvidence, displayed, "Move count: \(count)")
            XCTAssertEqual(report.readiness.evidence, count == 0 ? .typesOnly : .complete)
            XCTAssertFalse(report.ranked.isEmpty)
            XCTAssertTrue(report.ranked.allSatisfy { $0.displayEvidence == displayed })
            if count > 0 {
                XCTAssertTrue(report.readiness.pending.isEmpty)
                XCTAssertTrue(report.ranked.allSatisfy { $0.validation == .local && $0.evidence == .complete })
            }
        }
        for id in ["irontreads-support", "dragonite-dance", "primarina-pivot"] {
            team.members.append(Member(set: try f.build(id)))
        }
        let finish = try await CompletionEngine.search(CompletionRequest(team: team), catalog: f.catalog, index: f.index)
        XCTAssertEqual(finish.readiness.evidence, .complete)
        XCTAssertEqual(finish.readiness.displayEvidence, .knownMoves)
        XCTAssertFalse(finish.ranked.isEmpty)
        team.members[0].set = king
        team.members[3].set.nature = nil
        let pending = try await f.search(team)
        XCTAssertEqual(pending.readiness.displayEvidence, .knownMoves)
        team.members[3].set = try f.build("primarina-pivot")
        let complete = try await f.search(team)
        XCTAssertEqual(complete.readiness.displayEvidence, .complete)
    }

    func testSpeciesOnlyAtEveryOpenSlot() async throws {
        let fixture = try Fixture(), catalog = fixture.catalog
        var team = fixture.team(), requestIDs = Set<UUID>()
        for species in ["kingambit", "irontreads", "dragonite", "primarina", "dragapult", "clefable"] {
            team.members.append(Member(set: PokemonSet(species: species)))
            team.editRevision += 1
            let before = team
            let result = try await fixture.search(team)
            XCTAssertTrue(requestIDs.insert(result.requestID).inserted)
            XCTAssertEqual(result.readiness.evidence, .typesOnly)
            XCTAssertEqual(result.readiness.evidence.metrics, [.defense])
            XCTAssertEqual(Set(result.readiness.pending.compactMap(\.memberID)), Set(team.members.map(\.id)))
            XCTAssertTrue(result.readiness.blocking.isEmpty)
            XCTAssertTrue(result.isPartial)
            XCTAssertFalse(result.ranked.isEmpty, result.message ?? species)
            for choice in result.ranked {
                XCTAssertEqual(choice.requestID, result.requestID)
                XCTAssertEqual(choice.evidence, .typesOnly)
                XCTAssertEqual(choice.validation, .draft)
                XCTAssertFalse(choice.isStarter)
                XCTAssertNotNil(choice.quarterPoints)
                XCTAssertEqual(choice.outgoingID == nil, team.members.count < 6)
                let incoming = try XCTUnwrap(catalog.effectiveSpecies(for: choice.incoming.set))
                XCTAssertFalse(team.members.contains {
                    $0.id != choice.outgoingID && catalog.effectiveSpecies(for: $0.set)?.num == incoming.num
                })
            }
            XCTAssertEqual(team, before)
        }
        let seventh = try await fixture.search(team, SearchOptions(mode: .add))
        XCTAssertTrue(seventh.ranked.isEmpty)
        XCTAssertEqual(seventh.readiness.blocking.first?.field, "Team")
        team.members.removeLast()
        let five = try await fixture.search(team)
        XCTAssertFalse(five.ranked.isEmpty)
        XCTAssertTrue(five.ranked.allSatisfy { $0.outgoingID == nil })
        team.members.removeAll()
        let starters = try await fixture.search(team)
        XCTAssertEqual(starters.readiness.evidence, .starter)
        XCTAssertTrue(starters.readiness.evidence.metrics.isEmpty)
        XCTAssertEqual(starters.ranked.count, catalog.sets.filter(\.validated).count)
        XCTAssertTrue(starters.ranked.allSatisfy { $0.isStarter && $0.quarterPoints == nil && $0.validation == .full })
    }

    func testApplyFiveRecommendationsFromOneDraft() async throws {
        let fixture = try Fixture(), catalog = fixture.catalog
        var team = fixture.team("kingambit")
        let original = team.members[0]
        // Only the fixed, unfiltered Kingambit draft pins this sequence. Check
        // each exact build and its score before applying it, including the final swap.
        let reference = [("thundurustherian-plot", 8), ("glimmora-lead", 45), ("azumarill-drum", 24),
                         ("zoroarkhisui-plot", 6), ("walkingwake-rain", 2), ("scizor-band", 10)]
        var previous: TeamSnapshot?
        var lastUndo: UndoChange?
        for size in 1...6 {
            let before = team
            let request = RecommendationRequest(team: team)
            let report = try await RecommendationEngine.search(request, catalog: catalog, index: fixture.index)
            let choice = try XCTUnwrap(report.ranked.first, report.message ?? "Size \(size)")
            XCTAssertEqual(report.baseline, TeamAnalyzer.analyze(team, catalog: catalog))
            if let previous { XCTAssertEqual(report.baseline, previous) }
            let (build, points) = reference[size - 1]
            XCTAssertEqual(choice.incoming.id, build)
            XCTAssertEqual(choice.incoming.set, try fixture.build(build))
            XCTAssertEqual(choice.quarterPoints, points)
            XCTAssertEqual(choice.before, report.baseline)
            XCTAssertEqual(choice.evidence, size == 1 ? .typesOnly : .knownMoves)
            XCTAssertEqual(team, before)
            if size == 6 {
                XCTAssertEqual(request.mode, .swap)
                XCTAssertNotNil(choice.outgoingID)
                try XCTUnwrap(lastUndo).restore(team: &team)
                XCTAssertEqual(team.members, Array(before.members.dropLast()))
                XCTAssertGreaterThan(team.editRevision, before.editRevision)
                XCTAssertEqual(RecommendationRequest(team: team).mode, .add)
                return
            }
            XCTAssertEqual(choice.validation, .draft)
            lastUndo = try RecommendationEngine.apply(choice, currentRequest: request, team: &team, catalog: catalog)
            XCTAssertEqual(team.members.count, size + 1)
            XCTAssertEqual(Array(team.members.dropLast()), before.members)
            XCTAssertEqual(team.members.first, original)
            XCTAssertEqual(team.members.last?.set, choice.incoming.set)
            XCTAssertEqual(team.members.last?.id, lastUndo?.incomingID)
            XCTAssertEqual(Set(team.members.compactMap { catalog.effectiveSpecies(for: $0.set)?.num }).count, size + 1)
            previous = choice.after
        }
    }

    func testEvidenceUpgradesAndDowngrades() async throws {
        let fixture = try Fixture()
        var team = fixture.team("kingambit"), requestIDs = Set<UUID>()
        let id = team.members[0].id
        @discardableResult
        func check(_ evidence: RecommendationEvidence, _ pending: Set<String>) async throws -> SearchReport {
            team.editRevision += 1
            let report = try await fixture.search(team)
            XCTAssertTrue(requestIDs.insert(report.requestID).inserted)
            XCTAssertEqual(report.readiness.evidence, evidence)
            XCTAssertEqual(evidence.metrics, evidence == .typesOnly ? [.defense] : Set(ScoreMetric.allCases))
            XCTAssertEqual(Set(report.readiness.pending.map(\.field)), pending)
            XCTAssertTrue(report.readiness.pending.allSatisfy { $0.memberID == id })
            XCTAssertTrue(report.readiness.blocking.isEmpty)
            XCTAssertFalse(report.ranked.isEmpty, report.message ?? "")
            XCTAssertTrue(report.ranked.allSatisfy {
                $0.outgoingID == nil && $0.evidence == evidence && $0.validation == (pending.isEmpty ? .local : .draft)
            })
            return report
        }

        try await check(.typesOnly, ["EVs", "Nature", "Ability", "Moves"])
        team.members[0].set.moves = ["stealthrock"]
        let status = try await check(.knownMoves, ["EVs", "Nature", "Ability"])
        XCTAssertEqual(status.baseline.roles[.hazards]?[id], ["stealthrock"])
        XCTAssertTrue(status.baseline.offense.values.allSatisfy { $0.count == 0 })
        team.members[0].set.moves = ["kowtowcleave"]
        let attack = try await check(.knownMoves, ["EVs", "Nature", "Ability"])
        XCTAssertEqual(attack.baseline.offense[.ghost]?.stabMoves[id], ["kowtowcleave"])
        XCTAssertNil(attack.baseline.roles[.hazards])

        // One move, no item or explicit Tera, and a single EV are sufficient.
        team.members[0].set.ability = "supremeoverlord"
        team.members[0].set.nature = "adamant"
        team.members[0].set.evs.hp = 1
        let complete = try await check(.complete, [])
        XCTAssertEqual(complete.ranked.map(\.id), attack.ranked.map(\.id))
        XCTAssertEqual(complete.ranked.map(\.quarterPoints), attack.ranked.map(\.quarterPoints))
        team.members[0].set.level = 50
        team.members[0].set.evs.hp = 4
        try await check(.knownMoves, ["EVs"])
        team.members[0].set.level = 1
        team.members[0].set.evs.hp = 0
        try await check(.complete, [])
        team.members[0].set.nature = nil
        try await check(.knownMoves, ["Nature"])
        team.members[0].set.moves = []
        try await check(.typesOnly, ["Moves", "Nature"])
    }

    func testDraftScoringAndFilters() async throws {
        let fixture = try Fixture()
        let team = fixture.team("kingambit")
        var options = SearchOptions()
        options.resist = [.ground]
        options.pinnedSet = "dragonite-dance"
        let report = try await fixture.search(team, options)
        let choice = try XCTUnwrap(report.ranked.first)
        XCTAssertEqual(choice.change, .add("dragonite-dance"))
        XCTAssertEqual(choice.score.quarterPoints, 4)
        XCTAssertEqual(choice.score.quarterPoints(for: .defense), 4)
        XCTAssertNil(choice.score.quarterPoints(for: .coverage))
        XCTAssertNil(choice.score.quarterPoints(for: .role))
        XCTAssertTrue(choice.score.gainNotes.allSatisfy { $0.metric == .defense })
        XCTAssertTrue(choice.score.warningNotes.allSatisfy { $0.metric == .defense })
        XCTAssertEqual(choice.score.lostSoleProviders, 0)
        XCTAssertEqual(choice.after.defense[.ground]?.weak, 1)
        XCTAssertEqual(choice.after.defense[.ground]?.immune, 1)
        let before: [PokeType: Int] = [.fire: 1, .fighting: 2, .ground: 1]
        let after: [PokeType: Int] = [.fighting: 1, .ice: 1, .fairy: 1]
        XCTAssertEqual(choice.score.contributions.count, PokeType.allCases.count)
        for change in choice.score.contributions {
            let type = try XCTUnwrap(change.type)
            XCTAssertEqual(change.metric, .defense)
            XCTAssertEqual(choice.before.defense[type]?.risk, before[type, default: 0])
            XCTAssertEqual(choice.after.defense[type]?.risk, after[type, default: 0])
            XCTAssertEqual(change.quarterPoints, 4 * (before[type, default: 0] - after[type, default: 0]))
        }

        options.reduceWeaknesses = [.ground]
        let blocked = try await fixture.search(team, options)
        XCTAssertTrue(blocked.ranked.isEmpty)
        XCTAssertTrue(blocked.readiness.blocking.isEmpty)
        XCTAssertEqual(blocked.restoredByRemoving[.fewerWeaknesses(.ground)], 1)
        options.reduceWeaknesses = []
        options.profile.typeWeights[.ground] = 2
        let weighted = try await fixture.search(team, options)
        XCTAssertEqual(weighted.ranked.first?.quarterPoints, 8)
        options = SearchOptions()
        options.species = "dragonite"
        let variants = try await fixture.search(team, options)
        let ids = fixture.catalog.sets.filter { $0.validated && $0.set.species == "dragonite" }.map(\.id).sorted()
        XCTAssertGreaterThan(ids.count, 1)
        XCTAssertEqual(variants.groups.first?.choices.map(\.incoming.id), ids)
        XCTAssertTrue(variants.ranked.allSatisfy { $0.quarterPoints == 4 })

        // A role may constrain eligibility even when it earns no score.
        options = SearchOptions()
        options.pinnedSet = "irontreads-support"
        options.candidateRoles = [.hazardRemoval]
        options.requiredRoles = [.hazards]
        options.profile.roleWeights[.hazardRemoval] = 100
        let removal = try await fixture.search(team, options)
        let addition = try XCTUnwrap(removal.ranked.first)
        XCTAssertLessThanOrEqual(addition.score.quarterPoints, 0)
        XCTAssertNil(addition.score.quarterPoints(for: .role))
        XCTAssertTrue(addition.score.contributions.allSatisfy { $0.metric == .defense })
        XCTAssertNotNil(removal.message)
        options.keepCoverage = [.ground]
        let unknown = try await fixture.search(team, options)
        XCTAssertTrue(unknown.ranked.isEmpty)
        XCTAssertEqual(unknown.restoredByRemoving[.coverage(.ground)], 1)

        var mixed = team
        mixed.members.append(Member(set: PokemonSet(species: "primarina", moves: ["surf"])))
        let confirmed = try await fixture.search(mixed, options)
        let scored = try XCTUnwrap(confirmed.ranked.first)
        XCTAssertEqual(scored.evidence, .knownMoves)
        XCTAssertEqual(scored.before.defense[.ground]?.weak, 1)
        XCTAssertEqual(scored.before.offense[.ground]?.moves, [mixed.members[1].id: ["surf"]])
        XCTAssertEqual(scored.score.quarterPoints(for: .role), (100 + 3) * 4)
        let utility = try XCTUnwrap(scored.score.contributions.first { $0.role == .hazardRemoval })
        XCTAssertEqual(Array(utility.after.moves.values), [["rapidspin"]])
    }

    func testDraftValidationBoundaries() async throws {
        let fixture = try Fixture()
        let cases: [(PokemonSet, String)] = [
            (PokemonSet(species: ""), "Species"),
            (PokemonSet(species: "mewtwo"), "Species"),
            (PokemonSet(species: "kingambit", moves: ["missing-move"]), "Moves"),
            (PokemonSet(species: "kingambit", moves: ["rapidspin"]), "Moves"),
            (PokemonSet(species: "kingambit", evs: Stats(hp: 253)), "EVs"),
            (PokemonSet(species: "kingambit", ivs: Stats(hp: -1)), "IVs"),
            (PokemonSet(species: "ogerpon", item: "hearthflamemask"), "Species"),
            (PokemonSet(species: "ogerponwellspring"), "Item"),
            (PokemonSet(species: "ogerpon", item: "wellspringmask", ability: "defiant"), "Ability"),
            (PokemonSet(species: "keldeoresolute"), "Moves")
        ]
        for (set, field) in cases {
            let member = Member(set: set)
            let team = Team(catalogRevision: fixture.catalog.revision, members: [member])
            let result = try await fixture.search(team)
            XCTAssertTrue(result.ranked.isEmpty, set.species)
            XCTAssertTrue(result.readiness.blocking.contains { $0.memberID == member.id && $0.field == field })
            XCTAssertFalse(result.message?.isEmpty ?? true)
        }
        var mask = fixture.team("ogerpon")
        mask.members[0].set.item = "wellspringmask"
        let transformed = try await fixture.search(mask)
        XCTAssertFalse(transformed.ranked.isEmpty)
        XCTAssertEqual(transformed.baseline.defense[.fire]?.neutral, 1)

        let duplicates = fixture.team("rotomheat", "rotomwash")
        let denied = try await fixture.search(duplicates)
        XCTAssertTrue(denied.ranked.isEmpty)
        XCTAssertEqual(denied.readiness.blocking.first?.field, "Species")
        var team = fixture.team("kingambit")
        let id = team.members[0].id
        let keep = EditRequest(team: team, goal: EditGoal(metric: .role(.hazards), desired: 1))
        XCTAssertThrowsError(try keep.validate(catalog: fixture.catalog))
        team.members[0].locked = true
        let locked = try await fixture.search(team, SearchOptions(mode: .swap))
        XCTAssertTrue(locked.ranked.isEmpty)
        XCTAssertEqual(locked.readiness.blocking.first?.field, "Locks")
        var options = SearchOptions()
        options.pinnedSet = "deleted"
        let dead = try await fixture.search(team, options)
        XCTAssertTrue(dead.ranked.isEmpty)
        XCTAssertTrue(dead.message?.contains("no longer available") == true)
        XCTAssertNotNil(dead.restoredByRemoving[.pin("deleted")])
        team.formatID = "gen9doublesou"
        let format = try await fixture.search(team)
        XCTAssertTrue(format.ranked.isEmpty)
        XCTAssertEqual(format.readiness.blocking.first?.field, "Format")
        team.formatID = "gen9ou"
        team.catalogRevision = "outdated"
        let stale = try await fixture.search(team)
        XCTAssertTrue(stale.ranked.isEmpty)
        XCTAssertEqual(stale.readiness.blocking.first?.field, "Catalog")

        let species = try XCTUnwrap(fixture.catalog.species["kingambit"])
        let typeless = SpeciesRecord(id: species.id, name: species.name, num: species.num, types: [])
        let damaged = Catalog(revision: "damaged", species: [typeless.id: typeless])
        team.catalogRevision = damaged.revision
        let missing = try await RecommendationEngine.search(RecommendationRequest(team: team), catalog: damaged)
        XCTAssertTrue(missing.ranked.isEmpty)
        XCTAssertTrue(missing.readiness.blocking.contains { $0.memberID == id && $0.field == "Species" })
    }

    func testIncomingDraftCannotBorrowPendingFieldsFromExistingMember() async throws {
        let fixture = try Fixture(), catalog = fixture.catalog
        let team = fixture.team("kingambit")
        let legal = try fixture.build("dragonite-dance")
        var noNature = legal
        noNature.nature = nil
        let records = [
            CatalogSet(id: "unvalidated", purpose: "", set: legal, validated: false),
            CatalogSet(id: "unfinished", purpose: "", set: noNature, validated: true)
        ]
        let pool = Catalog(revision: catalog.revision, species: catalog.species, moves: catalog.moves,
                           items: catalog.items, abilities: catalog.abilities, natures: catalog.natures,
                           sets: records, learnsets: catalog.learnsets, aliases: catalog.aliases)
        let denied = try await RecommendationEngine.search(RecommendationRequest(team: team), catalog: pool)
        XCTAssertTrue(denied.ranked.isEmpty)
        XCTAssertEqual(denied.reasons.values.reduce(0, +), records.count)

        // Recovery and Apply must both honor provenance and the same pending-field rule.
        var saved = fixture.team()
        saved.members = [Member(set: legal), Member(set: noNature)]
        var options = SearchOptions()
        options.pinnedSet = "saved/\(saved.id.uuidString)/\(saved.members[0].id.uuidString)"
        let hidden = try await fixture.search(team, options, saved: [saved])
        XCTAssertTrue(hidden.ranked.isEmpty)
        XCTAssertEqual(hidden.restoredByRemoving[.catalogOnly], 1)
        options.scope = .saved
        options.pinnedSet = nil
        let request = RecommendationRequest(team: team, options: options, savedTeams: [saved])
        let result = try await RecommendationEngine.search(request, catalog: catalog, index: fixture.index)
        XCTAssertEqual(result.ranked.count, 1)
        let choice = try XCTUnwrap(result.ranked.first)
        XCTAssertEqual(choice.incoming.set, legal)
        XCTAssertEqual(choice.validation, .draft)
        var edited = team
        let changed = RecommendationRequest(team: team, options: options, savedTeams: [])
        XCTAssertThrowsError(try RecommendationEngine.apply(choice, currentRequest: changed, team: &edited, catalog: catalog))
        XCTAssertEqual(edited, team)
        _ = try RecommendationEngine.apply(choice, currentRequest: request, team: &edited, catalog: catalog)
        XCTAssertEqual(edited.members.first, team.members.first)
        XCTAssertEqual(edited.members.last?.set, legal)
    }

    func testDraftSwapCanRepairTheLastPendingSetWithoutBiasingTheComparison() async throws {
        let fixture = try Fixture(), catalog = fixture.catalog
        var team = fixture.team("kingambit")
        team.members.append(Member(set: try fixture.build("irontreads-support")))
        let options = SearchOptions(mode: .swap)
        let request = RecommendationRequest(team: team, options: options)
        let report = try await RecommendationEngine.search(request, catalog: catalog, index: fixture.index)
        XCTAssertTrue(report.ranked.allSatisfy { $0.evidence == .knownMoves })
        let scores = report.ranked.map(\.score.quarterPoints)
        XCTAssertEqual(scores, scores.sorted(by: >))
        let keepsDraft = try XCTUnwrap(report.ranked.first { $0.outgoingID == team.members[1].id })
        XCTAssertEqual(keepsDraft.validation, .draft)
        let completes = try XCTUnwrap(report.ranked.first { $0.outgoingID == team.members[0].id })
        XCTAssertEqual(completes.validation, .local)
        var copy = team
        let reopened = RecommendationRequest(team: team, options: options)
        XCTAssertThrowsError(try RecommendationEngine.apply(completes, currentRequest: reopened, team: &copy, catalog: catalog))
        XCTAssertEqual(copy, team)
        _ = try RecommendationEngine.apply(completes, currentRequest: request, team: &copy, catalog: catalog)
        XCTAssertEqual(copy.members[1], team.members[1])
        let refreshed = try await fixture.search(copy)
        XCTAssertEqual(refreshed.readiness.evidence, .complete)

        // A hard error may be fixed by replacing that member, never by keeping it.
        team.members[0].set.ivs.hp = 32
        let repair = try await fixture.search(team, options)
        XCTAssertFalse(repair.ranked.isEmpty)
        XCTAssertTrue(repair.ranked.allSatisfy { $0.outgoingID == team.members[0].id && $0.validation == .local })
        team.members[0].locked = true
        let locked = try await fixture.search(team, options)
        XCTAssertTrue(locked.ranked.isEmpty)
        XCTAssertEqual(locked.readiness.blocking.first?.field, "IVs")
    }

    func testCompleteRosterParity() async throws {
        let fixture = try Fixture(), catalog = fixture.catalog
        let starters = catalog.sets.filter(\.validated)
        XCTAssertFalse(starters.isEmpty)
        for start in starters {
            var team = Team(catalogRevision: catalog.revision, members: [Member(set: start.set)])
            for size in 1..<6 {
                let request = RecommendationRequest(team: team)
                let result = try await RecommendationEngine.search(request, catalog: catalog, index: fixture.index)
                let choice = try XCTUnwrap(result.ranked.first, start.id)
                XCTAssertEqual(request.mode, .add)
                XCTAssertEqual(result.readiness.evidence, .complete)
                XCTAssertTrue(result.ranked.allSatisfy { $0.evidence == .complete && $0.validation == .local })
                XCTAssertFalse(result.isPartial)
                _ = try RecommendationEngine.apply(choice, currentRequest: request, team: &team, catalog: catalog)
                XCTAssertEqual(team.members.count, size + 1)
                let after = TeamAnalyzer.analyze(team, catalog: catalog)
                XCTAssertEqual(choice.score, TeamScorer.compare(before: result.baseline, after: after))
            }
        }
    }
}
