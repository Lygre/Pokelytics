import Foundation
import XCTest
@testable import PokelyticsCore

@MainActor
final class TwoPickTests: XCTestCase {
    private struct Fixture {
        let catalog: Catalog
        let team: Team
        let goals: CompletionConstraints
        init() throws {
            let reference = try Catalog.bundled()
            catalog = reference
            let ids = ["dragonite-dance", "primarina-pivot", "kingambit-endgame", "dragapult-specs"]
            team = Team(catalogRevision: reference.revision, members: try ids.map { id in
                Member(set: try XCTUnwrap(reference.sets.first { $0.id == id }?.set))
            })
            var goals = CompletionConstraints()
            goals.moves = ["Stealth Rock", "Rapid Spin"]
            self.goals = goals
        }

        func record(_ id: String) throws -> CatalogSet {
            try XCTUnwrap(catalog.sets.first { $0.id == id }, id)
        }

        func pool(_ builds: [CatalogSet]) -> Catalog {
            Catalog(revision: catalog.revision, species: catalog.species, moves: catalog.moves,
                    items: catalog.items, abilities: catalog.abilities, natures: catalog.natures,
                    sets: builds, learnsets: catalog.learnsets, aliases: catalog.aliases)
        }
    }

    /// A separate structural oracle for the four Dance members. Read only
    /// catalog facts and raw canonical move names. No production filters,
    /// goal matching, score or grouping code participate in this enumeration.
    private func oracle(_ fixture: Fixture, moves: Bool, split: Bool) throws -> (Set<Set<String>>, Set<Set<Int>>) {
        let catalog = fixture.catalog
        let core = Set(try fixture.team.members.map { try XCTUnwrap(catalog.species[$0.set.species]?.num) })
        let builds = catalog.sets.filter { $0.validated && !core.contains(catalog.species[$0.set.species]?.num ?? -1) }
        var pairs = Set<Set<String>>(), species = Set<Set<Int>>()
        for (i, a) in builds.enumerated() {
            let first = try XCTUnwrap(catalog.species[a.set.species]?.num)
            for b in builds.dropFirst(i + 1) {
                let second = try XCTUnwrap(catalog.species[b.set.species]?.num)
                guard first != second else { continue }
                let rockA = a.set.moves.contains("stealthrock"), spinA = a.set.moves.contains("rapidspin")
                let rockB = b.set.moves.contains("stealthrock"), spinB = b.set.moves.contains("rapidspin")
                if moves && !((rockA || rockB) && (spinA || spinB)) { continue }
                if split && !((rockA && spinB) || (spinA && rockB)) { continue }
                pairs.insert([a.id, b.id])
                species.insert([first, second])
            }
        }
        return (pairs, species)
    }

