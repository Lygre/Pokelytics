import Foundation

/// One checker per search, shared by the candidate and recovery passes.
/// Leave roster construction and evidence compilation off the unfiltered path.
struct RequiredMatchups: Sendable {
    private let check: MatchupRequirementCheck?
    private let names: [UUID: String]
    var isEmpty: Bool { check == nil }

    init(_ required: Set<UUID>, team: Team, catalog: Catalog) throws {
        guard !required.isEmpty else {
            check = nil
            names = [:]
            return
        }
        let tests = team.allMatchupTests.filter { required.contains($0.id) }
        guard tests.count == required.count else { throw EditError.stale }
        check = try MatchupRequirementCheck(team: team, required: required, catalog: catalog)
        names = Dictionary(uniqueKeysWithValues: tests.map { ($0.id, $0.name) })
    }

    func passes(_ sets: @autoclosure () -> [PokemonSet]) -> Bool {
        check?.passes(sets()) ?? true
    }

    func failures(_ sets: @autoclosure () -> [PokemonSet]) -> [UUID] {
        check?.failures(sets()) ?? []
    }

    func name(_ id: UUID) -> String { names[id] ?? "Unavailable test" }
    static func label(_ name: String) -> String { "Matchup test · " + name }

    func diagnose(_ message: String, rejected: [String: Int]) -> String {
        let failed = Set(names.values.filter { rejected[Self.label($0)] != nil })
        guard !failed.isEmpty else { return message }
        return message + "\nRequired tests that excluded candidates · " + failed.sorted().joined(separator: ", ")
    }
}
