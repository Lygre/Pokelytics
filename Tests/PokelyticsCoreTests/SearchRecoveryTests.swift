import XCTest
@testable import PokelyticsCore

@MainActor
final class SearchRecoveryTests: XCTestCase {
    private func roster(_ ids: [String], _ catalog: Catalog) throws -> Team {
        let members = try ids.map { id in
            Member(set: try XCTUnwrap(catalog.sets.first { $0.id == id && $0.validated }, id).set)
        }
        return Team(catalogRevision: catalog.revision, members: members)
    }

    func testEverySuggestedFilterChangeRestoresExactlyItsAdvertisedActions() async throws {
        let catalog = try Catalog.bundled()
        var team = try roster(["kingambit-endgame", "irontreads-support", "dragonite-dance"], catalog)
        team.members[0].locked = true
        var options = SearchOptions(mode: .swap)
        options.pinnedSet = "rillaboom-band"
        options.requiredRoles = [.hazardRemoval]
        options.reduceWeaknesses = [.ground]
        options.profile.typeWeights[.ground] = 2
        let request = RecommendationRequest(team: team, options: options)
        let empty = try await RecommendationEngine.search(request, catalog: catalog)
        XCTAssertTrue(empty.ranked.isEmpty)
        let changes = empty.filterChanges(for: request, catalog: catalog)
        XCTAssertEqual(Set(changes.map(\.id)), [.pin("rillaboom-band"), .teamRole(.hazardRemoval), .fewerWeaknesses(.ground)])
        for change in changes {
            var expected = options
            switch change.id {
            case .pin: expected.pinnedSet = nil
            case .teamRole: expected.requiredRoles.remove(.hazardRemoval)
            case .fewerWeaknesses: expected.reduceWeaknesses.remove(.ground)
            default: XCTFail("Only user-selected filters should be removable")
            }
            XCTAssertEqual(change.options, expected)
            let retry = RecommendationRequest(team: team, options: change.options)
            let report = try await RecommendationEngine.search(retry, catalog: catalog)
            XCTAssertEqual(report.ranked.count, change.count)
            XCTAssertGreaterThan(change.count, 0)
            XCTAssertFalse(report.ranked.contains { $0.outgoingID == team.members[0].id })
            XCTAssertTrue(report.filterChanges(for: retry, catalog: catalog).isEmpty)
            XCTAssertTrue(empty.filterChanges(for: retry, catalog: catalog).isEmpty, "A stale report must not edit a fresh request")
        }
        XCTAssertEqual(request.options, options)
    }

    func testCollectionAndAliasRecoveryNeverDropsOtherExclusions() async throws {
        let catalog = try Catalog.bundled()
        let team = Team(catalogRevision: catalog.revision)
        let saved = try roster(["rotomwash-pivot"], catalog)
        var options = SearchOptions()
        options.scope = .saved
        options.pinnedSet = "rotomwash-pivot"
        options.excludedSpecies = ["kingambit"]
        let request = RecommendationRequest(team: team, options: options, savedTeams: [saved])
        let empty = try await RecommendationEngine.search(request, catalog: catalog)
        let changes = empty.filterChanges(for: request, catalog: catalog)
        let expand = try XCTUnwrap(changes.first { $0.id == .savedOnly })
        XCTAssertEqual(expand.options.scope, .all)
        XCTAssertEqual(expand.options.pinnedSet, options.pinnedSet)
        XCTAssertEqual(expand.count, 1)

        options.scope = .catalog
        options.excludedSpecies.formUnion(["Rotom-W", "rotomwash"])
        let conflict = RecommendationRequest(team: team, options: options)
        let report = try await RecommendationEngine.search(conflict, catalog: catalog)
        let aliases = report.filterChanges(for: conflict, catalog: catalog)
        let include = try XCTUnwrap(aliases.first { $0.id == .excludedSpecies("rotomwash") })
        XCTAssertEqual(include.options.excludedSpecies, ["kingambit"])
        XCTAssertTrue(include.title.contains("Rotom-Wash"))
        let next = RecommendationRequest(team: team, options: include.options)
        let restored = try await RecommendationEngine.search(next, catalog: catalog)
        XCTAssertEqual(restored.ranked.count, include.count)
        XCTAssertEqual(restored.ranked.first?.incoming.id, options.pinnedSet)
    }
}
