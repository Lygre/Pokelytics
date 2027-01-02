import Foundation

public enum DeepEditSearch {
    public static func run(_ request: EditRequest, catalog: Catalog, budget: SearchBudget = .init(),
                           progress: @Sendable (SearchProgress) -> Void = { _ in }) async throws -> EditReport {
        var search = try EditEvaluation(request, catalog: catalog)
        if search.alreadyMeetsGoal { return try search.finish(limits: "No changes needed.") }
        let within = budget.states - min(10_000, budget.states / 5 * 2)
        var lists = [[EditOption]]()
        var atomic = Set<MemberEdit>()
        var quickPairs = Set<MemberEdit>()
        for (index, member) in search.unlocked.enumerated() {
            try Task.checkCancellation()
            search.progress.phase = "Combining fields for \(search.before.base.names[member.id] ?? member.set.species)"
            progress(search.progress)
            let singles = try search.options(for: member)
            atomic.formUnion(singles.map(\.edit))
            // Deep has a wider shortlist. Only exclude pairs actually examined by Quick.
            var quick = search
            quickPairs.formUnion(quick.shortlist(singles, limit: 12).map(\.edit))
            // Divide the remaining within-member allowance fairly. Unused capacity rolls forward.
            let allocation = (within - search.progress.composed) / (search.unlocked.count - index)
            let builds = try compose(member, from: singles, search: &search, budget: budget,
                                     limit: search.progress.composed + allocation, progress: progress)
            let alternatives = search.shortlist(builds, limit: budget.perMember)
            search.progress.shortlisted += alternatives.count
            lists.append(alternatives)
        }
        search.progress.phase = "Combining teammates"
        var beam = [Path(options: [], shortfall: 0, gap: 0, cost: 0, losses: 0, key: "")]
        for (index, list) in lists.enumerated() {
            var next = [Path]()
            outer: for path in beam {
                for option in [nil] + list.map(Optional.some) {
                    try Task.checkCancellation()
                    guard search.progress.composed < budget.states else {
                        search.progress.pruned += 1
                        break outer
                    }
                    search.progress.composed += 1
                    if search.progress.composed.isMultiple(of: 128) { progress(search.progress) }
                    var options = path.options
                    if let option { options.append(option) }
                    search.progress.depth = max(search.progress.depth, options.count)
                    // An unchanged suffix is a complete roster too. Evaluate it immediately
                    // so exhausting the budget cannot discard an already found solution.
                    let newToDeep = options.count > 2 || options.contains { choice in
                        !(options.count == 1 ? atomic : quickPairs).contains(choice.edit)
                    }
                    if option != nil && newToDeep {
                        try search.consider(options)
                    }
                    guard index + 1 < lists.count else { continue }
                    let values = search.counts(options)
                    let shortfall = request.constraints.enumerated().reduce(0) {
                        $0 + $1.element.gap(values[$1.offset + 1])
                    }
                    next.append(Path(options: options, shortfall: shortfall, gap: request.goal.gap(values[0]),
                                     cost: path.cost + (option?.edit.fields.count ?? 0),
                                     losses: path.losses + (option?.rank.lost ?? 0),
                                     key: path.key + (option?.edit.key ?? "")))
                }
            }
            // Preserve a route for each distinct set of unmet requirements. Never
            // enforce them on a prefix: a later teammate may repair a broken role.
            next.sort()
            var seen = Set<ProgressPattern>()
            var leaders = [Path](), others = [Path]()
            for path in next {
                let pattern = ProgressPattern(counts: search.counts(path.options), missing: search.unmet(path.options))
                if seen.insert(pattern).inserted { leaders.append(path) }
                else { others.append(path) }
            }
            beam = Array((leaders + others).prefix(budget.beam))
            search.progress.pruned += next.count - beam.count
            if beam.isEmpty { break }
        }
        try Task.checkCancellation()
        progress(search.progress)
        return try search.finish(limits: budget.description)
    }

    private struct ProgressPattern: Hashable {
        let counts: [Int]
        let missing: Set<UUID>
    }

    private struct Path: Comparable {
        let options: [EditOption]
        let shortfall, gap, cost, losses: Int
        let key: String
        static func == (lhs: Path, rhs: Path) -> Bool { lhs.key == rhs.key }
        static func < (lhs: Path, rhs: Path) -> Bool {
            (lhs.shortfall + lhs.gap, lhs.shortfall, lhs.losses, lhs.cost, lhs.key) <
                (rhs.shortfall + rhs.gap, rhs.shortfall, rhs.losses, rhs.cost, rhs.key)
        }
    }

    private static func compose(_ member: Member, from singles: [EditOption], search: inout EditEvaluation,
                                budget: SearchBudget, limit: Int,
                                progress: @Sendable (SearchProgress) -> Void) throws -> [EditOption] {
        let trickRoom = search.request.context.scenario.trickRoom
        let speedGoal = search.request.needsSpeedAlternatives
        let grouped = Dictionary(grouping: singles.filter { $0.edit.fields.count == 1 }) { $0.edit.fields.first! }
        var choices = [EditOption]()
        for field in grouped.keys.sorted(by: { $0.index < $1.index }) {
            guard let bucket = grouped[field] else { continue }
            if speedGoal && (field == .nature || field == .evs || field == .item) {
                let fastest = bucket.sorted {
                    let a = $0.speed.map { SpeedAnalyzer.actionSpeed($0, trickRoom: trickRoom) } ?? -1
                    let b = $1.speed.map { SpeedAnalyzer.actionSpeed($0, trickRoom: trickRoom) } ?? -1
                    if a != b { return a > b }
                    return $0.rank < $1.rank
                }
                choices += fastest.prefix(budget.perField)
                search.progress.pruned += max(0, fastest.count - budget.perField)
            } else {
                choices += search.shortlist(bucket, limit: budget.perField)
            }
        }
        guard budget.fields >= 2 else { return singles }
        // Visit nature + training before expensive move products, even if
        // neither edit currently beats the benchmark by itself.
        var frontier = choices.sorted { a, b in
            let priorityA = speedGoal && a.edit.fields.contains(.nature)
            let priorityB = speedGoal && b.edit.fields.contains(.nature)
            return priorityA != priorityB ? priorityA : a.rank < b.rank
        }
        var builds = singles
        var seen = Set(singles.map(\.edit.proposed))
        for _ in 2...budget.fields {
            var next: [EditOption] = []
            for partial in frontier {
                let last = partial.edit.fields.map(\.index).max() ?? -1
                for choice in choices {
                    guard let field = choice.edit.fields.first, field.index > last else { continue }
                    try Task.checkCancellation()
                    guard search.progress.composed < limit else {
                        search.progress.pruned += 1
                        return builds + next
                    }
                    search.progress.composed += 1
                    if search.progress.composed.isMultiple(of: 128) { progress(search.progress) }
                    var combined = partial.edit.proposed
                    field.project(choice.edit.proposed, onto: &combined)
                    guard seen.insert(combined).inserted,
                          let edit = MemberEdit(member: member, proposed: combined, catalog: search.catalog),
                          search.request.permits(edit, catalog: search.catalog),
                          TeamValidator.issues(Team(members: [Member(id: member.id, set: combined)]),
                                               catalog: search.catalog).allSatisfy({ $0.severity == .warning }) else { continue }
                    search.progress.generated += 1
                    next.append(search.option(edit))
                }
            }
            builds += next
            frontier = search.shortlist(next, limit: budget.perMember)
            if frontier.isEmpty { break }
        }
        return builds
    }
}