    func testAllReferenceIdentitiesAndPartnerCounts() async throws {
        let fixture = try Fixture(), catalog = fixture.catalog
        let reference = catalog.revision.hasSuffix("10a37449d4ee78445987a9139a31455fb5e2841540e65c7b2ca639a20914d775")
        let index = RecommendationIndex(catalog: catalog)
        for (goals, split, count, species) in [(false, false, 6_510, 2_415), (true, false, 499, 306), (true, true, 124, 102)] {
            let expected = try oracle(fixture, moves: goals, split: split)
            if reference {
                XCTAssertEqual(expected.0.count, count)
                XCTAssertEqual(expected.1.count, species)
            }
            var constraints = goals ? fixture.goals : CompletionConstraints()
            constraints.differentProviders = split
            let request = CompletionRequest(team: fixture.team, constraints: constraints)
            let result = try await CompletionEngine.search(request, catalog: catalog, index: index)
            XCTAssertEqual(result.eligiblePairs, expected.0.count)
            XCTAssertEqual(result.speciesPairs, expected.1.count)
            XCTAssertEqual(result.ranked.count, expected.0.count)
            let ids = try result.ranked.map { Set([try XCTUnwrap($0.first?.id), $0.second.id]) }
            XCTAssertEqual(Set(ids), expected.0)
            XCTAssertEqual(result.ranked.map(\.quarterPoints), result.ranked.map(\.quarterPoints).sorted(by: >))
            XCTAssertEqual(result.featured.first?.id, result.ranked.first?.id)
            guard reference else { continue }
            XCTAssertEqual(result.fifths.count, 115)
            XCTAssertEqual(result.featured.count, 3)
            let selected = try result.featured.map { pair in
                Set([try XCTUnwrap(pair.first?.set.species), pair.second.set.species])
            }
            XCTAssertEqual(Set(selected).count, 3)
            if goals && !split {
                let compression = result.featured.map { pair in
                    [pair.first, pair.second].compactMap { $0 }.contains { build in
                        build.set.moves.contains("stealthrock") && build.set.moves.contains("rapidspin")
                    }
                }
                XCTAssertEqual(Set(compression), [true, false])
            }
            guard goals else { continue }
            for (id, nums, builds) in [("greattusk-bulky", split ? 18 : 69, split ? 19 : 113),
                                       ("greattusk-offensive", 15, 16), ("clefable-rocks", 7, 8),
                                       ("rotomwash-pivot", split ? 0 : 4, split ? 0 : 4)] {
                let partners = result.partners(for: id)
                XCTAssertEqual(result.speciesCount(for: id), nums, id)
                XCTAssertEqual(partners.count, builds, id)
                XCTAssertTrue(partners.allSatisfy { $0.first?.id == id })
                var pinned = constraints
                pinned.fifth.pinnedSet = id
                let search = CompletionRequest(team: fixture.team, constraints: pinned)
                let fixed = try await CompletionEngine.search(search, catalog: catalog, index: index)
                XCTAssertEqual(fixed.speciesPairs, nums)
                XCTAssertEqual(fixed.eligiblePairs, builds)
                XCTAssertEqual(Set(fixed.ranked.map(\.id)), Set(partners.map(\.id)))
                if id == "rotomwash-pivot", !split {
                    XCTAssertEqual(Set(partners.map(\.second.id)),
                                   ["irontreads-support", "greattusk-bulky", "torkoal-sun", "excadrill-spin"])
                } else if id == "rotomwash-pivot" {
                    let repair = try XCTUnwrap(fixed.repairs.first { !$0.constraints.differentProviders && $0.constraints.moves.count == 2 })
                    XCTAssertEqual(repair.speciesCount, 4)
                    XCTAssertEqual(repair.count, 4)
                }
            }
        }
    }

    func testFifthThenSixthUsesTheSameGoalsAndAtomicPairApply() async throws {
        let fixture = try Fixture(), catalog = fixture.catalog
        var constraints = fixture.goals
        constraints.fifth.pinnedSet = "greattusk-offensive"
        constraints.sixth.pinnedSet = "clefable-rocks"
        let request = CompletionRequest(team: fixture.team, constraints: constraints)
        let result = try await CompletionEngine.search(request, catalog: catalog)
        let pair = try XCTUnwrap(result.ranked.first)
        XCTAssertEqual(result.ranked.count, 1)
        let preview = try result.preview(pair)
        XCTAssertEqual(preview.moveProviders["rapidspin"], [request.fifthID])
        XCTAssertEqual(preview.moveProviders["stealthrock"], [request.sixthID])
        var copy = fixture.team
        let selected = try result.apply(pair, currentRequest: request, team: &copy, catalog: catalog)
        XCTAssertEqual(selected, request.sixthID)
        XCTAssertEqual(copy.members.suffix(2).map(\.id), [request.fifthID, request.sixthID])
        XCTAssertEqual(copy.members.suffix(2).map(\.set), [try fixture.record("greattusk-offensive").set,
                                                         try fixture.record("clefable-rocks").set])
        XCTAssertEqual(copy.editRevision, fixture.team.editRevision + 1)
        XCTAssertEqual(TeamAnalyzer.analyze(copy, catalog: catalog), preview.after)
        XCTAssertThrowsError(try result.apply(pair, currentRequest: request, team: &copy, catalog: catalog))

        copy = fixture.team
        let fifth = try result.apply(pair, currentRequest: request, team: &copy, catalog: catalog, firstOnly: true)
        XCTAssertEqual(fifth, request.fifthID)
        XCTAssertEqual(TeamAnalyzer.analyze(copy, catalog: catalog), preview.intermediate)
        let last = CompletionRequest(team: copy, constraints: constraints)
        let six = try await CompletionEngine.search(last, catalog: catalog)
        let finish = try XCTUnwrap(six.ranked.first)
        XCTAssertNil(finish.first)
        XCTAssertEqual(finish.second.id, "clefable-rocks")
        _ = try six.apply(finish, currentRequest: last, team: &copy, catalog: catalog)
        XCTAssertEqual(copy.members.count, 6)
    }
}

