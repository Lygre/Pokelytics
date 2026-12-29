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
             members: members.map { Member(set: $0.set, locked: $0.locked) },
             matchupTests: matchupTests.map { $0.independentCopy() },
             matchupSuites: matchupSuites.map { $0.independentCopy() })
    }

    // Incomplete sets are allowed. Duplicate row identities break SwiftUI selection.
    var validForStorage: Bool {
        let tests = allMatchupTests
        return members.count <= 6 && Set(members.map(\.id)).count == members.count
            && editRevision >= 0 && editRevision < Int.max - 1
            && Set(matchupSuites.map(\.id)).count == matchupSuites.count
            && Set(tests.map(\.id)).count == tests.count
            && matchupSuites.allSatisfy { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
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

/// Reusable definitions have their own immutable history. A team stores a
/// snapshot of an applied suite and never follows this history by reference.
public struct SuiteVersion: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public let suiteID: UUID
    public let parents: Set<UUID>
    public let date: Date
    public let suite: MatchupSuite?

    public init(id: UUID = UUID(), suite: MatchupSuite, parents: Set<UUID> = [], date: Date = Date()) {
        self.id = id
        self.suiteID = suite.id
        self.parents = parents
        self.date = date
        self.suite = suite
    }

    public init(id: UUID = UUID(), deleting suiteID: UUID, parents: Set<UUID>, date: Date = Date()) {
        self.id = id
        self.suiteID = suiteID
        self.parents = parents
        self.date = date
        self.suite = nil
    }
}
