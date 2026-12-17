import Foundation

public enum SyncRecord: Equatable, Codable, Sendable {
    case version(TeamVersion)
    case draft(DraftSnapshot)

    public var key: String {
        switch self {
        case .version(let version): "v-\(version.id)"
        case .draft(let draft): "d-\(draft.id.key)"
        }
    }

    public var sequence: Int64 {
        switch self {
        case .version: 1
        case .draft(let draft): draft.sequence
        }
    }
}

public struct LibraryState: Equatable, Sendable {
    public var graph: VersionGraph
    public var drafts: DraftLedger
    public init(graph: VersionGraph = VersionGraph(), drafts: DraftLedger = DraftLedger()) {
        self.graph = graph
        self.drafts = drafts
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
        for record in incoming {
            switch record {
            case .version(let version): versions.append(version)
            case .draft(let draft): try next.drafts.receive(draft)
            }
        }
        try next.graph.insert(versions)
        let changed = next.graph.teamIDs.filter { next.graph.heads(for: $0) != local.graph.heads(for: $0) }
        return MergeResult(state: next, changedTeams: changed)
    }
}
