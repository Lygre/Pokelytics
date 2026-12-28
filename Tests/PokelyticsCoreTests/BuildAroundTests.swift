import Foundation
import XCTest
@testable import PokelyticsCore

@MainActor
final class BuildAroundTests: XCTestCase {
    func testPartnerIdeasTrackKnownEvidenceAndRecoverFromAFieldError() async throws {
        let catalog = try Catalog.bundled(), index = RecommendationIndex(catalog: catalog)
        var team = Team(catalogRevision: catalog.revision, members: [Member(set: .init(species: "dragonite"))])
        func ideas(_ evidence: RecommendationEvidence) async throws -> [String] {
            let anchor = try BuildAnchor(team: team, memberID: team.members[0].id, catalog: catalog)
            let preview = try BuildAroundPlan(team: team, anchor: anchor, choice: .current, catalog: catalog)
            let report = try await RecommendationEngine.search(.init(team: team), catalog: catalog, index: index)
            XCTAssertEqual(preview.readiness, report.readiness)
            XCTAssertEqual(preview.readiness.evidence, evidence)
            let ideas = FavoritePartner.suggestions(in: report, for: anchor)
            XCTAssertEqual(ideas.count, 3)
            XCTAssertEqual(ideas.first?.choice.id, report.ranked.first?.id)
            XCTAssertEqual(Set(ideas.map(\.benefit)).count, ideas.count)
            XCTAssertEqual(Set(ideas.map { $0.choice.speciesID }).count, ideas.count)
            for idea in ideas {
                XCTAssertTrue(report.ranked.contains(idea.choice))
                XCTAssertEqual(idea.choice.evidence, evidence)
                if evidence == .typesOnly {
                    XCTAssertTrue(idea.choice.score.contributions.allSatisfy { $0.metric == .defense })
                }
            }
            return ideas.map(\.id)
        }
        let blank = try await ideas(.typesOnly)
        team.members[0].set.moves = ["extremespeed"]
        _ = try await ideas(.knownMoves)
        team.members[0].set.moves = []
        let cleared = try await ideas(.typesOnly)
        XCTAssertEqual(blank, cleared)
        let full = try XCTUnwrap(catalog.sets.first { $0.id == "dragonite-dance" }?.set)
        team.members[0].set = full
        let complete = try await ideas(.complete)
        team.members[0].set.moves[0] = "missing-move"
        let anchor = try BuildAnchor(team: team, memberID: team.members[0].id, catalog: catalog)
        XCTAssertThrowsError(try BuildAroundPlan(team: team, anchor: anchor, choice: .current, catalog: catalog)) {
            XCTAssertTrue($0.localizedDescription.localizedCaseInsensitiveContains("Move"))
        }
        team.members[0].set = full
        let repaired = try await ideas(.complete)
        XCTAssertEqual(complete, repaired)
        team.members[0].set = .init(species: "pikachu", nickname: "Spark", moves: ["thunderbolt"])
        _ = try await ideas(.knownMoves)
    }

    func testKeepExactSetPreservesAllFieldsAndOrder() async throws {
        let catalog = try Catalog.bundled()
        var custom = PokemonSet(species: "dragonite", nickname: "Sky", gender: "F", level: 99, item: "leftovers",
                                evs: Stats(hp: 32), ivs: Stats(atk: 20), teraType: .steel,
                                moves: ["roost", "extremespeed"], shiny: true, happiness: 2,
                                pokeball: "greatball", extraLines: ["Original: true"])
        custom.explicitLevel = true
        custom.explicitIVStats = [.atk, .def]
        custom.explicitEVStats = [.hp, .spe]
        let member = Member(set: custom)
        let team = Team(catalogRevision: catalog.revision, members: [member])
        let anchor = try BuildAnchor(team: team, memberID: member.id, catalog: catalog)
        XCTAssertEqual(anchor.policy, .exact)
        let preview = try BuildAroundPlan(team: team, anchor: anchor, choice: .current, catalog: catalog)
        XCTAssertEqual(preview.proposed.members.first, member)
        XCTAssertEqual(ShowdownCodec.export(preview.proposed, catalog: catalog), ShowdownCodec.export(team, catalog: catalog))
        XCTAssertEqual(preview.readiness.evidence, .knownMoves)
        XCTAssertThrowsError(try BuildAroundPlan(team: team, anchor: anchor, choice: .strategy(.dance), catalog: catalog))
        var changed = team
        changed.members[0].set.moves.reverse()
        XCTAssertFalse(anchor.matches(changed, catalog: catalog))
        changed = team
        changed.members[0].set.explicitLevel = nil
        XCTAssertFalse(anchor.matches(changed, catalog: catalog))
    }

