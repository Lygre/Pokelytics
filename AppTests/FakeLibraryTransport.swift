import Foundation
import PokelyticsCore
@testable import Pokelytics

actor FakeLibraryTransport: LibraryTransport {
    var accountID = "first"
    var calls = 0
    var activation: Activation?
    var receiver: LibraryReceiver?
    var uploaded: [SyncRecord] = []
    var incoming: [SyncRecord] = []
    var acknowledge = true
    var offline = false

    func account() async throws -> SyncAccount {
        calls += 1
        if offline { throw URLError(.notConnectedToInternet) }
        return SyncAccount(id: accountID, environment: "tests")
    }

    func start(_ activation: Activation, metadata: SyncMetadata, receiver: @escaping LibraryReceiver) async throws {
        calls += 1
        self.activation = activation
        self.receiver = receiver
    }

    func fetch(_ activation: Activation) async throws {
        calls += 1
        if !incoming.isEmpty {
            try await receiver?(activation, .received(incoming, fields: [:]))
            incoming = []
        }
    }

    func enqueue(_ records: [SyncRecord], for activation: Activation) async throws {
        calls += 1
        uploaded += records
        if acknowledge { try await receiver?(activation, .acknowledged(records, fields: [:])) }
    }

    func flush(_ activation: Activation) async throws { calls += 1 }
    func stop() async { activation = nil; receiver = nil }
    func setAccount(_ id: String) { accountID = id }
    func setOffline(_ value: Bool) { offline = value }
    func setAck(_ value: Bool) { acknowledge = value }
    func deliver(_ records: [SyncRecord]) { incoming += records }
    func take() -> [SyncRecord] { defer { uploaded = [] }; return uploaded }
}
