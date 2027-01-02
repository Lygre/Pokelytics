import Foundation

public extension Team {
    /// An older reader must reject these payloads before it can rewrite a
    /// team and silently omit its unknown matchup definitions.
    var storageSchema: Int { matchupTests.isEmpty && matchupSuites.isEmpty ? 1 : 2 }
}

public enum SyncRecord: Equatable, Codable, Sendable {
    case version(TeamVersion)
    case draft(DraftSnapshot)
    case suiteVersion(SuiteVersion)

    public var key: String {
        switch self {
        case .version(let version): "v-\(version.id)"
        case .draft(let draft): "d-\(draft.id.key)"
        case .suiteVersion(let version): "s-\(version.id)"
        }
    }

    public var sequence: Int64 {
        switch self {
        case .version, .suiteVersion: 1
        case .draft(let draft): draft.sequence
        }
    }

    public var storageSchema: Int {
        switch self {
        case .version(let version): version.team?.storageSchema ?? 1
        case .draft(let draft): draft.team?.storageSchema ?? 1
        case .suiteVersion: 2
        }
    }
}

public struct LibraryState: Equatable, Sendable {
    public var graph: VersionGraph
    public var drafts: DraftLedger
    public var suites: SuiteVersionGraph
    public init(graph: VersionGraph = VersionGraph(), drafts: DraftLedger = DraftLedger(),
                suites: SuiteVersionGraph = SuiteVersionGraph()) {
        self.graph = graph
        self.drafts = drafts
        self.suites = suites
    }
}

public struct MergeResult: Equatable, Sendable {
    public let state: LibraryState
    public let changedTeams: Set<UUID>
}

public enum LibraryMerge {
    /// A rejected batch leaves both the immutable graph and draft ledger intact.
    /// This also makes a retry after a missing fetch checkpoint idempotent.
    public static func reduce(local: LibraryState, incoming: [SyncRecord]) throws -> MergeResult {
        var next = local
        var versions: [TeamVersion] = []
        var suites: [SuiteVersion] = []
        for record in incoming {
            switch record {
            case .version(let version): versions.append(version)
            case .draft(let draft): try next.drafts.receive(draft)
            case .suiteVersion(let version): suites.append(version)
            }
        }
        try next.graph.insert(versions)
        try next.suites.insert(suites)
        let changed = next.graph.teamIDs.filter { next.graph.heads(for: $0) != local.graph.heads(for: $0) }
        return MergeResult(state: next, changedTeams: changed)
    }
}
