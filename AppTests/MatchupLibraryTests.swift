import CloudKit
import PokelyticsCore
import SwiftData
import XCTest
@testable import Pokelytics

final class MatchupLibraryTests: XCTestCase {
    private func suite() -> MatchupSuite {
        let test = MatchupTest(name: "Removal", note: "Keep a backup", rule: .init(kind: .resilience))
        return MatchupSuite(name: "Tournament", tests: [test])
    }

    @MainActor
    private func workspace(_ transport: FakeLibraryTransport? = nil) throws -> Workspace {
        let schema = Schema([LocalTeamRecord.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let store = try TeamLibraryStore(context: container.mainContext)
        return try Workspace(catalog: Catalog.bundled(), store: store, transport: transport)
    }

    @MainActor
    func testTeamTestsAreUndoableAndIndependentAcrossRelaunch() throws {
        let editor = try workspace()
        XCTAssertTrue(editor.save())
        let original = editor.team
        var reusable = suite()
        try editor.saveSuite(reusable)
        let first = try XCTUnwrap(editor.suiteHeads(for: reusable.id).first)
        XCTAssertEqual(editor.team, original)
        XCTAssertFalse(editor.dirty)
        XCTAssertFalse(editor.canUndo)
        var proposed = original
        proposed.matchupSuites = [reusable.independentCopy()]
        proposed.matchupTests = [reusable.tests[0].independentCopy()]
        try editor.commitAtomically(proposed)
        XCTAssertEqual(editor.drafts.first?.team, editor.team)
        editor.undo()
        XCTAssertTrue(editor.team.hasSameContent(as: original))
        try editor.commitAtomically(proposed)
        let reopened = try Workspace(catalog: editor.catalog, context: ModelContext(editor.store.container))
        XCTAssertEqual(reopened.team, editor.team)
        XCTAssertEqual(reopened.savedMatchupSuites, [reusable])
        reusable.tests[0].name = "Revised"
        try reopened.saveSuite(reusable, expectedHead: first.id)
        XCTAssertThrowsError(try reopened.deleteSuite(reusable.id, expectedHead: first.id))
        let latest = try XCTUnwrap(reopened.suiteHeads(for: reusable.id).first)
        try reopened.deleteSuite(reusable.id, expectedHead: latest.id)
        XCTAssertTrue(reopened.savedMatchupSuites.isEmpty)
        XCTAssertEqual(reopened.team, editor.team)
        XCTAssertEqual(reopened.team.matchupSuites[0].tests[0].name, "Removal")
        XCTAssertTrue(reopened.save())
        XCTAssertTrue(reopened.save())
        XCTAssertEqual(reopened.store.state.graph.versions.count, 2)
        XCTAssertTrue(reopened.save(asCopy: true))
        XCTAssertNotEqual(reopened.team.matchupSuites.first?.id, proposed.matchupSuites.first?.id)
        XCTAssertEqual(reopened.team.allMatchupTests.map(\.name), proposed.allMatchupTests.map(\.name))
    }

    @MainActor
    func testRestoreRequiresAnExplicitTestChoiceAndCopiesUseTheSnapshot() throws {
        let editor = try workspace()
        editor.add(.init(species: "dragonite"))
        XCTAssertTrue(editor.save())
        let before = try XCTUnwrap(editor.base)
        var revised = editor.team
        revised.matchupSuites = [suite()]
        revised.matchupTests = suite().tests
        revised.members[0].locked = true
        try editor.commitAtomically(revised)
        XCTAssertTrue(editor.save())
        let after = try XCTUnwrap(editor.base)
        XCTAssertThrowsError(try editor.restore(versionID: before, asCopy: false))
        XCTAssertEqual(editor.base, after)
        try editor.restore(versionID: before, asCopy: false, matchupTests: .current)
        XCTAssertFalse(editor.team.members[0].locked)
        XCTAssertEqual(editor.team.allMatchupTests, revised.allMatchupTests)
        try editor.restore(versionID: before, asCopy: false, matchupTests: .historical)
        XCTAssertTrue(editor.team.allMatchupTests.isEmpty)
        try editor.restore(versionID: after, asCopy: true)
        XCTAssertNotEqual(editor.team.id, revised.id)
        XCTAssertEqual(editor.team.allMatchupTests.map(\.note), revised.allMatchupTests.map(\.note))
        XCTAssertNotEqual(editor.team.matchupTests.first?.id, revised.matchupTests.first?.id)
        // The open copy belongs to another team. Keep the destination's own empty suite.
        try editor.restore(versionID: after, asCopy: false, matchupTests: .current)
        XCTAssertTrue(editor.team.allMatchupTests.isEmpty)
        XCTAssertEqual(editor.team.id, revised.id)
    }

    @MainActor
    func testRestoreSeesTestsSavedOnAnotherDeviceEvenWithAnOlderOpenEditor() throws {
        let editor = try workspace()
        XCTAssertTrue(editor.save())
        let root = try XCTUnwrap(editor.base)
        var incoming = editor.team
        incoming.matchupSuites = [suite()]
        try editor.store.transaction { try $0.append(TeamVersion(team: incoming, parents: [root])) }
        XCTAssertTrue(editor.baseAdvanced)
        XCTAssertTrue(editor.team.allMatchupTests.isEmpty)
        XCTAssertThrowsError(try editor.restore(versionID: root, asCopy: false))
        try editor.restore(versionID: root, asCopy: false, matchupTests: .current)
        XCTAssertEqual(editor.team.matchupSuites, incoming.matchupSuites)
    }

    @MainActor
    func testConcurrentEditAndDeletionConvergeWithIndependentCopy() async throws {
        let a = FakeLibraryTransport(), b = FakeLibraryTransport()
        let left = try workspace(a), right = try workspace(b)
        var definition = suite()
        try left.saveSuite(definition)
        let initial = try XCTUnwrap(left.suiteHeads(for: definition.id).first)
        await left.sync.enable()
        await b.deliver(a.take())
        await right.sync.enable()
        XCTAssertEqual(right.savedMatchupSuites, [definition])
        definition.name = "Edited offline"
        try left.saveSuite(definition, expectedHead: initial.id)
        try right.deleteSuite(definition.id, expectedHead: initial.id)
        await left.sync.syncNow()
        await right.sync.syncNow()
        await a.deliver(b.take())
        await b.deliver(a.take())
        await left.sync.syncNow()
        await right.sync.syncNow()
        XCTAssertEqual(left.store.state.suites, right.store.state.suites)
        XCTAssertTrue(left.savedMatchupSuites.isEmpty)
        XCTAssertEqual(left.conflictingSuiteIDs, [definition.id])
        let versions = left.suiteHeads(for: definition.id)
        let heads = Set(versions.map(\.id))
        let deleted = try XCTUnwrap(versions.first { $0.suite == nil })
        try left.resolveSuite(definition.id, heads: heads, choice: .keepBoth(deleted.id))
        XCTAssertThrowsError(try left.resolveSuite(definition.id, heads: heads, choice: .use(deleted.id)))
        await left.sync.syncNow()
        await b.deliver(a.take())
        await right.sync.syncNow()
        XCTAssertEqual(left.store.state.suites, right.store.state.suites)
        XCTAssertTrue(right.conflictingSuiteIDs.isEmpty)
        let copy = try XCTUnwrap(right.savedMatchupSuites.first)
        XCTAssertEqual(copy.name, definition.name)
        XCTAssertNotEqual(copy.id, definition.id)
        XCTAssertNotEqual(copy.tests[0].id, definition.tests[0].id)
        XCTAssertTrue(right.savedTeams.isEmpty)
        XCTAssertTrue(right.drafts.isEmpty)
    }

    @MainActor
    func testFailedSuiteWriteAndUnacknowledgedReplay() async throws {
        let transport = FakeLibraryTransport()
        let editor = try workspace(transport)
        let container = editor.store.container
        let failing = try Workspace(catalog: editor.catalog, context: ModelContext(container)) { _ in
            throw CocoaError(.fileWriteOutOfSpace)
        }
        let definition = suite()
        XCTAssertThrowsError(try failing.saveSuite(definition))
        XCTAssertTrue(failing.savedMatchupSuites.isEmpty)
        await transport.setAck(false)
        await editor.sync.enable()
        try editor.saveSuite(definition)
        XCTAssertEqual(editor.sync.pending, 1)
        await editor.sync.syncNow()
        let sent = await transport.take()
        let next = FakeLibraryTransport()
        let reopened = try TeamLibraryStore(context: ModelContext(container))
        let client = try Workspace(catalog: editor.catalog, store: reopened, transport: next)
        XCTAssertEqual(client.savedMatchupSuites, [definition])
        await client.sync.resumeIfEnabled()
        let replay = await next.take()
        XCTAssertEqual(sent, replay)
        XCTAssertEqual(replay.count, 1)
        XCTAssertEqual(client.sync.pending, 0)
    }

    @MainActor
    func testUpgradedRefetchClearsOnlyTheValidatedQuarantineEntry() async throws {
        let transport = FakeLibraryTransport()
        let editor = try workspace(transport)
        await editor.sync.enable()
        let session = await transport.activation
        let receiver = await transport.receiver
        let active = try XCTUnwrap(session)
        let send = try XCTUnwrap(receiver)
        let record = SyncRecord.suiteVersion(.init(suite: suite()))
        let bytes = Data([1, 2, 3])
        try await send(active, .invalid(record.key, bytes))
        try await send(active, .invalid("other", Data([4])))
        try await send(active, .received([record], fields: [:]))
        let reopened = try TeamLibraryStore(context: ModelContext(editor.store.container))
        XCTAssertEqual(reopened.state.sync.quarantine, ["other": Data([4])])
        XCTAssertEqual(Array(reopened.recovered.values), [bytes])
        XCTAssertEqual(reopened.state.suites.versions.count, 1)
    }

    func testCloudRecordsProtectTestsFromLegacyClients() throws {
        let definition = suite()
        let root = SuiteVersion(suite: definition)
        let deleted = SuiteVersion(deleting: definition.id, parents: [root.id])
        let team = Team(matchupSuites: [definition.independentCopy()])
        let draft = DraftSnapshot(id: .init(source: UUID()), sequence: 1, device: "Mac", base: nil, team: team)
        for record in [SyncRecord.suiteVersion(root), .suiteVersion(deleted), .version(.init(team: team)), .draft(draft)] {
            let encoded = try CloudRecord.encode(record)
            XCTAssertEqual((encoded["schema"] as? NSNumber)?.intValue, 2)
            XCTAssertEqual(try CloudRecord.decode(encoded), record)
            encoded["schema"] = NSNumber(value: 1)
            XCTAssertThrowsError(try CloudRecord.decode(encoded))
        }
        let malformed = try CloudRecord.encode(.suiteVersion(root))
        malformed["suiteID"] = UUID().uuidString as NSString
        XCTAssertThrowsError(try CloudRecord.decode(malformed))
    }
}
