import Foundation
import Observation
import PokelyticsCore

@MainActor @Observable
final class LibrarySyncCoordinator {
    let store: TeamLibraryStore
    private let transport: (any LibraryTransport)?
    private var activation: Activation?
    private var request: UUID?
    private(set) var issue: String?
    private(set) var requiresChoice = false
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private let now: () -> Date

    init(store: TeamLibraryStore, transport: (any LibraryTransport)?, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.transport = transport
        self.now = now
    }

    var pending: Int {
        if enabled, store.state.sync.account == nil { return store.state.outgoing.count }
        return store.state.outbox.count
    }
    var available: Bool { transport != nil }
    var enabled: Bool { store.state.sync.enabled }
    var exchanging: Bool { request != nil }
    var lastExchange: Date? { store.state.sync.lastExchange }
    var zoneLost: Bool { store.state.sync.zoneLost }
    var status: String {
        if issue != nil || requiresChoice || zoneLost || !store.state.sync.quarantine.isEmpty
            || (enabled && !available) { return "Needs attention" }
        guard enabled else { return store.state.sync.account == nil ? "On this device" : "Paused" }
        return pending > 0 || lastExchange == nil || exchanging ? "Waiting to sync" : "Synced"
    }

    func schedule() {
        guard enabled else { return }
        debounce?.cancel()
        debounce = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            await self?.syncNow()
        }
    }

    func resumeIfEnabled() async {
        if enabled { await syncNow() }
    }

    func enable(associateNewAccount: Bool = false, recreateZone: Bool = false) async {
        guard available else { issue = "This build is not configured for iCloud. Local saves are available."; return }
        await exchange(explicitEnable: true, associateNewAccount: associateNewAccount, recreateZone: recreateZone)
    }

    func pause() async {
        request = nil
        activation = nil
        debounce?.cancel()
        do {
            try store.transaction { $0.sync.enabled = false }
            issue = nil
            requiresChoice = false
        } catch { issue = error.localizedDescription }
        await transport?.stop()
    }

    func syncNow() async {
        await exchange(explicitEnable: false, associateNewAccount: false, recreateZone: false)
    }

    private func exchange(explicitEnable: Bool, associateNewAccount: Bool, recreateZone: Bool) async {
        // An unavailable first account cannot authorize an unattended upload
        // to whichever account happens to be signed in at a future launch.
        guard request == nil, explicitEnable || (enabled && store.state.sync.account != nil),
              let transport, !zoneLost || recreateZone else { return }
        let id = UUID()
        request = id
        issue = nil
        defer { if request == id { request = nil } }
        do {
            let account = try await transport.account()
            guard request == id else { return }
            let changed = store.state.sync.account.map { $0 != account } ?? false
            if changed && !associateNewAccount {
                await pause()
                requiresChoice = true
                return
            }
            if changed || recreateZone {
                activation = nil
                await transport.stop()
                guard request == id else { return }
                // A lost zone may leave the only copy of unsupported records
                // here. Archive them locally in the same write as the reset.
                // The exchange ID keeps repeated rebuilds of one zone distinct.
                let previous = store.state.sync
                let prefix = "icloud/\(previous.account?.key ?? "unbound")/\(id.uuidString)"
                let archive = Dictionary(uniqueKeysWithValues: previous.quarantine.map {
                    ("\(prefix)/\($0.key)", $0.value)
                })
                try store.transaction(recovery: archive) {
                    $0.outbox.removeAll()
                    $0.sync = SyncMetadata(account: account, enabled: true)
                }
            }
            requiresChoice = false
            if store.state.sync.account == nil || !enabled {
                try store.transaction {
                    $0.sync.account = account
                    $0.sync.enabled = true
                }
            }
            let session = activation ?? Activation(account: account, installation: store.state.installation)
            if activation == nil {
                activation = session
                try await transport.start(session, metadata: store.state.sync) { [weak self] sender, event in
                    try await self?.receive(event, from: sender)
                }
            }
            guard activation == session, request == id else { return }
            // Always fetch before the first send, including after re-enabling.
            try await transport.fetch(session)
            guard activation == session, request == id, issue == nil else { return }
            try store.transaction { $0.reconcileOutbox() }
            let batch = Array(store.state.outbox.values)
            try await transport.enqueue(batch, for: session)
            guard activation == session, request == id else { return }
            try await transport.flush(session)
            guard activation == session, request == id, issue == nil else { return }
            if pending == 0 { try store.transaction { $0.sync.lastExchange = now() } }
            else if store.state.outbox.values.contains(where: { !batch.contains($0) }) { schedule() }
        } catch {
            guard request == id else { return }
            activation = nil
            issue = issue ?? CloudLibraryTransport.guidance(error)
            await transport.stop()
        }
    }

    private func receive(_ event: LibraryEvent, from sender: Activation) async throws {
        guard activation == sender, enabled, store.state.sync.account == sender.account else { return }
        do {
            try await consume(event)
        } catch {
            // Invalidate the session at the single-writer boundary as well as
            // in CloudKit. A delayed stateUpdate must never commit past a
            // failed local write, even when a different transport is injected.
            if activation == sender {
                activation = nil
                issue = issue ?? "Couldn’t store incoming changes. Check device storage, then sync again."
                await transport?.stop()
            }
            throw error
        }
    }

    private func consume(_ event: LibraryEvent) async throws {
        switch event {
        case .accountChanged:
            await pause()
            requiresChoice = true
        case .zoneLost:
            try store.transaction { $0.sync.zoneLost = true }
            await pause()
        case .problem(let message):
            issue = message
        case .invalid(let key, let data):
            try store.transaction { $0.sync.quarantine[key] = data }
            issue = "Unrecognized iCloud data retained for recovery. Check for an app update."
        case .checkpoint(let data):
            try store.transaction { $0.sync.checkpoint = data }
        case .received(let records, let fields):
            do {
                // A newer build may now understand a previously quarantined
                // record. Retire its warning only after a successful merge,
                // preserving the original bytes for local recovery.
                let metadata = store.state.sync
                let prefix = "icloud/\(metadata.account?.key ?? "unbound")/\(UUID().uuidString)"
                var recovered: [String: Data] = [:]
                for record in records {
                    if let bytes = metadata.quarantine[record.key] {
                        recovered["\(prefix)/\(record.key)"] = bytes
                    }
                }
                try store.transaction(recovery: recovered) { next in
                    try next.receive(records, fields: fields, acknowledgement: false)
                    for record in records { next.sync.quarantine[record.key] = nil }
                }
            } catch let error as LibraryError {
                try store.transaction { $0.sync.quarantine[UUID().uuidString] = try JSONEncoder().encode(records) }
                issue = error.localizedDescription
                throw error
            }
        case .acknowledged(let records, let fields):
            try store.transaction { try $0.receive(records, fields: fields, acknowledgement: true) }
        }
    }
}
