import CloudKit
import Foundation
import PokelyticsCore
#if os(macOS)
import Security
#endif

/// System fields carry CloudKit's change tag. User-visible draft data, the
/// local editor and the engine checkpoint have separate persistence paths.
enum CloudRecord {
    static let zone = CKRecordZone.ID(zoneName: "TeamLibraryV2", ownerName: CKCurrentUserDefaultName)

    static func id(_ key: String) -> CKRecord.ID { CKRecord.ID(recordName: key, zoneID: zone) }

    static func systemFields(_ record: CKRecord) throws -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        if let error = coder.error { throw error }
        return coder.encodedData
    }

    static func encode(_ value: SyncRecord, fields: Data? = nil) throws -> CKRecord {
        let type = switch value {
        case .version: "TeamVersionV1"
        case .draft: "DraftV1"
        case .suiteVersion: "MatchupSuiteVersionV1"
        }
        let record: CKRecord
        if let fields {
            let coder = try NSKeyedUnarchiver(forReadingFrom: fields)
            defer { coder.finishDecoding() }
            guard let original = CKRecord(coder: coder), original.recordID == id(value.key),
                  original.recordType == type else { throw LibraryError.invalidRecord }
            record = original
        } else {
            record = CKRecord(recordType: type, recordID: id(value.key))
        }
        record["schema"] = NSNumber(value: value.storageSchema)
        record["payload"] = try JSONEncoder().encode(value) as NSData
        switch value {
        case .version(let version):
            record["teamID"] = version.teamID.uuidString as NSString
            record["parentIDs"] = version.parents.map(\.uuidString).sorted() as NSArray
            record["operation"] = version.operation.rawValue as NSString
            record["date"] = version.date as NSDate
        case .draft(let draft):
            record["source"] = draft.id.source.uuidString as NSString
            record["session"] = draft.id.session.uuidString as NSString
            record["sequence"] = NSNumber(value: draft.sequence)
            record["deviceClass"] = draft.device as NSString
            record["date"] = draft.date as NSDate
            record["baseVersion"] = draft.base?.uuidString as NSString?
            record["retired"] = NSNumber(value: draft.team == nil)
        case .suiteVersion(let version):
            record["suiteID"] = version.suiteID.uuidString as NSString
            record["parentIDs"] = version.parents.map(\.uuidString).sorted() as NSArray
            record["date"] = version.date as NSDate
            record["deleted"] = NSNumber(value: version.suite == nil)
        }
        return record
    }

    static func decode(_ record: CKRecord) throws -> SyncRecord {
        guard let schema = (record["schema"] as? NSNumber)?.intValue,
              schema == 1 || schema == 2 else { throw LibraryError.unsupported }
        guard let data = record["payload"] as? Data else { throw LibraryError.invalidRecord }
        let value = try JSONDecoder().decode(SyncRecord.self, from: data)
        guard value.storageSchema == schema else { throw LibraryError.invalidRecord }
        guard record.recordID == id(value.key) else { throw LibraryError.collision }
        switch value {
        case .version(let version):
            guard record.recordType == "TeamVersionV1", version.schema == 1,
                  record["teamID"] as? String == version.teamID.uuidString,
                  record["operation"] as? String == version.operation.rawValue,
                  Set(record["parentIDs"] as? [String] ?? []) == Set(version.parents.map(\.uuidString))
            else { throw LibraryError.invalidRecord }
        case .draft(let draft):
            guard record.recordType == "DraftV1", draft.schema == 1,
                  (record["sequence"] as? NSNumber)?.int64Value == draft.sequence,
                  (record["retired"] as? NSNumber)?.boolValue == (draft.team == nil),
                  record["source"] as? String == draft.id.source.uuidString,
                  record["session"] as? String == draft.id.session.uuidString,
                  record["baseVersion"] as? String == draft.base?.uuidString,
                  record["deviceClass"] as? String == draft.device else { throw LibraryError.invalidRecord }
        case .suiteVersion(let version):
            guard record.recordType == "MatchupSuiteVersionV1",
                  record["suiteID"] as? String == version.suiteID.uuidString,
                  Set(record["parentIDs"] as? [String] ?? []) == Set(version.parents.map(\.uuidString)),
                  (record["deleted"] as? NSNumber)?.boolValue == (version.suite == nil)
            else { throw LibraryError.invalidRecord }
        }
        return value
    }

    static func shouldRetry(_ proposed: SyncRecord, server: SyncRecord, installation: UUID) throws -> Bool {
        guard proposed.key == server.key else { throw LibraryError.invalidRecord }
        if proposed.sequence == server.sequence {
            guard proposed == server else { throw LibraryError.collision }
            return false
        }
        guard case .draft(let local) = proposed, case .draft(let remote) = server,
              local.id.source == installation, remote.team != nil else { return false }
        return local.sequence > remote.sequence
    }
}

