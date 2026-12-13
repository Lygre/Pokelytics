import Foundation

public enum LibraryError: LocalizedError {
    case invalidRecord, unsupported, collision, stale, notOwner, incompleteMigration

    public var errorDescription: String? {
        switch self {
        case .invalidRecord: "A library record is damaged or has invalid ancestry."
        case .unsupported: "This library requires a newer version of Pokélytics."
        case .collision: "Two different records have the same identity. Both need review."
        case .stale: "The library changed. Review the latest versions and try again."
        case .notOwner: "Only the device that started a draft can retire it."
        case .incompleteMigration: "Couldn’t verify the local library upgrade. Your original library is still available."
        }
    }
}

/// Version dates are labels. Only a complete chain of parent links confers precedence.
public struct VersionGraph: Equatable, Sendable {
    public private(set) var versions: [UUID: TeamVersion] = [:]
    public private(set) var pending: Set<UUID> = []
    private var tips: [UUID: Set<UUID>] = [:]

    public init() {}

    public func heads(for id: UUID) -> Set<UUID> { tips[id] ?? [] }

    public func current(_ id: UUID) -> TeamVersion? {
        guard let heads = tips[id], heads.count == 1, let key = heads.first else { return nil }
        return versions[key]
    }

    public var teamIDs: Set<UUID> { Set(tips.keys) }

    /// Topological ordering counts known edges separately from missing parents.
    /// This rejects cycles even in branches that are still waiting for a parent.
    public mutating func insert(_ incoming: [TeamVersion]) throws {
        var combined = versions
        for version in incoming {
            guard version.schema == 1 else { throw LibraryError.unsupported }
            if let team = version.team {
                guard team.validForStorage, team.id == version.teamID, version.operation != .deleted else {
                    throw LibraryError.invalidRecord
                }
            } else if version.operation != .deleted || version.parents.isEmpty {
                throw LibraryError.invalidRecord
            }
            if let previous = combined[version.id], previous != version { throw LibraryError.collision }
            combined[version.id] = version
        }
        guard combined.count > versions.count else { return }
        var children: [UUID: [UUID]] = [:]
        var waiting: [UUID: Int] = [:]
        var incomplete: Set<UUID> = []
        for version in combined.values {
            waiting[version.id] = 0
            for parent in version.parents {
                guard let value = combined[parent] else { incomplete.insert(version.id); continue }
                guard value.teamID == version.teamID else { throw LibraryError.invalidRecord }
                waiting[version.id, default: 0] += 1
                children[parent, default: []].append(version.id)
            }
        }
        var queue = waiting.compactMap { $0.value == 0 ? $0.key : nil }
        var heads: [UUID: Set<UUID>] = [:]
        while let id = queue.popLast(), let version = combined[id] {
            waiting[id] = nil
            if !incomplete.contains(id) {
                heads[version.teamID, default: []].subtract(version.parents)
                heads[version.teamID, default: []].insert(id)
            }
            for child in children[id] ?? [] {
                if incomplete.contains(id) { incomplete.insert(child) }
                waiting[child, default: 0] -= 1
                if waiting[child] == 0 { queue.append(child) }
            }
        }
        guard waiting.isEmpty else { throw LibraryError.invalidRecord }
        pending = incomplete
        versions = combined
        tips = heads
    }
}
