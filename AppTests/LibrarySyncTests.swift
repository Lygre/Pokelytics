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

extension LibrarySyncTests {
    @MainActor
    func testFailedFetchCannotAdvanceCheckpoint() async throws {
        let transport = FakeLibraryTransport()
        let editor = try workspace(transport)
        let container = editor.store.container
        var writable = true
        let writer = try TeamLibraryStore(context: ModelContext(container)) {
            guard writable else { throw CocoaError(.fileWriteOutOfSpace) }
            try $0.save()
        }
        let client = try Workspace(catalog: editor.catalog, store: writer, transport: transport)
        await client.sync.enable()
        let session = await transport.activation
        let receiver = await transport.receiver
        let current = try XCTUnwrap(session)
        let send = try XCTUnwrap(receiver)
        writable = false
        do {
            try await send(current, .received([.version(.init(team: Team()))], fields: [:]))
            XCTFail("A failed local write must interrupt the fetch.")
        } catch {}
        writable = true
        try await send(current, .checkpoint(Data([9])))
        XCTAssertNil(writer.state.sync.checkpoint)
        XCTAssertTrue(client.savedTeams.isEmpty)
        XCTAssertEqual(client.sync.status, "Needs attention")
    }

    @MainActor
    func testLostZoneNeedsDecisionBeforeRepopulation() async throws {
        let transport = FakeLibraryTransport()
        let editor = try workspace(transport)
        XCTAssertTrue(editor.save())
        await editor.sync.enable()
        let first = await transport.take()
        let session = await transport.activation
        let receiver = await transport.receiver
        try await receiver?(XCTUnwrap(session), .zoneLost)
        XCTAssertTrue(editor.sync.zoneLost)
        await editor.sync.resumeIfEnabled()
        await editor.sync.syncNow()
        let held = await transport.take()
        XCTAssertTrue(held.isEmpty)
        XCTAssertEqual(editor.savedTeams.count, 1)
        await editor.sync.enable(recreateZone: true)
        let rebuilt = await transport.take()
        XCTAssertEqual(rebuilt, first)
        XCTAssertFalse(editor.sync.zoneLost)
    }

    @MainActor
    func testRebuildingSameZoneTwiceRetainsBothUnknownPayloadsLocally() async throws {
        let transport = FakeLibraryTransport()
        let editor = try workspace(transport)
        await editor.sync.enable()
        let payloads = [Data([1, 2]), Data([3, 4])]
        for bytes in payloads {
            let activation = await transport.activation
            let receiver = await transport.receiver
            let session = try XCTUnwrap(activation)
            let send = try XCTUnwrap(receiver)
            try await send(session, .invalid("unknown", bytes))
            try await send(session, .zoneLost)
            await editor.sync.enable(recreateZone: true)
            XCTAssertTrue(editor.store.state.sync.quarantine.isEmpty)
        }

        let reopened = try TeamLibraryStore(context: ModelContext(editor.store.container))
        XCTAssertEqual(reopened.recoveryCount, 2)
        XCTAssertEqual(Set(reopened.recovered.values), Set(payloads))
        let uploaded = await transport.take()
        XCTAssertTrue(uploaded.isEmpty)
    }

    @MainActor
    func testFailedAccountResetPreservesQuarantineAndQueueUntilRetry() async throws {
        let transport = FakeLibraryTransport()
        await transport.setAck(false)
        let original = try workspace(transport)
        let container = original.store.container
        var writable = true
        let store = try TeamLibraryStore(context: ModelContext(container)) {
            guard writable else { throw CocoaError(.fileWriteOutOfSpace) }
            try $0.save()
        }
        let editor = try Workspace(catalog: original.catalog, store: store, transport: transport)
        editor.renameDraft("Pending")
        await editor.sync.enable()
        let activation = await transport.activation
        let receiver = await transport.receiver
        let session = try XCTUnwrap(activation)
        let bytes = Data([42])
        try await XCTUnwrap(receiver)(session, .invalid("future", bytes))
        _ = await transport.take()
        await transport.setAccount("second")
        await editor.sync.syncNow()
        let before = store.state
        XCTAssertEqual(before.outbox.count, 1)
        writable = false
        await editor.sync.enable(associateNewAccount: true)
        let failed = try TeamLibraryStore(context: ModelContext(container))
        XCTAssertEqual(failed.state, before)
        XCTAssertTrue(failed.recovered.isEmpty)
        XCTAssertEqual(store.state, before)
        let attempted = await transport.take()
        XCTAssertTrue(attempted.isEmpty)

        writable = true
        await editor.sync.enable(associateNewAccount: true)
        let reopened = try TeamLibraryStore(context: ModelContext(container))
        XCTAssertEqual(reopened.state.sync.account?.id, "second")
        XCTAssertTrue(reopened.state.sync.quarantine.isEmpty)
        XCTAssertEqual(reopened.recoveryCount, 1)
        let recovery = try XCTUnwrap(reopened.recovered.first)
        XCTAssertTrue(recovery.key.contains(session.account.key))
        XCTAssertTrue(recovery.key.hasSuffix("/future"))
        XCTAssertEqual(recovery.value, bytes)
    }

    @MainActor
    func testPauseCoalescesOfflineTypingAndIgnoresOldAcknowledgement() async throws {
        let transport = FakeLibraryTransport()
        let editor = try workspace(transport)
        await editor.sync.enable()
        await editor.sync.pause()
        editor.renameDraft("One")
        editor.renameDraft("Two")
        editor.renameDraft("Three")
        XCTAssertEqual(editor.sync.pending, 1)
        await editor.sync.syncNow()
        let paused = await transport.take()
        XCTAssertTrue(paused.isEmpty)
        await editor.sync.enable()
        let changes = await transport.take()
        XCTAssertEqual(changes.map(\.sequence), [3])
        XCTAssertEqual(editor.sync.pending, 0)
    }
}

extension LibrarySyncTests {
    @MainActor
    func testOfflineFirstOptInCannotBindToAnUnreviewedFutureAccount() async throws {
        let transport = FakeLibraryTransport()
        let editor = try workspace(transport)
        XCTAssertTrue(editor.save())
        await transport.setOffline(true)
        await editor.sync.enable()
        XCTAssertFalse(editor.sync.enabled)
        XCTAssertNil(editor.store.state.sync.account)
        await transport.setAccount("second")
        await transport.setOffline(false)
        await editor.sync.resumeIfEnabled()
        await editor.sync.syncNow()
        let automatic = await transport.take()
        XCTAssertTrue(automatic.isEmpty)
        await editor.sync.enable()
        let explicit = await transport.take()
        XCTAssertEqual(explicit.count, 1)
        XCTAssertEqual(editor.store.state.sync.account?.id, "second")
    }
}