/// Release builds can still be signed for development. Never key a local
/// checkpoint or account solely by compiler optimization or the DEBUG flag.
struct LibraryCloudConfiguration: Equatable, Sendable {
    let identifier: String
    let environment: String

    init?(info: [String: Any]) {
        guard let id = info["PokelyticsCloudContainer"] as? String,
              id.hasPrefix("iCloud."), id.count > "iCloud.".count, !id.contains("$("),
              let environment = info["PokelyticsCloudEnvironment"] as? String,
              environment == "Development" || environment == "Production" else { return nil }
        self.identifier = id
        self.environment = environment.lowercased()
    }

    #if os(macOS)
    /// A local Mac executable can run without a provisioning profile. Keep
    /// sync unavailable if the signed capabilities disagree with the bundle.
    var hasMacEntitlements: Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        func value(_ key: String) -> CFTypeRef? {
            SecTaskCopyValueForEntitlement(task, key as CFString, nil)
        }
        let containers = value("com.apple.developer.icloud-container-identifiers") as? [String]
        let services = value("com.apple.developer.icloud-services") as? [String]
        let signed = value("com.apple.developer.icloud-container-environment") as? String ?? "Development"
        return containers == [identifier] && services == ["CloudKit"] && signed.lowercased() == environment
            && value("com.apple.developer.aps-environment") != nil
    }
    #endif
}