extension TwoPickTests {
    func testStrongestSingleHasNoFinishAndBothWinnersFailAlone() async throws {
        let fixture = try Fixture()
        let ids = ["skarmory-spikes", "greattusk-offensive", "clefable-rocks"]
        let catalog = try fixture.pool(ids.map(fixture.record))
        var goals = fixture.goals
        goals.differentProviders = true
        goals.profile.roleWeights[.phasing] = 100
        var options = SearchOptions()
        options.profile = goals.profile
        let singles = try await RecommendationEngine.search(.init(team: fixture.team, options: options), catalog: catalog)
        XCTAssertEqual(singles.ranked.first?.incoming.id, "skarmory-spikes")
        let request = CompletionRequest(team: fixture.team, constraints: goals)
        let result = try await CompletionEngine.search(request, catalog: catalog)
        XCTAssertEqual(result.fifths.count, 3)
        XCTAssertTrue(result.partners(for: "skarmory-spikes").isEmpty)
        XCTAssertEqual(result.eligiblePairs, 1)
        for (first, second) in [(ids[1], ids[2]), (ids[2], ids[1])] {
            let oriented = try XCTUnwrap(result.partners(for: first).first)
            XCTAssertEqual(oriented.first?.id, first)
            XCTAssertEqual(oriented.second.id, second)
            var applied = fixture.team
            _ = try result.apply(oriented, currentRequest: request, team: &applied, catalog: catalog)
            XCTAssertEqual(applied.members[4].set, try fixture.record(first).set)
            XCTAssertEqual(applied.members[5].set, try fixture.record(second).set)
            let middle = try result.preview(oriented).intermediate
            XCTAssertTrue(middle.roles[.hazardRemoval] == nil || middle.roles[.hazards] == nil)
            var ordered = goals
            ordered.fifth.pinnedSet = first
            ordered.sixth.pinnedSet = second
            let fixed = try await CompletionEngine.search(.init(team: fixture.team, constraints: ordered), catalog: catalog)
            XCTAssertEqual(fixed.ranked.map(\.id), [oriented.id])
            XCTAssertTrue(fixed.partners(for: second).isEmpty)
        }
    }

    func testExactMovesExistingProvidersAndSeparateSlots() async throws {
        let fixture = try Fixture()
        let builds = try ["corviknight-pivot", "clefable-rocks", "rotomwash-pivot"].map(fixture.record)
        let catalog = fixture.pool(builds)
        var goals = CompletionConstraints()
        goals.requiredRoles = [.hazards, .hazardRemoval]
        goals.fifth.roles = [.hazardRemoval]
        goals.fifth.resist = [.ground]
        goals.sixth.roles = [.hazards]
        goals.sixth.resist = [.dark]
        goals.keepCoverage = [.normal, .dragon]
        let roles = try await CompletionEngine.search(.init(team: fixture.team, constraints: goals), catalog: catalog)
        XCTAssertEqual(roles.ranked.map(\.id), ["corviknight-pivot|clefable-rocks"])
        XCTAssertTrue(roles.partners(for: "clefable-rocks").isEmpty)
        goals.moves = ["Rapid Spin"]
        let exact = try await CompletionEngine.search(.init(team: fixture.team, constraints: goals), catalog: catalog)
        XCTAssertTrue(exact.ranked.isEmpty, "Defog is removal, but never Rapid Spin.")
        XCTAssertEqual(exact.repairs.count, 1)
        XCTAssertEqual(exact.repairs.first?.count, 1)

        var team = fixture.team
        team.members[3] = Member(set: try fixture.record("greattusk-bulky").set, locked: true)
        goals = fixture.goals
        let shared = try await CompletionEngine.search(.init(team: team, constraints: goals), catalog: catalog)
        XCTAssertEqual(shared.eligiblePairs, 3)
        goals.differentProviders = true
        let result = try await CompletionEngine.search(.init(team: team, constraints: goals), catalog: catalog)
        XCTAssertEqual(result.eligiblePairs, 2)
        for pair in result.ranked {
            let preview = try result.preview(pair)
            XCTAssertEqual(preview.moveProviders["rapidspin"], [team.members[3].id])
            XCTAssertEqual(preview.moveProviders["stealthrock"]?.count, 2)
            XCTAssertEqual(preview.score.quarterPoints(for: .role), 0, "Existing roles cannot earn another first gain.")
        }
    }

