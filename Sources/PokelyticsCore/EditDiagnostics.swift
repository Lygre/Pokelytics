import Foundation

/// Value-only snapshots for the SwiftPM benchmark. Observers never receive mutable
/// search state. Calls through the public entry points have no observer.
package enum EditTraceEvent {
    case atom(UUID, key: String, fields: Int, template: Bool, excluded: Bool, satisfying: Bool)
    case quickPairs(UUID, keys: [String])
    case examined(String)
    case accepted(gap: Int, members: Int, lost: Int, fields: Int, points: Int, key: String, evaluation: Int)
    case allocation(UUID, attempts: Int)
    case field(UUID, index: Int, input: Int, kept: [String])
    case within(UUID, depth: Int, key: String?, duplicate: Bool, satisfying: Bool)
    case localLimit(UUID, depth: Int)
    case frontier(UUID, depth: Int, keys: [String])
    case finalList(UUID, keys: [String])
    case cross(depth: Int, key: String, unchanged: Bool)
    case globalLimit(depth: Int)
    case beam(depth: Int, leaders: Int, dropped: Int, kept: [String])
}

/// Package-only shortlist adapter. A trial can nominate candidate IDs but
/// cannot modify any option, acceptance rule or search state.
package struct EditShortlists: Sendable {
    package struct Choice: Sendable {
        fileprivate let rank: EditRank
        package let fields: Set<EditField>
        package let speed: Int?
        package let satisfying: Bool
        package var key: String { rank.key }
        package func precedes(_ other: Self) -> Bool { rank < other.rank }
    }
    package typealias Select = @Sendable ([Choice], [String], Set<EditField>) -> [String]
    let frontier, final: Int?
    let selectFrontier, selectFinal: Select?

    package init(frontier: Int?, final: Int?, selectFrontier: Select?, selectFinal: Select?) {
        self.frontier = frontier
        self.final = final
        self.selectFrontier = selectFrontier
        self.selectFinal = selectFinal
    }
}

extension EditEvaluation {
    mutating func shortlist(_ pool: [EditOption], limit: Int, selecting: EditShortlists.Select?,
                            choices: [EditOption] = []) -> [EditOption] {
        let retained = shortlist(pool, limit: limit)
        guard let selecting, retained.count < pool.count else { return retained }
        let snapshots = pool.map {
            EditShortlists.Choice(rank: $0.rank, fields: $0.edit.fields, speed: $0.speed,
                                  satisfying: satisfies($0))
        }
        let ids = selecting(snapshots, retained.map(\.edit.key), Set(choices.flatMap(\.edit.fields)))
        guard ids.count == retained.count, Set(ids).count == ids.count else { return retained }
        let indices = Dictionary(pool.indices.map { (pool[$0].edit.key, $0) }, uniquingKeysWith: { i, _ in i })
        let selected = ids.compactMap { indices[$0] }
        guard indices.count == pool.count, selected.count == retained.count else { return retained }
        return selected.map { pool[$0] }
    }

    /// A diagnostic count of solo options meeting the objectives before the
    /// final member cut. Actual team acceptance still runs in consider().
    func satisfies(_ option: EditOption) -> Bool {
        guard option.speed != nil || request.context.scenario.speed[option.edit.memberID] == nil else { return false }
        return request.objectives.enumerated().allSatisfy { i, objective in
            objective.gap(initial[i] + option.counts[i]) == 0
        }
    }
}
