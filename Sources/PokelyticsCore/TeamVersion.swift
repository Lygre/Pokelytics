import Foundation

public extension Team {
    func hasSameContent(as other: Team) -> Bool {
        var copy = self
        copy.editRevision = other.editRevision
        return copy == other
    }

    func independentCopy(name: String? = nil) -> Team {
        Team(name: name ?? self.name, formatID: formatID, catalogRevision: catalogRevision,
             editRevision: editRevision + 1,
             members: members.map { Member(set: $0.set, locked: $0.locked) })
    }

    // Incomplete sets are allowed. Duplicate row identities break SwiftUI selection.
    var validForStorage: Bool {
        members.count <= 6 && Set(members.map(\.id)).count == members.count
            && editRevision >= 0 && editRevision < Int.max - 1
    }
}

public struct TeamVersion: Identifiable, Equatable, Codable, Sendable {
    public enum Operation: String, Codable, Sendable {
        case imported, saved, renamed, restored, copied, deleted, resolved
    }

    public let schema: Int
    public let id: UUID
    public let teamID: UUID
    public let parents: Set<UUID>
    public let operation: Operation
    public let date: Date
    public let team: Team?

    public init(id: UUID = UUID(), team: Team, parents: Set<UUID> = [],
                operation: Operation = .saved, date: Date = Date()) {
        self.schema = 1
        self.id = id
        self.teamID = team.id
        self.parents = parents
        self.operation = operation
        self.date = date
        self.team = team
    }

    public init(id: UUID = UUID(), deleting teamID: UUID, parents: Set<UUID>, date: Date = Date()) {
        self.schema = 1
        self.id = id
        self.teamID = teamID
        self.parents = parents
        self.operation = .deleted
        self.date = date
        self.team = nil
    }
}
