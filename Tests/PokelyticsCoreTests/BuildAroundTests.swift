import Foundation
import XCTest
@testable import PokelyticsCore

@MainActor
final class BuildAroundTests: XCTestCase {
    func testFavoritePreservesCurrentSetAndIdentityAcrossSearches() async throws {
        let catalog = try Catalog.bundled()
        var initial = Team(catalogRevision: catalog.revision)
        let member = Member(set: PokemonSet(species: "kingambit", nickname: "Chess", moves: ["ironhead"]))
        initial.members.append(member)
        let plan = try BuildAroundPlan(team: initial, choice: .current(member.id), catalog: catalog)
        XCTAssertEqual(plan.favoriteID, member.id)
        XCTAssertEqual(plan.readiness.evidence, .knownMoves)
        XCTAssertFalse(initial.members[0].locked)
        let core = try plan.checkedTeam(current: initial, catalog: catalog)
        XCTAssertEqual(core.members, [Member(id: member.id, set: member.set, locked: true)])
        let swaps = try await RecommendationEngine.search(.init(team: core, options: .init(mode: .swap)), catalog: catalog)
        XCTAssertTrue(swaps.ranked.isEmpty)
        let request = RecommendationRequest(team: core)
        let report = try await RecommendationEngine.lookahead(request, catalog: catalog)
        var result = core
        _ = try RecommendationEngine.apply(try XCTUnwrap(report.ranked.first), currentRequest: request,
                                           team: &result, catalog: catalog)
        XCTAssertEqual(result.members.first, core.members.first)
        XCTAssertThrowsError(try plan.checkedTeam(current: result, catalog: catalog))
        initial.editRevision += 1
        XCTAssertThrowsError(try plan.checkedTeam(current: initial, catalog: catalog))
    }

    func testDraftFavoriteAndExplicitStrategyChanges() throws {
        let catalog = try Catalog.bundled()
        let team = Team(catalogRevision: catalog.revision)
        let blank = try BuildAroundPlan(team: team, choice: .species("Dragonite"), catalog: catalog)
        XCTAssertEqual(blank.readiness.evidence, .typesOnly)
        XCTAssertEqual(blank.proposed.members.first?.set, PokemonSet(species: "dragonite"))
        XCTAssertThrowsError(try BuildAroundPlan(team: blank.proposed, choice: .build("dragonite-band"), catalog: catalog)) {
            XCTAssertEqual($0 as? BuildAroundError, .locked)
        }
        var unlocked = blank.proposed
        unlocked.members[0].locked = false
        let choice = try BuildAroundPlan(team: unlocked, choice: .build("dragonite-band"), catalog: catalog)
        XCTAssertEqual(choice.favoriteID, blank.favoriteID)
        XCTAssertEqual(choice.proposed.members.count, 1)
        XCTAssertEqual(choice.proposed.members[0].set.item, "choiceband")
        XCTAssertTrue(choice.proposed.members[0].locked)
        XCTAssertEqual(choice.readiness.evidence, .complete)
        XCTAssertThrowsError(try BuildAroundPlan(team: team, choice: .build("retired"), catalog: catalog))
        XCTAssertThrowsError(try BuildAroundPlan(team: team, choice: .species("missing"), catalog: catalog))
    }

    func testCoreNeverOverwritesPartnersOrOverfills() throws {
        let catalog = try Catalog.bundled()
        let team = Team(catalogRevision: catalog.revision)
        let core = try BuildAroundPlan(team: team, choice: .strategy(.dance), catalog: catalog)
        var conflict = core.proposed
        conflict.members[1].set.nickname = "Original"
        XCTAssertThrowsError(try BuildAroundPlan(team: conflict, choice: .strategy(.dance), catalog: catalog)) {
            guard case .conflict = $0 as? BuildAroundError else { return XCTFail("Expected partner conflict") }
        }
        let repeated = try BuildAroundPlan(team: core.proposed, choice: .strategy(.dance), catalog: catalog)
        XCTAssertEqual(repeated.proposed, core.proposed)
        var full = team
        full.members = ["primarina", "kingambit", "dragapult"].map { Member(set: .init(species: $0)) }
        XCTAssertThrowsError(try BuildAroundPlan(team: full, choice: .strategy(.dance), catalog: catalog)) {
            XCTAssertEqual($0 as? BuildAroundError, .full)
        }
    }

    func testCorePreservesAnImportedExactSetAndItsLock() throws {
        let catalog = try Catalog.bundled()
        let team = Team(catalogRevision: catalog.revision)
        let core = try BuildAroundPlan(team: team, choice: .strategy(.dance), catalog: catalog)
        let text = ShowdownCodec.export(core.proposed, catalog: catalog)
        var imported = try ImportPreview(text: text, mode: .newTeam, active: team, catalog: catalog).confirmed(against: team)
        imported.members[0].locked = true
        XCTAssertNotNil(imported.members[0].set.explicitEVStats)
        let repeated = try BuildAroundPlan(team: imported, choice: .strategy(.dance), catalog: catalog)
        XCTAssertEqual(repeated.proposed, imported)
    }

    func testDraftStartsWithRequiredFormEquipmentOrMove() throws {
        let catalog = try Catalog.bundled()
        let team = Team(catalogRevision: catalog.revision)
        for id in ["ogerponcornerstone", "ogerponwellspring", "keldeoresolute"] {
            let plan = try BuildAroundPlan(team: team, choice: .species(id), catalog: catalog)
            let set = try XCTUnwrap(plan.proposed.members.first?.set)
            XCTAssertEqual(catalog.effectiveSpecies(for: set)?.id, id)
            XCTAssertEqual(set.item, catalog.species[id]?.requiredItems?.first)
            XCTAssertEqual(set.moves.first, catalog.species[id]?.requiredMove)
            XCTAssertEqual(plan.readiness.evidence, id == "keldeoresolute" ? .knownMoves : .typesOnly)
        }
    }
}