    func testSavedAliasesAreCollapsedAfterExclusionsAndPinnedExactly() async throws {
        let fixture = try Fixture()
        let originals = try ["greattusk-offensive", "clefable-rocks"].map(fixture.record)
        let catalog = fixture.pool(originals)
        let a = Member(set: originals[0].set)
        var explicit = a.set
        explicit.explicitEVStats = Set(Stat.allCases)
        explicit.happiness = 255
        let b = Member(set: explicit)
        var edited = originals[1].set
        edited.level = 99
        let saved = Team(name: "Favorite builds", catalogRevision: catalog.revision,
                         members: [a, b, Member(set: originals[1].set), Member(set: edited)])
        let firstID = "saved/\(saved.id.uuidString)/\(a.id.uuidString)"
        let secondID = "saved/\(saved.id.uuidString)/\(b.id.uuidString)"
        var goals = fixture.goals
        goals.scope = .all
        let combined = try await CompletionEngine.search(.init(team: fixture.team, constraints: goals, savedTeams: [saved]),
                                                         catalog: catalog)
        XCTAssertEqual(combined.eligiblePairs, 1)
        XCTAssertEqual(combined.sources(for: originals[0].id).count, 3)
        XCTAssertEqual(combined.sources(for: originals[1].id).count, 2)
        XCTAssertEqual(combined.partners(for: secondID).first?.first?.id, secondID)

        goals.excludedSets = [originals[0].id, firstID]
        goals.fifth.pinnedSet = secondID
        let request = CompletionRequest(team: fixture.team, constraints: goals, savedTeams: [saved])
        let result = try await CompletionEngine.search(request, catalog: catalog)
        let pair = try XCTUnwrap(result.ranked.first)
        XCTAssertEqual(pair.firstSources.map(\.id), [secondID])
        XCTAssertEqual(pair.first?.id, secondID)
        var copy = fixture.team
        _ = try result.apply(pair, currentRequest: request, team: &copy, catalog: catalog)
        XCTAssertEqual(copy.members[4].set, explicit)

        goals.scope = .saved
        let savedOnly = try await CompletionEngine.search(.init(team: fixture.team, constraints: goals, savedTeams: [saved]),
                                                         catalog: catalog)
        XCTAssertEqual(savedOnly.eligiblePairs, 1)
        XCTAssertTrue(savedOnly.ranked[0].second.id.hasPrefix("saved/"))
        goals.excludedSpecies = ["Great Tusk"]
        let denied = try await CompletionEngine.search(.init(team: fixture.team, constraints: goals, savedTeams: [saved]),
                                                      catalog: catalog)
        XCTAssertEqual(denied.eligiblePairs, 0)
        XCTAssertEqual(denied.repairs.count, 1)
        XCTAssertTrue(denied.repairs[0].constraints.excludedSpecies.isEmpty)
        XCTAssertEqual(denied.repairs[0].constraints.fifth.pinnedSet, secondID)
    }

