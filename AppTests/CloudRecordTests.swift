import CloudKit
import PokelyticsCore
import SwiftData
import XCTest
@testable import Pokelytics

final class CloudRecordTests: XCTestCase {
    func testCloudEnvironmentIsExplicitAndIndependentOfDebugFlag() throws {
        let identifier = "iCloud.app.pokelytics.rebuild"
        func config(_ id: String, _ environment: String) -> LibraryCloudConfiguration? {
            LibraryCloudConfiguration(info: [
                "PokelyticsCloudContainer": id, "PokelyticsCloudEnvironment": environment
            ])
        }

        XCTAssertNil(LibraryCloudConfiguration(info: [:]))
        XCTAssertNil(config("iCloud.$(UNRESOLVED)", "Development"))
        XCTAssertNil(config("iCloud.", "Development"))
        XCTAssertNil(config(identifier, "Release"))
        let development = try XCTUnwrap(config(identifier, "Development"))
        XCTAssertEqual(development.identifier, identifier)
        XCTAssertEqual(development.environment, "development")
        XCTAssertEqual(config(identifier, "Production")?.environment, "production")
    }

    func testMacDraftRoundTripsThroughTheSharedZone() throws {
        let draft = DraftSnapshot(id: .init(source: UUID()), sequence: 1, device: "Mac", base: nil, team: Team())
        let record = try CloudRecord.encode(.draft(draft))
        XCTAssertEqual(record.recordID.zoneID.zoneName, "TeamLibraryV2")
        XCTAssertEqual(record.recordType, "DraftV1")
        XCTAssertEqual(record["deviceClass"] as? String, "Mac")
        XCTAssertEqual(try CloudRecord.decode(record), .draft(draft))
    }

    func testRecordRoundTripPreservesFieldsAndExcludesEditor() throws {
        let team = Team(members: [Member(set: .init(species: "gliscor", extraLines: ["Unknown"]), locked: true)])
        let version = TeamVersion(team: team)
        let draft = DraftSnapshot(id: .init(source: UUID()), sequence: 7, device: "iPhone", base: version.id, team: team)
        for record in [SyncRecord.version(version), .version(.init(deleting: team.id, parents: [version.id])),
                       .draft(draft), .draft(try draft.retired(by: draft.id.source))] {
            let encoded = try CloudRecord.encode(record)
            XCTAssertEqual(encoded.recordID.recordName, record.key)
            XCTAssertEqual(encoded.recordID.zoneID.zoneName, "TeamLibraryV2")
            XCTAssertNil(encoded["selection"])
            XCTAssertNil(encoded["undo"])
            let fields = try CloudRecord.systemFields(encoded)
            XCTAssertEqual(try CloudRecord.decode(encoded), record)
            XCTAssertEqual(try CloudRecord.decode(CloudRecord.encode(record, fields: fields)), record)
        }
    }

    func testUnknownSchemaMalformedPayloadAndWrongID() throws {
        let value = SyncRecord.version(TeamVersion(team: Team()))
        let record = try CloudRecord.encode(value)
        record["schema"] = NSNumber(value: 8)
        XCTAssertThrowsError(try CloudRecord.decode(record))
        record["schema"] = NSNumber(value: 1)
        record["payload"] = Data([1]) as NSData
        XCTAssertThrowsError(try CloudRecord.decode(record))
        record["payload"] = try JSONEncoder().encode(SyncRecord.version(.init(team: Team()))) as NSData
        XCTAssertThrowsError(try CloudRecord.decode(record))
    }

    func testServerRecordConflictAndStaleSequence() throws {
        let source = UUID()
        let id = DraftSnapshot.ID(source: source)
        let draft = DraftSnapshot(id: id, sequence: 1, device: "iPad", base: nil, team: Team())
        let retired = try draft.retired(by: source)
        XCTAssertTrue(try CloudRecord.shouldRetry(.draft(retired), server: .draft(draft), installation: source))
        XCTAssertFalse(try CloudRecord.shouldRetry(.draft(retired), server: .draft(draft), installation: UUID()))
        XCTAssertFalse(try CloudRecord.shouldRetry(.draft(draft), server: .draft(retired), installation: source))
        let other = DraftSnapshot(id: id, sequence: 1, device: "iPad", base: nil, team: Team())
        XCTAssertThrowsError(try CloudRecord.shouldRetry(.draft(other), server: .draft(draft), installation: source))
    }

    func testDuplicateIDIntegrityError() throws {
        let version = TeamVersion(team: Team())
        let duplicate = TeamVersion(id: version.id, team: Team())
        XCTAssertThrowsError(try CloudRecord.shouldRetry(.version(version), server: .version(duplicate), installation: UUID()))
    }

    @MainActor
    func testNoCloudBeforeOptInAndOfflineLaunch() async throws {
        let transport = FakeLibraryTransport()
        let schema = Schema([LocalTeamRecord.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: schema, configurations: [config])
        let store = try TeamLibraryStore(context: container.mainContext)
        let editor = try Workspace(catalog: Catalog.bundled(), store: store, transport: transport)
        await editor.sync.resumeIfEnabled()
        editor.renameDraft("Offline")
        let calls = await transport.calls
        XCTAssertEqual(calls, 0)
        await transport.setOffline(true)
        await editor.sync.enable()
        XCTAssertEqual(editor.sync.status, "Needs attention")
        XCTAssertTrue(editor.save())
        XCTAssertEqual(editor.savedTeams.first?.name, "Offline")
    }
}
