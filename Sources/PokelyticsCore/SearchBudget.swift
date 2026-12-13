import Foundation

public struct SearchBudget: Sendable {
    public let states, perField, fields, perMember, beam: Int
    public init(states: Int = 25_000, perField: Int = 8, fields: Int = 3, perMember: Int = 24, beam: Int = 64) {
        self.states = max(0, states)
        self.perField = max(1, perField)
        self.fields = min(8, max(1, fields))
        self.perMember = max(1, perMember)
        self.beam = max(1, beam)
    }
    var description: String {
        "Up to \(fields) fields or a complete bundle, \(perField) values per field, \(perMember) builds per member, \(beam) rosters per stage and \(states) combinations."
    }
}