    func testUnfinishedOriginalKeepsItsEvidenceAndUnfinishedIncomingIsBlocked() async throws {
        let fixture = try Fixture()
        var missing = try fixture.record("greattusk-offensive").set
        missing.nature = nil
        let incomplete = CatalogSet(id: "unfinished", purpose: "", set: missing, validated: true)
        let unverified = try CatalogSet(id: "unproven", purpose: "", set: fixture.record("greattusk-bulky").set,
                                        validated: false)
        let catalog = try fixture.pool([incomplete, unverified, fixture.record("clefable-rocks"),
                                        fixture.record("greattusk-offensive"), fixture.record("rotomwash-pivot")])
        var draft = fixture.team
        for index in draft.members.indices { draft.members[index].set = PokemonSet(species: draft.members[index].set.species) }
        draft.members[0].locked = true
        let favorite = draft.members[0]
        func search(_ team: Team, _ expected: RecommendationEvidence) async throws -> CompletionReport {
            let request = CompletionRequest(team: team)
            let result = try await CompletionEngine.search(request, catalog: catalog)
            XCTAssertEqual(result.readiness.evidence, expected)
            XCTAssertEqual(result.eligiblePairs, 3)
            XCTAssertEqual(Set(result.fifths.map(\.id)), ["greattusk-offensive", "clefable-rocks", "rotomwash-pivot"])
            XCTAssertEqual(result.fifths, result.sixths)
            for pair in result.ranked {
                let preview = try result.preview(pair)
                XCTAssertEqual(preview.firstScore?.evidence, expected)
                XCTAssertEqual(preview.secondScore.evidence, expected)
                XCTAssertEqual(preview.score.evidence, expected)
                XCTAssertEqual(pair.validation, expected == .complete ? .local : .draft)
                XCTAssertEqual(preview.score.quarterPoints(for: .role) == nil, expected == .typesOnly)
                XCTAssertEqual(preview.score.quarterPoints(for: .coverage) == nil, expected == .typesOnly)
                var checked = team
                _ = try result.apply(pair, currentRequest: request, team: &checked, catalog: catalog)
                XCTAssertEqual(Array(checked.members.prefix(4)), team.members)
                XCTAssertEqual(TeamAnalyzer.analyze(checked, catalog: catalog), preview.after)
            }
            return result
        }
        let original = try await search(draft, .typesOnly)
        draft.members[0].set.moves = ["earthquake"]
        let known = try await search(draft, .knownMoves)
        XCTAssertNotEqual(known.ranked.map(\.quarterPoints), original.ranked.map(\.quarterPoints))
        draft.members[0].set.moves = []
        let cleared = try await search(draft, .typesOnly)
        XCTAssertEqual(cleared.ranked.map(\.id), original.ranked.map(\.id))
        XCTAssertEqual(draft.members[0], favorite)
        draft = fixture.team
        let complete = try await search(draft, .complete)
        draft.members[0].set.ivs.def = -1
        let invalid = try await CompletionEngine.search(.init(team: draft), catalog: catalog)
        XCTAssertEqual(invalid.readiness.blocking.first?.field, "IVs")
        XCTAssertTrue(invalid.ranked.isEmpty)
        draft.members[0].set = fixture.team.members[0].set
        let restored = try await search(draft, .complete)
        XCTAssertEqual(complete.ranked.map(\.id), restored.ranked.map(\.id))
        for fifth in [true, false] {
            var options = CompletionConstraints()
            if fifth { options.fifth.pinnedSet = incomplete.id }
            else { options.sixth.pinnedSet = incomplete.id }
            let rejected = try await CompletionEngine.search(.init(team: draft, constraints: options), catalog: catalog)
            XCTAssertTrue(rejected.ranked.isEmpty)
        }
    }
}

