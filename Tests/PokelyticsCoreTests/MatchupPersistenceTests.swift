import PokelyticsCore
import XCTest

final class MatchupPersistenceTests: XCTestCase {
    private func check() -> MatchupTest {
        MatchupTest(name: "Keep removal", note: "Lost to Spikes", rule: .init(kind: .resilience))
    }

    func testLegacyTeamAndTestBearingSyncPayloads() throws {
        let legacy = """
        {"id":"\(UUID())","name":"Balance","formatID":"gen9ou","catalogRevision":"old","editRevision":2,"members":[]}
        """
        var team = try JSONDecoder().decode(Team.self, from: Data(legacy.utf8))
        XCTAssertTrue(team.matchupTests.isEmpty)
        XCTAssertTrue(team.matchupSuites.isEmpty)
        XCTAssertEqual(team.storageSchema, 1)
        let suite = MatchupSuite(name: "Safety net", tests: [check()])
        team.matchupTests = [check()]
        team.matchupSuites = [suite.independentCopy()]
        XCTAssertTrue(team.validForStorage)
        let version = TeamVersion(team: team)
        let draft = DraftSnapshot(id: .init(source: UUID()), sequence: 1, device: "Mac", base: version.id, team: team)
        for value in [SyncRecord.version(version), .draft(draft), .suiteVersion(.init(suite: suite))] {
            XCTAssertEqual(value.storageSchema, 2)
            let data = try JSONEncoder().encode(value)
            XCTAssertEqual(try JSONDecoder().decode(SyncRecord.self, from: data), value)
        }
        team.matchupTests = suite.tests
        team.matchupSuites = [suite]
        XCTAssertFalse(team.validForStorage, "Duplicate test IDs would associate results with the wrong row")
    }

    func testIndependentCopyAndShowdownBoundaries() throws {
        let catalog = try Catalog.bundled()
        let team = Team(catalogRevision: catalog.revision, members: [Member(set: .init(species: "gliscor"))],
                        matchupTests: [check()], matchupSuites: [.init(name: "Safety net", tests: [check()])])
        let copy = team.independentCopy()
        XCTAssertNotEqual(team.id, copy.id)
        XCTAssertNotEqual(team.matchupSuites.first?.id, copy.matchupSuites.first?.id)
        XCTAssertTrue(Set(team.allMatchupTests.map(\.id)).isDisjoint(with: copy.allMatchupTests.map(\.id)))
        XCTAssertEqual(team.allMatchupTests.map(\.rule), copy.allMatchupTests.map(\.rule))
        XCTAssertEqual(team.allMatchupTests.map(\.note), copy.allMatchupTests.map(\.note))
        XCTAssertEqual(ShowdownCodec.export(team, catalog: catalog),
                       ShowdownCodec.export(Team(members: team.members), catalog: catalog))
        for mode in ImportMode.allCases {
            let preview = ImportPreview(text: "Dragonite", mode: mode, active: team, catalog: catalog)
            let result = try preview.confirmed(against: team)
            XCTAssertEqual(result.matchupTests, mode == .newTeam ? [] : team.matchupTests)
            XCTAssertEqual(result.matchupSuites, mode == .newTeam ? [] : team.matchupSuites)
        }
    }

    func testSuiteAncestryDelayedParentsAndDeletionConflict() throws {
        var suite = MatchupSuite(name: "Balance", tests: [check()])
        let root = SuiteVersion(suite: suite)
        suite.name = "Tournament"
        let edit = SuiteVersion(suite: suite, parents: [root.id])
        let deletion = SuiteVersion(deleting: suite.id, parents: [root.id])
        let childOnly = try LibraryMerge.reduce(local: .init(), incoming: [.suiteVersion(edit), .suiteVersion(edit)])
        XCTAssertEqual(childOnly.state.suites.pending, [edit.id])
        XCTAssertTrue(childOnly.state.suites.heads(for: suite.id).isEmpty)
        let left = try LibraryMerge.reduce(local: childOnly.state, incoming: [.suiteVersion(deletion), .suiteVersion(root)])
        let right = try LibraryMerge.reduce(local: .init(), incoming: [root, edit, deletion].map(SyncRecord.suiteVersion))
        XCTAssertEqual(left, right)
        XCTAssertTrue(left.changedTeams.isEmpty)
        XCTAssertNil(left.state.suites.current(suite.id))
        XCTAssertEqual(left.state.suites.heads(for: suite.id), [edit.id, deletion.id])
        var graph = left.state.suites
        XCTAssertThrowsError(try graph.insert([SuiteVersion(id: root.id, suite: suite)]))
        XCTAssertThrowsError(try graph.insert([SuiteVersion(suite: suite.independentCopy(), parents: [root.id])]))
        let loop = UUID()
        XCTAssertThrowsError(try graph.insert([SuiteVersion(id: loop, suite: suite, parents: [loop])]))
        XCTAssertEqual(graph, left.state.suites)
    }
}
