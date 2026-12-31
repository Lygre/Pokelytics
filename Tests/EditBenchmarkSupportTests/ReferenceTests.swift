import XCTest
import PokelyticsCore
@testable import EditBenchmarkSupport

@MainActor
final class ReferenceTests: XCTestCase {
    private static let bundled = Result { try Catalog.bundled() }

    private func attackers(_ catalog: Catalog, desired: Int = 1) -> EditRequest {
        let team = Fixtures.roster([("mew", "synchronize"), ("dragonite", "multiscale")].map {
            PokemonSet(species: $0.0, ability: $0.1, nature: "serious", evs: Fixtures.slow, moves: ["protect"])
        }, catalog)
        let protected = EditField.all.subtracting([.move(1)])
        return EditRequest(team: team, goal: .init(metric: .attackers(.types([.grass])), desired: desired),
            protected: Dictionary(uniqueKeysWithValues: team.members.map { ($0.id, protected) }),
            allowed: [.move], movePool: Dictionary(uniqueKeysWithValues: team.members.map {
                ($0.id, ["Fire Punch", "Ice Punch"])
            }))
    }

    func testInterruptedAndCompletedProofs() async throws {
        let catalog = try Self.bundled.get()
        let request = attackers(catalog)
        for cap in [0, 1] {
            let result = Reference.solve(request, catalog: catalog, maxCandidates: cap)
            XCTAssertEqual(result.proof.candidates, cap)
            XCTAssertEqual(result.proof.stopReason, "candidateLimit")
            XCTAssertFalse(result.proof.domainsComplete)
            XCTAssertFalse(result.proof.feasibility)
            XCTAssertFalse(result.proof.allCounts)
        }
        let none = Reference.solve(request, catalog: catalog, maxLeaves: 0)
        XCTAssertEqual(none.proof.status, "unknown")
        XCTAssertEqual(none.proof.stopReason, "leafLimit")
        XCTAssertFalse(none.proof.feasibility)
        XCTAssertEqual(none.proof.rawCount, 9)
        let partial = Reference.solve(attackers(catalog, desired: 2), catalog: catalog, maxLeaves: 1)
        XCTAssertEqual(partial.partial.count, 1)
        XCTAssertEqual(partial.proof.status, "unknown")
        XCTAssertFalse(partial.proof.partials)
        let one = Reference.solve(request, catalog: catalog, maxLeaves: 1)
        XCTAssertEqual(one.proof.status, "witnessed")
        XCTAssertEqual(one.complete.count, 1)
        XCTAssertTrue(one.proof.feasibility)
        XCTAssertFalse(one.proof.topK || one.proof.allCounts || one.proof.fullRanks || one.proof.partials)
        let all = Reference.solve(request, catalog: catalog, maxLeaves: 8)
        XCTAssertEqual(all.proof.status, "exhausted")
        XCTAssertEqual(all.proof.leaves, 8)
        XCTAssertEqual(all.complete.count, 8)
        XCTAssertTrue(all.proof.feasibility && all.proof.topK && all.proof.allCounts)
        XCTAssertTrue(all.proof.fullRanks && all.proof.partials)
        XCTAssertEqual(all.bestComplete, Array(all.complete.prefix(5)))
        let report = try await EditSearch.quick(request, catalog: catalog)
        XCTAssertEqual(try one.validate(report, request: request, catalog: catalog), all.bestComplete)
        XCTAssertThrowsError(try all.validate(report, request: attackers(catalog), catalog: catalog))
        XCTAssertNil(Reference.checkedProduct([Int.max, 2]))
        XCTAssertEqual(Reference.checkedProduct([Int.max, 1]), Int.max)
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return Reference.solve(request, catalog: catalog)
        }.value
        XCTAssertEqual(cancelled.proof.stopReason, "cancelled")
        XCTAssertFalse(cancelled.proof.feasibility)
    }

    func testInvalidAndAlreadyMetAreNotInfeasible() async throws {
        let catalog = try Self.bundled.get()
        let sample = attackers(catalog)
        let team = sample.team
        let stale = team.id
        var mismatch = team
        mismatch.catalogRevision = "wrong"
        var duplicate = team
        duplicate.members[0] = duplicate.members[1]
        let context = AnalysisContext(scenario: .init(tera: .init(memberID: stale, type: .ordinary(.grass))))
        for bad in [EditRequest(team: mismatch, goal: sample.goal), EditRequest(team: duplicate, goal: sample.goal),
                    EditRequest(team: team, goal: .init(metric: .speed(Int.min), desired: 1)),
                    EditRequest(team: team, goal: .init(metric: .role(.pivot), desired: 1, memberID: stale)),
                    EditRequest(team: team, goal: sample.goal, context: context),
                    EditRequest(team: team, goal: sample.goal, protected: [stale: EditField.all])] {
            let result = Reference.solve(bad, catalog: catalog)
            XCTAssertEqual(result.proof.status, "invalid")
            XCTAssertFalse(result.proof.feasibility)
            XCTAssertEqual(result.proof.nodes, 0)
        }
        let request = EditRequest(team: team, goal: .init(metric: .speed(1), desired: 2),
                                  constraints: [sample.goal, .init(metric: .role(.pivot), desired: 1)])
        let skip = Reference.solve(request, catalog: catalog)
        XCTAssertEqual(skip.proof.status, "alreadyMet")
        XCTAssertEqual(skip.proof.unsatisfied, [0, 1])
        XCTAssertEqual(skip.proof.candidates, 0)
        XCTAssertFalse(skip.proof.feasibility)
    }

    func testPrunedMatchesExhaustivePartialsAndRepairs() async throws {
        let catalog = try Self.bundled.get()
        let fixtures = try Fixtures.anchors(catalog)
        var prunes = 0
        for fixture in fixtures where ["relay", "relay-locked", "setter-loss", "beam", "depth-3"].contains(fixture.id) {
            let c = fixture.catalog(catalog)
            let full = Reference.solve(fixture.request, catalog: c, prune: false)
            let fast = Reference.solve(fixture.request, catalog: c, prune: true)
            XCTAssertTrue(full.proof.allCounts && fast.proof.allCounts, fixture.id)
            XCTAssertEqual(full.proof.leaves + 1, full.proof.rawCount)
            XCTAssertEqual(full.complete, fast.complete, fixture.id)
            XCTAssertEqual(full.partial, fast.partial, fixture.id)
            XCTAssertEqual(Array(full.partial.prefix(5)), fast.bestPartial)
            prunes += fast.proof.prunes.values.reduce(0, +)
        }
        XCTAssertGreaterThan(prunes, 0)
    }

    func testWeaknessMinimaCanRequireASuffixRepair() async throws {
        let catalog = try Self.bundled.get()
        let mew = attackers(catalog).team.members[0].set
        let clod = try Fixtures.build("clodsire-unaware", catalog)
        let pivot = EditGoal(metric: .role(.pivot), desired: 1)
        let weakness = EditGoal(metric: .weakness(.water), desired: 0)
        for sets in [[mew, clod], [clod, mew]] {
            let team = Fixtures.roster(sets, catalog)
            let first = try XCTUnwrap(team.members.first { $0.set == mew })
            let second = try XCTUnwrap(team.members.first { $0.set == clod })
            for (primary, hard) in [(pivot, weakness), (weakness, pivot)] {
                let request = EditRequest(team: team, goal: primary, constraints: [hard],
                    protected: [first.id: EditField.all.subtracting([.move(1)]),
                                second.id: EditField.all.subtracting([.ability])],
                    movePool: [first.id: ["uturn"]])
                let full = Reference.solve(request, catalog: catalog, prune: false)
                let fast = Reference.solve(request, catalog: catalog)
                XCTAssertTrue(fast.proof.allCounts)
                XCTAssertEqual(fast.complete, full.complete)
                XCTAssertEqual(fast.complete.count, 1)
                XCTAssertEqual(fast.complete.first?.members, 2)
                XCTAssertTrue(fast.partial.isEmpty)
            }
        }
    }

    func testExplicitChangeCannotRelocateMovesOrRewriteMetadata() async throws {
        let catalog = try Self.bundled.get()
        var dragon = try Fixtures.build("dragonite-dance", catalog)
        dragon.moves[0] = "eq"
        dragon.item = "hdb"
        let team = Fixtures.roster([dragon], catalog)
        let member = team.members[0]
        let request = EditRequest(team: team, goal: .init(metric: .attackers(.species("corviknight")), desired: 1),
                                  protected: [member.id: [.move(1)]], allowed: [.move],
                                  movePool: [member.id: ["earthquake", "firepunch"]])
        func result(_ change: (inout PokemonSet) -> Void) -> ReferenceResult {
            var option = dragon
            change(&option)
            return Reference.solve(request, catalog: catalog, explicit: [member.id: [option]])
        }
        XCTAssertEqual(result { $0.moves[3] = "firepunch" }.complete.count, 1)
        XCTAssertEqual(result {
            $0.moves[0] = "firepunch"
            $0.moves[3] = "earthquake"
        }.proof.status, "invalid")
        XCTAssertEqual(result {
            $0.moves[3] = "firepunch"
            $0.item = "heavydutyboots"
        }.proof.status, "invalid")
        XCTAssertEqual(result { $0.moves[1] = "firepunch" }.proof.status, "invalid")
        XCTAssertEqual(result { $0.moves[3] = "thunderpunch" }.proof.status, "invalid")
    }

    func testEVMetadataAndItemRemoval() async throws {
        let catalog = try Self.bundled.get()
        var dragon = try Fixtures.build("dragonite-dance", catalog)
        dragon.evs = Fixtures.slow
        dragon.explicitEVStats = [.hp, .atk, .def, .spd]
        dragon.extraLines = ["Nickname Detail"]
        let team = Fixtures.roster([dragon], catalog)
        let request = EditRequest(team: team, goal: .init(metric: .speed(240), desired: 1), allowed: [.evs, .item])
        let exact = Reference.solve(request, catalog: catalog)
        var trained = dragon
        trained.item = nil
        trained.evs = Fixtures.fast
        trained.explicitEVStats?.insert(.spe)
        let id = team.members[0].id
        XCTAssertTrue(exact.domains[id]?.contains(trained) == true)
        XCTAssertTrue(exact.complete.contains { $0.key == "dragonite#4=#7=000252000000004252#\(id)" })
        let deep = try await DeepEditSearch.run(request, catalog: catalog)
        let ranks = try exact.validate(deep, request: request, catalog: catalog)
        XCTAssertFalse(ranks.isEmpty)
        trained.explicitEVStats?.remove(.def)
        XCTAssertEqual(Reference.solve(request, catalog: catalog, explicit: [id: [trained]]).proof.status, "invalid")
    }

    func testUnknownEffectiveSpeedOnlyDisqualifiesEditedConfiguredMember() async throws {
        let base = try Self.bundled.get()
        var species = base.species
        let mew = try XCTUnwrap(species["mew"])
        // Missing base stats yield unknown Speed despite successful local
        // validation. An explicitly present default modifier matters here.
        species["mew"] = SpeciesRecord(id: mew.id, name: mew.name, num: mew.num, types: mew.types,
                                       baseStats: .zero, abilities: mew.abilities)
        let catalog = Catalog(revision: base.revision, species: species, moves: base.moves, items: base.items,
            abilities: base.abilities, natures: base.natures, learnsets: base.learnsets, aliases: base.aliases)
        let sample = attackers(catalog)
        let mewID = sample.team.members[0].id
        let configured = EditRequest(team: sample.team, goal: sample.goal,
            context: .init(scenario: .init(speed: [mewID: .init()])), protected: sample.protected,
            allowed: sample.allowed, movePool: sample.movePool)
        let ordinary = Reference.solve(sample, catalog: catalog)
        XCTAssertEqual(ordinary.complete.count, 8)
        let strict = Reference.solve(configured, catalog: catalog)
        XCTAssertEqual(strict.domains[mewID]?.count, 1)
        XCTAssertEqual(strict.complete.count, 2)
        let explicit = Reference.solve(configured, catalog: catalog, explicit: ordinary.domains.mapValues(Array.init))
        XCTAssertEqual(explicit.proof.rawCount, 9)
        XCTAssertEqual(explicit.complete, strict.complete)
        let quick = try await EditSearch.quick(configured, catalog: catalog)
        XCTAssertEqual(try strict.validate(quick, request: configured, catalog: catalog), strict.complete)
    }
}
