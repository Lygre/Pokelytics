import Foundation
import Observation
import PokelyticsCore
import SwiftData
#if canImport(UIKit)
import UIKit
#endif

@Model
final class LocalTeamRecord {
    @Attribute(.unique) var key: String
    var payload: Data

    init(key: String, payload: Data) {
        self.key = key
        self.payload = payload
    }
}

struct ActiveDraft: Codable, Equatable {
    var team: Team
    var selection: UUID?
    var dirty: Bool
    var base: UUID?
    var session: UUID? = nil
}

struct LibraryContents: Equatable {
    var graph = VersionGraph()
    var suites = SuiteVersionGraph()
    var active: ActiveDraft?
    var drafts = DraftLedger()
    var sync = SyncMetadata()
    var outbox: [String: SyncRecord] = [:]
    var installation = UUID()
    var migrated = false

    var savedTeams: [Team] {
        graph.teamIDs.compactMap { graph.current($0)?.team }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
        }
    }

    enum Transition { case edit, finish, keep, resume, finishAndResume }

    /// Undo never rewinds a sequence. Read session identity from the last
    /// committed local state, independently of the editor's undo history.
    mutating func updateSession(previous: ActiveDraft?, transition: Transition, device: String) throws {
        let oldID = previous?.session.map { DraftSnapshot.ID(source: installation, session: $0) }
        if transition == .finish || transition == .finishAndResume,
           let oldID, let old = drafts.records[oldID], old.team != nil {
            try drafts.receive(old.retired(by: installation))
        }
        guard var draft = active, draft.dirty else { return }
        let continuing = transition == .edit && draft.team.id == previous?.team.id
        // A restored backup may still reference a retired session. Its
        // watermark is immutable, so begin a fresh session for the next edit.
        let wasRetired = oldID.flatMap { drafts.records[$0] }.map { $0.team == nil } ?? false
        let id = (continuing && !wasRetired ? oldID : nil) ?? DraftSnapshot.ID(source: installation)
        draft.session = id.session
        active = draft

        // A resumed copy remains local through relaunch and selection changes.
        // Deliberately editing the copy authorizes a new independent snapshot.
        if transition == .resume || transition == .finishAndResume { return }
        if continuing, draft.team.hasSameContent(as: previous?.team ?? draft.team), draft.base == previous?.base {
            return
        }
        let sequence = (drafts.records[id]?.sequence ?? 0) + 1
        try drafts.receive(DraftSnapshot(id: id, sequence: sequence, device: device,
                                         base: draft.base, team: draft.team))
    }

    mutating func append(_ version: TeamVersion) throws {
        try graph.insert([version])
    }
}

/// Every row is routed by key before decoding. Unknown keys stay intact across
/// writes, including unsupported V1 data retained under a recovery prefix.
private struct Record<Value: Codable>: Codable {
    let schema: Int
    let value: Value

    static func schema(for value: Value) -> Int {
        switch value {
        case let draft as ActiveDraft: draft.team.storageSchema
        case let draft as DraftSnapshot: SyncRecord.draft(draft).storageSchema
        case let version as TeamVersion: SyncRecord.version(version).storageSchema
        case let version as SuiteVersion: SyncRecord.suiteVersion(version).storageSchema
        case let record as SyncRecord: record.storageSchema
        case let team as Team: team.storageSchema
        default: 1
        }
    }
}

@MainActor @Observable
final class TeamLibraryStore {
    typealias Writer = (ModelContext) throws -> Void
    // The SwiftData main context does not keep its container alive.
    @ObservationIgnored let container: ModelContainer
    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private let writer: Writer
    @ObservationIgnored private var rows: [String: LocalTeamRecord] = [:]
    @ObservationIgnored var didCommit: ((Bool, Bool) -> Void)?
    private(set) var state = LibraryContents()
    private(set) var recovered: [String: Data] = [:]
    var recoveryCount: Int { recovered.count }

    init(context: ModelContext, writer: @escaping Writer = { try $0.save() }) throws {
        self.container = context.container
        self.context = context
        self.writer = writer
        context.autosaveEnabled = false
        try read()
    }

    private func read() throws {
        let decoder = JSONDecoder()
        var versions: [TeamVersion] = []
        var suites: [SuiteVersion] = []
        for row in try context.fetch(FetchDescriptor<LocalTeamRecord>()) {
            rows[row.key] = row
            func decode<T: Codable>(_ type: T.Type) throws -> T {
                let record = try decoder.decode(Record<T>.self, from: row.payload)
                guard record.schema == Record<T>.schema(for: record.value) else { throw LibraryError.unsupported }
                return record.value
            }
            switch row.key {
            case "meta/installation":
                state.installation = try decode(UUID.self)
            case "meta/migrated":
                state.migrated = try decode(Bool.self)
            case "sync/current":
                state.sync = try decode(SyncMetadata.self)
            case let key where key.hasPrefix("outbox/"):
                let record = try decode(SyncRecord.self)
                guard key == "outbox/\(record.key)" else { throw LibraryError.invalidRecord }
                state.outbox[record.key] = record
            case "active/local":
                let draft = try decode(ActiveDraft.self)
                guard draft.team.validForStorage else { throw LibraryError.invalidRecord }
                state.active = draft
            case let key where key.hasPrefix("version/"):
                let version = try decode(TeamVersion.self)
                guard row.key == "version/\(version.id)" else { throw LibraryError.invalidRecord }
                versions.append(version)
            case let key where key.hasPrefix("suite/"):
                let version = try decode(SuiteVersion.self)
                guard key == "suite/\(version.id)" else { throw LibraryError.invalidRecord }
                suites.append(version)
            case let key where key.hasPrefix("draft/"):
                let draft = try decode(DraftSnapshot.self)
                guard key == "draft/\(draft.id.key)" else { throw LibraryError.invalidRecord }
                try state.drafts.receive(draft)
            case let key where key.hasPrefix("head/") || key.hasPrefix("library/"):
                continue // Rebuild the current saved list from immutable source rows.
            case let key where key.hasPrefix("meta/recovery/"):
                recovered[String(key.dropFirst("meta/recovery/".count))] = row.payload
            default:
                recovered[row.key] = row.payload
            }
        }
        try state.graph.insert(versions)
        try state.suites.insert(suites)
        if let active = state.active, let base = active.base,
           state.graph.versions[base]?.teamID != active.team.id { throw LibraryError.invalidRecord }
        if state.migrated && rows["meta/installation"] == nil { throw LibraryError.incompleteMigration }
    }