actor CloudLibraryTransport: LibraryTransport, CKSyncEngineDelegate {
    private let configuration: LibraryCloudConfiguration
    private var container: CKContainer?
    private var engine: CKSyncEngine?
    private var current: Activation?
    private var receiver: LibraryReceiver?
    private var pending: [String: SyncRecord] = [:]
    private var fields: [String: Data] = [:]
    private var blocked = false

    /// The provisioned build setting also selects the signed entitlements.
    /// Never construct a CKContainer for an unsigned build or before opt-in.
    static func live() -> CloudLibraryTransport? {
        #if POKELYTICS_CLOUDKIT && !POKELYTICS_UNSIGNED && !targetEnvironment(simulator)
        guard let config = LibraryCloudConfiguration(info: Bundle.main.infoDictionary ?? [:]) else { return nil }
        #if os(macOS)
        guard config.hasMacEntitlements else { return nil }
        #endif
        return CloudLibraryTransport(configuration: config)
        #else
        return nil
        #endif
    }

    private init(configuration: LibraryCloudConfiguration) {
        self.configuration = configuration
    }

    func account() async throws -> SyncAccount {
        let cloud = container ?? CKContainer(identifier: configuration.identifier)
        container = cloud
        guard try await cloud.accountStatus() == .available else { throw CKError(.notAuthenticated) }
        let user = try await cloud.userRecordID()
        return SyncAccount(id: user.recordName,
                           environment: "\(configuration.identifier)/\(configuration.environment)")
    }

    private func verifyAccount(_ activation: Activation) async throws {
        guard current == activation else { throw LibraryError.stale }
        let latest = try await account()
        guard current == activation else { throw LibraryError.stale }
        guard latest == activation.account else {
            try await receiver?(activation, .accountChanged)
            throw LibraryError.stale
        }
    }

    func start(_ activation: Activation, metadata: SyncMetadata, receiver: @escaping LibraryReceiver) async throws {
        guard let database = container?.privateCloudDatabase, metadata.account == activation.account else {
            throw LibraryError.stale
        }
        self.receiver = receiver
        current = activation
        blocked = false
        fields = metadata.fields
        try await verifyAccount(activation)
        do {
            _ = try await database.recordZone(for: CloudRecord.zone)
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone {
            // Recreate a lost zone only after an explicit recovery decision
            // reset the old checkpoint and record change tags.
            if metadata.lastExchange != nil || !metadata.received.isEmpty || metadata.checkpoint != nil {
                try await receiver(activation, .zoneLost)
                return
            }
            try await verifyAccount(activation)
            _ = try await database.save(CKRecordZone(zoneID: CloudRecord.zone))
        }
        try await verifyAccount(activation)
        let state = try metadata.checkpoint.map { try JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0) }
        let config = CKSyncEngine.Configuration(database: database, stateSerialization: state, delegate: self)
        engine = CKSyncEngine(config)
    }

    func fetch(_ activation: Activation) async throws {
        guard current == activation, let engine, !blocked else { throw LibraryError.stale }
        try await engine.fetchChanges(.init(scope: .zoneIDs([CloudRecord.zone])))
        if blocked { throw LibraryError.stale }
    }

    func enqueue(_ records: [SyncRecord], for activation: Activation) async throws {
        guard current == activation, let engine, !blocked else { throw LibraryError.stale }
        pending = Dictionary(uniqueKeysWithValues: records.map { ($0.key, $0) })
        let desired = Set(records.map { CKSyncEngine.PendingRecordZoneChange.saveRecord(CloudRecord.id($0.key)) })
        let obsolete = engine.state.pendingRecordZoneChanges.filter { !desired.contains($0) }
        engine.state.remove(pendingRecordZoneChanges: obsolete)
        engine.state.add(pendingRecordZoneChanges: Array(desired))
    }

    func flush(_ activation: Activation) async throws {
        guard current == activation, let engine, !blocked else { throw LibraryError.stale }
        guard !pending.isEmpty else { return }
        try await engine.sendChanges(.init(scope: .zoneIDs([CloudRecord.zone])))
        if blocked { throw LibraryError.stale }
    }

    func stop() async {
        let previous = engine
        engine = nil
        current = nil
        receiver = nil
        pending = [:]
        fields = [:]
        blocked = true
        // A pause can originate inside an engine callback. Do not wait on
        // that callback to exit while holding its cancellation open.
        if let previous { Task { await previous.cancelOperations() } }
    }

    func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext,
                                   syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard engine === syncEngine, let current, !blocked, !pending.isEmpty else { return nil }
        do {
            try await verifyAccount(current)
            guard engine === syncEngine else { return nil }
            let scoped = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
            var records: [CKRecord] = []
            for case .saveRecord(let id) in scoped {
                guard let snapshot = pending[id.recordName], id.zoneID == CloudRecord.zone else { continue }
                records.append(try CloudRecord.encode(snapshot, fields: fields[snapshot.key]))
                if records.count == 100 { break }
            }
            return records.isEmpty ? nil : .init(recordsToSave: records, atomicByZone: false)
        } catch {
            try? await receiver?(current, .problem(Self.guidance(error)))
            return nil
        }
    }

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        guard engine === syncEngine, let current, let receiver, !blocked else { return }
        do {
            switch event {
            case .stateUpdate(let change):
                try await receiver(current, .checkpoint(try JSONEncoder().encode(change.stateSerialization)))
            case .accountChange:
                try await receiver(current, .accountChanged)
            case .fetchedDatabaseChanges(let change):
                if change.deletions.contains(where: { $0.zoneID == CloudRecord.zone }) {
                    try await receiver(current, .zoneLost)
                }
            case .fetchedRecordZoneChanges(let change):
                if change.deletions.contains(where: { $0.recordID.zoneID == CloudRecord.zone }) {
                    try await receiver(current, .zoneLost)
                    return
                }
                try await apply(change.modifications.map(\.record), sent: false, to: current)
            case .sentRecordZoneChanges(let change):
                try await apply(change.savedRecords, sent: true, to: current)
                for failure in change.failedRecordSaves where engine === syncEngine {
                    let id = failure.record.recordID
                    if failure.error.code == .serverRecordChanged, let latest = failure.error.serverRecord {
                        // Validate server content before adopting its tag. If our
                        // source has advanced, retry only the current sequence.
                        let ours = pending[id.recordName]
                        try await apply([latest], sent: false, to: current)
                        if let ours, try CloudRecord.shouldRetry(ours, server: CloudRecord.decode(latest),
                                                                  installation: current.installation) {
                            syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
                        }
                    } else {
                        try await report(failure.error, to: current)
                    }
                }
            case .didFetchRecordZoneChanges(let change):
                if let error = change.error, change.zoneID == CloudRecord.zone { try await report(error, to: current) }
            case .sentDatabaseChanges(let change):
                for failure in change.failedZoneSaves { try await report(failure.error, to: current) }
            default: break
            }
        } catch {
            // A failed local write must invalidate this generation before a
            // subsequent stateUpdate can advance the durable fetch checkpoint.
            guard engine === syncEngine else { return }
            blocked = true
            try? await receiver(current, .problem(Self.guidance(error)))
        }
    }

    private func apply(_ records: [CKRecord], sent: Bool, to activation: Activation) async throws {
        guard current == activation, let receiver else { throw LibraryError.stale }
        if !records.isEmpty { try await verifyAccount(activation) }
        var values: [SyncRecord] = []
        var tags: [String: Data] = [:]
        for record in records where record.recordID.zoneID == CloudRecord.zone {
            do {
                let value = try CloudRecord.decode(record)
                values.append(value)
                tags[value.key] = try CloudRecord.systemFields(record)
            } catch {
                let bytes = try NSKeyedArchiver.archivedData(withRootObject: record, requiringSecureCoding: true)
                try await receiver(activation, .invalid(record.recordID.recordName, bytes))
                throw error
            }
        }
        guard !values.isEmpty else { return }
        try await receiver(activation, sent ? .acknowledged(values, fields: tags) : .received(values, fields: tags))
        guard current == activation else { return }
        fields.merge(tags) { _, latest in latest }
        for value in values {
            if let local = pending[value.key], local.sequence <= value.sequence { pending[value.key] = nil }
        }
    }

    private func report(_ error: CKError, to activation: Activation) async throws {
        switch error.code {
        case .zoneNotFound, .userDeletedZone, .unknownItem: try await receiver?(activation, .zoneLost)
        case .notAuthenticated: try await receiver?(activation, .accountChanged)
        default: try await receiver?(activation, .problem(Self.guidance(error)))
        }
    }

    static func guidance(_ error: Error) -> String {
        guard let cloud = error as? CKError else { return "Changes kept locally. Check for an app update and retry." }
        switch cloud.code {
        case .quotaExceeded: return "Free space in iCloud, then retry."
        case .notAuthenticated: return "Sign in to iCloud in Settings, then retry."
        case .requestRateLimited, .serviceUnavailable, .zoneBusy:
            return "iCloud is busy. Wait \(Int(cloud.retryAfterSeconds ?? 30)) seconds before retrying."
        case .networkUnavailable, .networkFailure: return "Offline. Changes are queued until you reconnect."
        default: return "iCloud could not complete the transfer. Your local data is safe. Try again later."
        }
    }
}