    func testBlankFavoriteSupportsStrategiesWithoutChangingLocks() async throws {
        let catalog = try Catalog.bundled()
        let member = Member(set: .init(species: "dragonite"))
        let team = Team(catalogRevision: catalog.revision, members: [member])
        let anchor = try BuildAnchor(team: team, memberID: member.id, catalog: catalog)
        XCTAssertEqual(anchor.policy, .species)
        XCTAssertEqual(anchor.alternatives(in: catalog).count, 3)
        let current = try BuildAroundPlan(team: team, anchor: anchor, choice: .current, catalog: catalog)
        XCTAssertEqual(current.readiness.evidence, .typesOnly)
        let plan = try BuildAroundPlan(team: team, anchor: anchor, choice: .strategy(.dance), catalog: catalog)
        XCTAssertEqual(plan.id, BuildAroundChoice.strategy(.dance))
        XCTAssertEqual(plan.proposed.members.map(\.set), plan.builds.prefix(4).map(\.set))
        XCTAssertEqual(plan.proposed.members[0].id, member.id)
        XCTAssertTrue(plan.proposed.members.allSatisfy { !$0.locked })
        XCTAssertEqual(plan.fullTeam?.members.map(\.set), plan.builds.map(\.set))
        XCTAssertEqual(plan.readiness.evidence, .complete)
        XCTAssertTrue(plan.changes.contains { $0.name == "Moves" })
        var changed = team
        changed.editRevision += 1
        XCTAssertThrowsError(try plan.checkedTeam(current: changed, catalog: catalog))
        changed = team
        changed.members[0].locked = true
        let locked = try BuildAnchor(team: changed, memberID: member.id, catalog: catalog)
        XCTAssertEqual(locked.policy, .exact)
        XCTAssertThrowsError(try BuildAnchor(team: changed, memberID: member.id, policy: .species, catalog: catalog))
        XCTAssertThrowsError(try BuildAroundPlan(team: changed, anchor: locked, choice: .build("dragonite-band"), catalog: catalog))
    }

    func testFormAndPartnerIdentityArePreserved() async throws {
        let catalog = try Catalog.bundled()
        let base = Member(set: .init(species: "ogerpon"))
        var team = Team(catalogRevision: catalog.revision, members: [base])
        let original = try BuildAnchor(team: team, memberID: base.id, catalog: catalog)
        XCTAssertThrowsError(try BuildAroundPlan(team: team, anchor: original, choice: .build("ogerponwellspring-dance"), catalog: catalog))
        team.members[0].set.item = "wellspringmask"
        let form = try BuildAnchor(team: team, memberID: base.id, policy: .species, catalog: catalog)
        XCTAssertEqual(form.formID, "ogerponwellspring")
        XCTAssertEqual(form.alternatives(in: catalog).count, 1)
        XCTAssertFalse(original.matches(team, catalog: catalog))

        var pivot = try XCTUnwrap(catalog.sets.first { $0.id == "primarina-pivot" }?.set)
        pivot.explicitEVStats = [.hp, .spa, .spd]
        let dragon = Member(set: .init(species: "dragonite"))
        team.members = [Member(set: pivot, locked: true), dragon]
        let anchor = try BuildAnchor(team: team, memberID: dragon.id, catalog: catalog)
        let core = try BuildAroundPlan(team: team, anchor: anchor, choice: .strategy(.dance), catalog: catalog)
        XCTAssertEqual(core.proposed.members.first, team.members.first)
        XCTAssertEqual(core.proposed.members[1].id, dragon.id)
        team.members[0].set.nickname = "Mine"
        XCTAssertThrowsError(try BuildAroundPlan(team: team, anchor: anchor, choice: .strategy(.dance), catalog: catalog))
        team.members[0] = Member(set: .init(species: "pikachu"))
        let alternate = try BuildAnchor(team: team, memberID: team.members[0].id, catalog: catalog)
        XCTAssertEqual(alternate.alternatives(in: catalog).count, 0)
        XCTAssertThrowsError(try BuildAroundPlan(team: team, anchor: anchor, choice: .strategy(.dance), catalog: catalog))
    }
}