    func migrate(_ records: [String: Data]) throws {
        guard !state.migrated, rows.isEmpty else { throw LibraryError.incompleteMigration }
        var versions: [TeamVersion] = []
        var draft: ActiveDraft?
        var unknown: [String: Data] = [:]
        let decoder = JSONDecoder()
        for (key, bytes) in records {
            if key == "active-draft-v1",
               let value = try? decoder.decode(ActiveDraft.self, from: bytes), value.team.validForStorage {
                draft = value
            } else if let id = UUID(uuidString: key),
                      let team = try? decoder.decode(Team.self, from: bytes), team.id == id, team.validForStorage {
                versions.append(TeamVersion(team: team, operation: .imported))
            } else {
                unknown[key] = bytes
            }
        }
        try transaction(recovery: unknown) { next in
            try next.graph.insert(versions)
            if var value = draft {
                value.base = next.graph.current(value.team.id)?.id
                next.active = value
            }
            guard versions.count + unknown.count + (draft == nil ? 0 : 1) == records.count,
                  next.graph.teamIDs.count == versions.count else { throw LibraryError.incompleteMigration }
            next.migrated = true
        }
    }

    /// Build the entire mutation against a value snapshot. No observer sees
    /// tentative values and no SwiftData autosave can split a user operation.
    func transaction(recovery: [String: Data] = [:], transition: LibraryContents.Transition = .edit,
                     _ change: (inout LibraryContents) throws -> Void) throws {
        var next = state
        try change(&next)
        if next.active != state.active || transition != .edit {
            #if canImport(UIKit)
            let device = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
            #else
            let device = "Mac"
            #endif
            try next.updateSession(previous: state.active, transition: transition, device: device)
        }
        let graphChanged = next.graph.versions.count != state.graph.versions.count
        let suitesChanged = next.suites.versions.count != state.suites.versions.count
        let draftChanged = next.drafts != state.drafts
        if graphChanged || draftChanged || suitesChanged { next.reconcileOutbox() }
        let additions = next.outbox.filter { state.outbox[$0.key] != $0.value }
        let encoder = JSONEncoder()
        var newRows: [String: LocalTeamRecord] = [:]
        var removed: Set<String> = []
        func stage(_ key: String, _ payload: Data) {
            if let row = rows[key] {
                row.payload = payload
            } else {
                let row = LocalTeamRecord(key: key, payload: payload)
                context.insert(row)
                newRows[key] = row
            }
        }
        func write<T: Codable & Equatable>(_ key: String, _ value: T?) throws {
            guard let value else {
                if let row = rows[key] { context.delete(row); removed.insert(key) }
                return
            }
            let data = try encoder.encode(Record(schema: Record<T>.schema(for: value), value: value))
            if !state.migrated && next.migrated {
                guard try JSONDecoder().decode(Record<T>.self, from: data).value == value else {
                    throw LibraryError.incompleteMigration
                }
            }
            stage(key, data)
        }
        do {
            if rows["meta/installation"] == nil { try write("meta/installation", next.installation) }
            if next.active != state.active { try write("active/local", next.active) }
            if next.sync != state.sync { try write("sync/current", next.sync) }
            for (key, record) in additions { try write("outbox/\(key)", record) }
            for key in state.outbox.keys where next.outbox[key] == nil {
                try write("outbox/\(key)", Optional<SyncRecord>.none)
            }
            if draftChanged {
                for (id, value) in next.drafts.records where state.drafts.records[id] != value {
                    try write("draft/\(id.key)", value)
                }
            }
            if suitesChanged {
                for (key, version) in next.suites.versions where state.suites.versions[key] == nil {
                    try write("suite/\(key)", version)
                }
            }
            if graphChanged {
                for (key, version) in next.graph.versions where state.graph.versions[key] == nil {
                    try write("version/\(key)", version)
                }
                for id in next.graph.teamIDs where state.graph.heads(for: id) != next.graph.heads(for: id) {
                    try write("head/\(id)", next.graph.heads(for: id))
                    try write("library/\(id)", next.graph.current(id)?.team)
                }
            }
            for (key, bytes) in recovery { stage("meta/recovery/\(key)", bytes) }
            if state.migrated != next.migrated { try write("meta/migrated", next.migrated) }
            try writer(context)
        } catch {
            context.rollback()
            throw error
        }
        rows.merge(newRows) { _, new in new }
        for key in removed { rows[key] = nil }
        recovered.merge(recovery) { _, new in new }
        state = next
        didCommit?(graphChanged, !additions.isEmpty)
    }
}
