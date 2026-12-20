import Foundation

public enum DeepEditSearch {
    public static func run(_ request: EditRequest, catalog: Catalog, budget: SearchBudget = .init(),
                           progress: @Sendable (SearchProgress) -> Void = { _ in }) async throws -> EditReport {
        try search(request, catalog: catalog, budget: budget, shortlists: nil, observe: nil, progress: progress)
    }

    package static func search(_ request: EditRequest, catalog: Catalog, budget: SearchBudget,
                               shortlists: EditShortlists?, observe: ((EditTraceEvent) -> Void)?,
                               progress: @Sendable (SearchProgress) -> Void = { _ in }) throws -> EditReport {
        var search = try EditEvaluation(request, catalog: catalog, observe: observe)
        if request.goal.gap(search.initial[0]) == 0 { return try search.finish(limits: "No changes needed.") }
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
            let pairs = quick.shortlist(singles, limit: 12)
            quickPairs.formUnion(pairs.map(\.edit))
            observe?(.quickPairs(member.id, keys: pairs.map(\.edit.key)))
            // Divide the remaining within-member allowance fairly. Unused capacity rolls forward.
            let allocation = (within - search.progress.composed) / (search.unlocked.count - index)
            observe?(.allocation(member.id, attempts: allocation))
            let builds = try compose(member, from: singles, search: &search, budget: budget,
                                     shortlists: shortlists, limit: search.progress.composed + allocation, progress: progress)
            let alternatives = search.shortlist(builds, limit: shortlists?.final ?? budget.perMember,
                                                selecting: shortlists?.selectFinal)
            observe?(.finalList(member.id, keys: alternatives.map(\.edit.key)))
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
                        observe?(.globalLimit(depth: index + 1))
                        search.progress.pruned += 1
                        break outer
                    }
                    search.progress.composed += 1
                    if search.progress.composed.isMultiple(of: 128) { progress(search.progress) }
                    var options = path.options
                    if let option { options.append(option) }
                    observe?(.cross(depth: index + 1, key: options.map(\.edit.key).sorted().joined(separator: ";"),
                                    unchanged: option == nil))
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
            var seen = Set<[Int]>()
            var leaders = [Path](), others = [Path]()
            for path in next {
                if seen.insert(search.counts(path.options)).inserted { leaders.append(path) }
                else { others.append(path) }
            }
            beam = Array((leaders + others).prefix(budget.beam))
            observe?(.beam(depth: index + 1, leaders: leaders.count, dropped: next.count - beam.count,
                           kept: beam.map { $0.options.map(\.edit.key).sorted().joined(separator: ";") }))
            search.progress.pruned += next.count - beam.count
            if beam.isEmpty { break }
        }
        try Task.checkCancellation()
        progress(search.progress)
        return try search.finish(limits: budget.description)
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
                                budget: SearchBudget, shortlists: EditShortlists?, limit: Int,
                                progress: @Sendable (SearchProgress) -> Void) throws -> [EditOption] {
        let reverse = search.request.context.scenario.trickRoom
        let speedGoal = search.request.objectives.contains { if case .speed = $0.metric { true } else { false } }
        let grouped = Dictionary(grouping: singles.filter { $0.edit.fields.count == 1 }) { $0.edit.fields.first! }
        var choices = [EditOption]()
        for field in grouped.keys.sorted(by: { $0.index < $1.index }) {
            guard let bucket = grouped[field] else { continue }
            let start = choices.count
            if speedGoal && (field == .nature || field == .evs || field == .item) {
                let fastest = bucket.sorted {
                    if $0.speed != $1.speed {
                        let a = $0.speed ?? (reverse ? Int.max : 0), b = $1.speed ?? (reverse ? Int.max : 0)
                        return reverse ? a < b : a > b
                    }
                    return $0.rank < $1.rank
                }
                choices += fastest.prefix(budget.perField)
                search.progress.pruned += max(0, fastest.count - budget.perField)
            } else {
                choices += search.shortlist(bucket, limit: budget.perField)
            }
            search.observe?(.field(member.id, index: field.index, input: bucket.count,
                                   kept: choices[start...].map(\.edit.key)))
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
        for depth in 2...budget.fields {
            var next: [EditOption] = []
            for partial in frontier {
                let last = partial.edit.fields.map(\.index).max() ?? -1
                for choice in choices {
                    guard let field = choice.edit.fields.first, field.index > last else { continue }
                    try Task.checkCancellation()
                    guard search.progress.composed < limit else {
                        search.observe?(.localLimit(member.id, depth: depth))
                        search.progress.pruned += 1
                        return builds + next
                    }
                    search.progress.composed += 1
                    if search.progress.composed.isMultiple(of: 128) { progress(search.progress) }
                    var combined = partial.edit.proposed
                    field.project(choice.edit.proposed, onto: &combined)
                    let duplicate = !seen.insert(combined).inserted
                    guard !duplicate, let edit = MemberEdit(member: member, proposed: combined, catalog: search.catalog),
                          search.request.permits(edit, catalog: search.catalog),
                          TeamValidator.issues(Team(members: [Member(id: member.id, set: combined)]),
                                               catalog: search.catalog).allSatisfy({ $0.severity == .warning }) else {
                        // Disambiguate an attempted bundle collision from a local
                        // limit at the very same depth. Only observers need the key.
                        search.observe?(.within(member.id, depth: depth,
                            key: duplicate ? MemberEdit(member: member, proposed: combined, catalog: search.catalog)?.key : nil,
                            duplicate: duplicate, satisfying: false))
                        continue
                    }
                    search.progress.generated += 1
                    let option = search.option(edit)
                    next.append(option)
                    search.observe?(.within(member.id, depth: depth, key: edit.key,
                                            duplicate: false, satisfying: search.satisfies(option)))
                }
            }
            builds += next
            frontier = search.shortlist(next, limit: shortlists?.frontier ?? budget.perMember,
                                        selecting: depth < budget.fields ? shortlists?.selectFrontier : nil,
                                        choices: choices)
            search.observe?(.frontier(member.id, depth: depth, keys: frontier.map(\.edit.key)))
            if frontier.isEmpty { break }
        }
        return builds
    }
}