extension TwoPickTests {
    func testEntireCompactRankingAgainstFullTeamScoringAndInputPermutation() async throws {
        let fixture = try Fixture()
        let ids = ["corviknight-press", "corviknight-pivot", "rotomwash-pivot", "rotomwash-scarf", "pelipper-specs",
                   "greattusk-bulky", "ironvaliant-mixed", "meowscarada-scarf", "rillaboom-band", "scizor-band",
                   "thundurustherian-plot", "azumarill-drum", "porygon2-room", "irontreads-support", "clefable-rocks"]
        let builds = try ids.map(fixture.record)
        let catalog = fixture.pool(builds)
        var team = fixture.team
        team.members[2].locked = true
        let original = TeamAnalyzer.analyze(team, catalog: catalog)
        let profiles = [ScoringProfile(), ScoringProfile(typeWeights: [.ground: 3, .fire: 0], roleWeights: [.hazards: 9])]
        for profile in profiles {
            var options = CompletionConstraints()
            options.profile = profile
            let request = CompletionRequest(team: team, constraints: options)
            let result = try await CompletionEngine.search(request, catalog: catalog)
            // Straightforward full reevaluation, including the roster validator.
            var scores = [Set<String>: Int]()
            for (index, a) in builds.enumerated() {
                for b in builds.dropFirst(index + 1) {
                    var full = team
                    full.members += [Member(set: a.set), Member(set: b.set)]
                    guard TeamValidator.issues(full, catalog: catalog).allSatisfy({ $0.severity == .warning }) else { continue }
                    let snapshot = TeamAnalyzer.analyze(full, catalog: catalog)
                    scores[[a.id, b.id]] = TeamScorer.compare(before: original, after: snapshot, profile: profile).quarterPoints
                }
            }
            XCTAssertEqual(result.ranked.count, scores.count)
            XCTAssertEqual(result.ranked.map(\.quarterPoints), scores.values.sorted(by: >))
            for pair in result.ranked {
                let first = try XCTUnwrap(pair.first)
                let preview = try result.preview(pair)
                XCTAssertEqual(pair.quarterPoints, scores[[first.id, pair.second.id]])
                XCTAssertEqual(try XCTUnwrap(preview.firstScore).quarterPoints + preview.secondScore.quarterPoints,
                               preview.score.quarterPoints)
                XCTAssertEqual(pair.quarterPoints, preview.score.quarterPoints)
                if Set([first.id, pair.second.id]) == ["irontreads-support", "greattusk-bulky"] {
                    XCTAssertEqual(preview.score.quarterPoints(for: .role),
                                   (profile.weight(for: .hazards) + profile.weight(for: .hazardRemoval)) * 4)
                }
            }
            let permuted = Team(catalogRevision: catalog.revision,
                                members: team.members.reversed().map { Member(set: $0.set, locked: $0.locked) })
            let again = CompletionRequest(team: permuted, constraints: options)
            let replay = try await CompletionEngine.search(again, catalog: fixture.pool(builds.reversed()))
            XCTAssertEqual(result.ranked.map(\.id), replay.ranked.map(\.id))
            XCTAssertEqual(result.ranked.map(\.quarterPoints), replay.ranked.map(\.quarterPoints))
            XCTAssertEqual(result.featured.map(\.id), replay.featured.map(\.id))
            XCTAssertEqual(result.speciesPairs, replay.speciesPairs)
            var applied = permuted
            _ = try replay.apply(try XCTUnwrap(replay.ranked.first), currentRequest: again, team: &applied, catalog: catalog)
            XCTAssertEqual(Array(applied.members.prefix(4)), permuted.members)
        }
    }

