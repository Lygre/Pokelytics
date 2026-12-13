import PokelyticsCore
import SwiftData
import XCTest
@testable import Pokelytics

final class LibrarySyncTests: XCTestCase {
    @MainActor
    private func workspace(_ transport: FakeLibraryTransport) throws -> Workspace {
        let schema = Schema([LocalTeamRecord.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let store = try TeamLibraryStore(context: container.mainContext)
        return try Workspace(catalog: Catalog.bundled(), store: store, transport: transport)
    }

    @MainActor
    func testDraftFromSecondDeviceNeverOpens() async throws {
        let a = FakeLibraryTransport(), b = FakeLibraryTransport()
        let left = try workspace(a), right = try workspace(b)
        left.renameDraft("Same name")
        right.renameDraft("Same name")
        let first = left.team
        await right.sync.enable()
        await a.deliver(b.take())
        await left.sync.enable()
        XCTAssertEqual(left.drafts.count, 2)
        XCTAssertEqual(left.team, first)
        XCTAssertTrue(left.dirty)
        let sent = await a.take()
        XCTAssertEqual(sent.count, 1)
        let source = try XCTUnwrap(left.drafts.first { $0.team?.id == right.team.id })
        try left.resumeAsCopy(source)
        let resumed = left.team
        XCTAssertTrue(right.save())
        await right.sync.syncNow()
        await a.deliver(b.take())
        await left.sync.syncNow()
        XCTAssertEqual(left.team, resumed)
        XCTAssertFalse(left.drafts.contains(source))
    }

    @MainActor
    func testOldAccountCallbacksIgnored() async throws {
        let transport = FakeLibraryTransport()
        let editor = try workspace(transport)
        editor.renameDraft("First")
        await editor.sync.enable()
        let first = await transport.activation
        let sink = await transport.receiver
        _ = await transport.take()
        await transport.setAccount("second")
        await editor.sync.syncNow()
        XCTAssertTrue(editor.sync.requiresChoice)
        try await sink?(XCTUnwrap(first), .received([.version(TeamVersion(team: Team()))], fields: [:]))
        XCTAssertTrue(editor.savedTeams.isEmpty)
        let records = await transport.take()
        XCTAssertTrue(records.isEmpty)
    }

    @MainActor
    func testInterruptedAckResendsIdempotently() async throws {
        let transport = FakeLibraryTransport()
        await transport.setAck(false)
        let editor = try workspace(transport)
        editor.renameDraft("One")
        await editor.sync.enable()
        let first = await transport.take()
        let activation = await transport.activation
        let sink = await transport.receiver
        XCTAssertEqual(editor.sync.pending, 1)
        editor.renameDraft("Two")
        try await sink?(XCTUnwrap(activation), .acknowledged(first, fields: [:]))
        XCTAssertEqual(editor.sync.pending, 1)
        let container = editor.store.container
        let second = FakeLibraryTransport()
        let store = try TeamLibraryStore(context: ModelContext(container))
        let reopened = try Workspace(catalog: editor.catalog, store: store, transport: second)
        await reopened.sync.resumeIfEnabled()
        let replay = await second.take()
        XCTAssertEqual(replay.count, 1)
        XCTAssertEqual(replay.first?.sequence, 2)
        XCTAssertEqual(reopened.sync.pending, 0)
    }

    @MainActor
    func testOfflineSiblingsConverge() async throws {
        let a = FakeLibraryTransport(), b = FakeLibraryTransport()
        let left = try workspace(a), right = try workspace(b)
        XCTAssertTrue(left.save())
        await left.sync.enable()
        await b.deliver(a.take())
        await right.sync.enable()
        XCTAssertTrue(right.open(try XCTUnwrap(right.savedTeams.first)))
        right.renameDraft("Right")
        left.renameDraft("Left")
        XCTAssertTrue(left.save())
        await left.sync.syncNow()
        await b.deliver(a.take())
        await right.sync.syncNow()
        XCTAssertTrue(right.baseAdvanced)
        XCTAssertEqual(right.team.name, "Right")
        XCTAssertTrue(right.save())
        await right.sync.syncNow()
        await a.deliver(b.take())
        await left.sync.syncNow()
        XCTAssertEqual(left.store.state.graph, right.store.state.graph)
        XCTAssertEqual(left.store.state.graph.heads(for: left.team.id).count, 2)
        XCTAssertTrue(left.savedTeams.isEmpty)
        XCTAssertTrue(right.savedTeams.isEmpty)
    }
}
