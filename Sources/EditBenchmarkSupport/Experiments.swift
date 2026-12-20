import PokelyticsCore

/// Only the benchmark can opt into these ablations. No public SearchBudget
/// member or default is changed. A nil width inherits the shipped member cap.
package struct EditExperiment: Codable, Hashable, Sendable {
    package let frontier, final: Int?
    package let satisfying, speed: Int

    package init(frontier: Int? = nil, final: Int? = nil, satisfying: Int = 0, speed: Int = 0) {
        self.frontier = frontier.map { max(1, $0) }
        self.final = final.map { max(1, $0) }
        self.satisfying = max(0, satisfying)
        self.speed = max(0, speed)
    }

    package init(from decoder: Decoder) throws {
        let input = try decoder.container(keyedBy: CodingKeys.self)
        frontier = try input.decodeIfPresent(Int.self, forKey: .frontier)
        final = try input.decodeIfPresent(Int.self, forKey: .final)
        satisfying = try input.decode(Int.self, forKey: .satisfying)
        speed = try input.decode(Int.self, forKey: .speed)
        guard (frontier ?? 1) >= 1, (final ?? 1) >= 1, satisfying >= 0, speed >= 0 else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "Invalid experiment width or quota"))
        }
    }

    private typealias Choice = EditShortlists.Choice

    /// Preserve the original shortlist size and the relative order of ordinary
    /// survivors. The override receives immutable observations and returns IDs.
    private func reserve(_ candidates: [Choice], count: Int, in shortlist: [String]) -> [String] {
        let reserved = candidates.prefix(min(count, shortlist.count)).map(\.key)
        let keys = Set(reserved)
        return reserved + shortlist.lazy.filter { !keys.contains($0) }.prefix(shortlist.count - keys.count)
    }

    private func finalList(_ pool: [Choice], _ shortlist: [String], _: Set<EditField>) -> [String] {
        let complete = pool.filter(\.satisfying).sorted { $0.precedes($1) }
        return reserve(complete, count: satisfying, in: shortlist)
    }

    private func nextFrontier(_ pool: [Choice], _ shortlist: [String], _ available: Set<EditField>,
                              reverse: Bool) -> [String] {
        // Prefer combinations that can still add a Speed-affecting field in
        // increasing index order. This can keep Scarf + nature for an EV extension.
        let training: Set<EditField> = [.item, .nature, .ability, .evs]
        guard let last = available.intersection(training).map(\.index).max() else { return shortlist }
        let promising = pool.filter { choice in
            choice.speed != nil && !choice.fields.isDisjoint(with: training)
                && choice.fields.allSatisfy { $0.index < last }
        }.sorted { a, b in
            if let x = a.speed, let y = b.speed, x != y { return reverse ? x < y : x > y }
            return a.precedes(b)
        }
        return reserve(promising, count: speed, in: shortlist)
    }

    func hooks(for request: EditRequest) -> EditShortlists? {
        guard self != Self() else { return nil }
        var selectFrontier: EditShortlists.Select?
        let goals = [request.goal] + request.constraints
        if speed > 0 && goals.contains(where: { if case .speed = $0.metric { true } else { false } }) {
            let reverse = request.context.scenario.trickRoom
            selectFrontier = { nextFrontier($0, $1, $2, reverse: reverse) }
        }
        return EditShortlists(frontier: frontier, final: final, selectFrontier: selectFrontier,
                              selectFinal: satisfying > 0 ? finalList : nil)
    }
}

extension DeepEditSearch {
    /// Timing runs share the same experimental selection path without an observer.
    package static func run(_ request: EditRequest, catalog: Catalog, budget: SearchBudget,
                            experiment: EditExperiment,
                            progress: @Sendable (SearchProgress) -> Void = { _ in }) async throws -> EditReport {
        try search(request, catalog: catalog, budget: budget, shortlists: experiment.hooks(for: request),
                   observe: nil, progress: progress)
    }
}