    func testFormsNicknameCrossChecksAndMalformedRequests() async throws {
        let fixture = try Fixture()
        let wash = try fixture.record("rotomwash-pivot")
        var heat = wash.set
        heat.species = "rotomheat"
        heat.moves = ["overheat", "voltswitch", "willowisp", "painsplit"]
        let variant = CatalogSet(id: "rotomheat-pivot", purpose: "", set: heat, validated: true)
        let clef = try fixture.record("clefable-rocks")
        let catalog = fixture.pool([wash, variant, clef])
        let request = CompletionRequest(team: fixture.team)
        let result = try await CompletionEngine.search(request, catalog: catalog)
        XCTAssertEqual(result.fifths.count, 3)
        XCTAssertEqual(result.speciesPairs, 1)
        XCTAssertEqual(result.eligiblePairs, 2)
        XCTAssertEqual(result.speciesCount(for: clef.id), 1)
        XCTAssertEqual(result.reasons["Species Clause"], 1)
        var options = CompletionConstraints()
        options.excludedSpecies = ["Rotom-Wash"]
        let filtered = try await CompletionEngine.search(.init(team: fixture.team, constraints: options), catalog: catalog)
        XCTAssertEqual(filtered.eligiblePairs, 1)
        XCTAssertEqual(filtered.partners(for: clef.id).first?.second.id, variant.id)
        var itemForm = try fixture.record("ogerponwellspring-dance").set
        itemForm.species = "ogerpon"
        let masked = CatalogSet(id: "masked", purpose: "", set: itemForm, validated: true)
        options.excludedSpecies = ["ogerponwellspring"]
        let blocked = try await CompletionEngine.search(.init(team: fixture.team, constraints: options),
                                                        catalog: fixture.pool([masked, clef]))
        XCTAssertTrue(blocked.ranked.isEmpty)
        XCTAssertEqual(blocked.repairs.first?.count, 1)
        let names = [wash, clef].map { build in
            var set = build.set
            set.nickname = "Twin"
            return CatalogSet(id: build.id, purpose: "", set: set, validated: true)
        }
        let nicknames = try await CompletionEngine.search(request, catalog: fixture.pool(names))
        XCTAssertEqual(nicknames.reasons["Duplicate nickname"], 1)
        XCTAssertTrue(nicknames.ranked.isEmpty)

        for invalidMoves in [["unresolved"], ["Rapid Spin", "rapidspin"], ["defog", "rapidspin", "stealthrock"]] {
            var invalid = CompletionConstraints()
            invalid.moves = invalidMoves
            let denied = try await CompletionEngine.search(.init(team: fixture.team, constraints: invalid), catalog: catalog)
            XCTAssertTrue(denied.ranked.isEmpty)
            XCTAssertNotNil(denied.message)
        }
        for field in ["format", "revision", "move", "duplicate", "short"] {
            var invalid = fixture.team
            switch field {
            case "format": invalid.formatID = "gen9doublesou"
            case "revision": invalid.catalogRevision = "old"
            case "move": invalid.members[2].set.moves = ["unresolved"]
            case "duplicate": invalid.members[2] = invalid.members[1]
            default: invalid.members.removeLast()
            }
            let denied = try await CompletionEngine.search(.init(team: invalid), catalog: catalog)
            XCTAssertTrue(denied.ranked.isEmpty)
            XCTAssertNotNil(denied.message, field)
        }
    }

    func testStaleInputsDoNotWriteAndCancellationDoesNotPublishPartialResults() async throws {
        let fixture = try Fixture(), catalog = fixture.catalog
        let team = fixture.team
        let anchor = try BuildAnchor(team: team, memberID: team.members[0].id, policy: .exact, catalog: catalog)
        let request = CompletionRequest(team: team, constraints: fixture.goals, anchor: anchor)
        let report = try await CompletionEngine.search(request, catalog: catalog)
        let pair = try XCTUnwrap(report.ranked.first)
        var copy = team
        let newRequest = CompletionRequest(team: team, constraints: fixture.goals, anchor: anchor)
        XCTAssertThrowsError(try report.apply(pair, currentRequest: newRequest, team: &copy, catalog: catalog))
        let retired = fixture.pool(catalog.sets.filter { $0.id != pair.second.id })
        XCTAssertThrowsError(try report.apply(pair, currentRequest: request, team: &copy, catalog: retired))
        XCTAssertEqual(copy, team)
        copy.members[0].locked = true
        let edited = copy
        XCTAssertThrowsError(try report.apply(pair, currentRequest: request, team: &copy, catalog: catalog))
        XCTAssertEqual(copy, edited)
        let staleAnchor = try await CompletionEngine.search(.init(team: copy, anchor: anchor), catalog: catalog)
        XCTAssertTrue(staleAnchor.ranked.isEmpty)
        let staleIndex = RecommendationIndex(catalog: Catalog(revision: "old"))
        do {
            _ = try await CompletionEngine.search(request, catalog: catalog, index: staleIndex)
            XCTFail("Accepted stale index")
        } catch RecommendationFailure.stale {}
        let task = Task { try await CompletionEngine.search(request, catalog: catalog) }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Published cancelled results")
        } catch is CancellationError {}
    }
}
