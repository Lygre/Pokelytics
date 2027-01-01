import Foundation
import PokelyticsCore

struct SyncAccount: Equatable, Hashable, Codable, Sendable {
    let id: String
    let environment: String
    var key: String { "\(environment)/TeamLibraryV2/\(id)" }
}

struct Activation: Equatable, Sendable {
    let account: SyncAccount
    let installation: UUID
    let generation = UUID()
}

struct SyncMetadata: Equatable, Codable, Sendable {
    var account: SyncAccount?
    var enabled = false
    var checkpoint: Data?
    var fields: [String: Data] = [:]
    var received: [String: Int64] = [:]
    var lastExchange: Date?
    var zoneLost = false
    var quarantine: [String: Data] = [:]
}

enum LibraryEvent: Sendable {
    case received([SyncRecord], fields: [String: Data])
    case acknowledged([SyncRecord], fields: [String: Data])
    case checkpoint(Data)
    case invalid(String, Data)
    case accountChanged
    case zoneLost
    case problem(String)
}

typealias LibraryReceiver = @Sendable (Activation, LibraryEvent) async throws -> Void

protocol LibraryTransport: Actor {
    func account() async throws -> SyncAccount
    func start(_ activation: Activation, metadata: SyncMetadata, receiver: @escaping LibraryReceiver) async throws
    func fetch(_ activation: Activation) async throws
    func enqueue(_ records: [SyncRecord], for activation: Activation) async throws
    func flush(_ activation: Activation) async throws
    func stop() async
}

extension LibraryContents {
    var outgoing: [SyncRecord] {
        let versions = graph.versions.values.filter { !graph.pending.contains($0.id) }.map(SyncRecord.version)
        let definitions = suites.versions.values.filter { !suites.pending.contains($0.id) }.map(SyncRecord.suiteVersion)
        let owned = drafts.records.values.filter { $0.id.source == installation }.map(SyncRecord.draft)
        return versions + owned + definitions
    }

    /// Rebuild from immutable versions and the latest local sequence. One row
    /// per identity keeps typing coalesced even across a crash or a pause.
    mutating func reconcileOutbox() {
        guard sync.account != nil else { return }
        for record in outgoing where (sync.received[record.key] ?? 0) < record.sequence {
            outbox[record.key] = record
        }
    }

    mutating func receive(_ records: [SyncRecord], fields: [String: Data], acknowledgement: Bool) throws {
        if !acknowledgement {
            let result = try LibraryMerge.reduce(local: .init(graph: graph, drafts: drafts, suites: suites),
                                                 incoming: records)
            graph = result.state.graph
            drafts = result.state.drafts
            suites = result.state.suites
        }
        for record in records {
            guard record.sequence >= sync.received[record.key] ?? 0 else { continue }
            sync.received[record.key] = record.sequence
            if let data = fields[record.key] { sync.fields[record.key] = data }
            if outbox[record.key] == record { outbox[record.key] = nil }
            if !acknowledgement, let pending = outbox[record.key], pending.sequence < record.sequence {
                // The newer server draft has already been validated and stored.
                outbox[record.key] = nil
            }
        }
    }
}
