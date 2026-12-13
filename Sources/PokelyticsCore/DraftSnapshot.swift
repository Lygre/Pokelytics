import Foundation

public struct DraftSnapshot: Identifiable, Codable, Equatable, Sendable {
    public struct ID: Hashable, Codable, Sendable {
        public let source: UUID
        public let session: UUID
        public var key: String { "\(source)-\(session)" }
        public init(source: UUID, session: UUID = UUID()) {
            self.source = source
            self.session = session
        }
    }

    public let schema: Int
    public let id: ID
    public let sequence: Int64
    public let device: String
    public let date: Date
    public let base: UUID?
    public let team: Team?

    public init(id: ID, sequence: Int64, device: String, date: Date = Date(), base: UUID?, team: Team?) {
        self.schema = 1
        self.id = id
        self.sequence = sequence
        self.device = device
        self.date = date
        self.base = base
        self.team = team
    }

    public func retired(by installation: UUID) throws -> Self {
        guard installation == id.source else { throw LibraryError.notOwner }
        guard team != nil, sequence < Int64.max else { throw LibraryError.invalidRecord }
        return Self(id: id, sequence: sequence + 1, device: device, base: base, team: nil)
    }
}

/// Tombstones remain in the ledger after the user-visible draft disappears.
/// Clocks are descriptive only. A retired session can never become active again.
public struct DraftLedger: Equatable, Sendable {
    public private(set) var records: [DraftSnapshot.ID: DraftSnapshot] = [:]
    public init() {}

    public mutating func receive(_ snapshot: DraftSnapshot) throws {
        guard snapshot.schema == 1 else { throw LibraryError.unsupported }
        guard snapshot.sequence > 0, snapshot.sequence < Int64.max,
              snapshot.team?.validForStorage != false else { throw LibraryError.invalidRecord }
        if let prior = records[snapshot.id] {
            if prior.sequence == snapshot.sequence {
                guard prior == snapshot else { throw LibraryError.collision }
                return
            }
            guard snapshot.sequence > prior.sequence else { return }
            if prior.team == nil && snapshot.team != nil { throw LibraryError.invalidRecord }
        }
        records[snapshot.id] = snapshot
    }
}
