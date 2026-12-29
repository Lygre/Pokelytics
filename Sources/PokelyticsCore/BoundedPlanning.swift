import Foundation

private struct PartialCore {
    let generated: [PlanSource]
    let counts: PlanCounts
    let key: String
    let vector: [Double]
    let providers: UInt64
    let score: Int

    init(_ additions: [PlanSource], counts: PlanCounts, basis: PlanScoreBasis, context: PlanContext) {
        generated = additions
        self.counts = counts
        key = additions.map(\.key).sorted().joined(separator: "|")
        // Never prune on a selected axis, pin, user weight or learned profile.
        let measured = counts.measurement(context, basis: basis)
        vector = [PlanAxis.defense, .coverage, .roles, .speed].compactMap { axis in
            measured.evidence[axis].map { Double($0) / axis.scale(pinCount: 0) }
        }
        score = measured.points
        var mask = UInt64(counts.confirmed.moves)
        if context.goals.completion.differentProviders && counts.confirmed.split { mask |= 1 << 2 }
        for (i, role) in UtilityRole.allCases.enumerated()
            where context.goals.completion.requiredRoles.contains(role) && counts.confirmed.roles.contains(role) {
            mask |= 1 << (3 + i)
        }
        for (i, type) in PokeType.allCases.enumerated()
            where context.goals.completion.keepCoverage.contains(type) && counts.confirmed.coverage.contains(type) {
            mask |= 1 << (8 + i)
        }
        if let goal = context.goals.fastSpecial {
            mask |= UInt64(min(counts.fastSpecial, goal.count)) << 26
        }
        providers = mask
    }

    func accepts(_ next: PlanSource) -> Bool {
        !generated.contains { other in
            if next.number == other.number { return true }
            guard let name = next.record.set.nickname, !name.isEmpty else { return false }
            return name == other.record.set.nickname
        }
    }

    /// Stable simplification of the beam. Each lane first nominates the best
    /// partial score for each distinct progress pattern. Round-robin between
    /// required teammates, objectives and provider masks while capacity lasts.
    /// Fill unused slots by farthest-first distance with Standard tie breaks.
    static func retain(_ cores: [Self], width: Int) throws -> [Self] {
        let ranked = try cores.sorted { a, b in
            try Task.checkCancellation()
            return a.score == b.score ? a.key < b.key : a.score > b.score
        }
        guard ranked.count > width else { return ranked }
        var required = [UInt64: Int](), providers = [UInt64: Int]()
        let dimensions = ranked.map(\.vector.count).min() ?? 0
        var best = Array(repeating: 0, count: dimensions)
        for (i, core) in ranked.enumerated() {
            try Task.checkCancellation()
            if core.counts.matches != 0, required[core.counts.matches] == nil { required[core.counts.matches] = i }
            if providers[core.providers] == nil { providers[core.providers] = i }
            for d in best.indices where core.vector[d] > ranked[best[d]].vector[d] { best[d] = i }
        }
        func lane(_ entries: [UInt64: Int]) -> [Int] {
            entries.sorted {
                let a = $0.key.nonzeroBitCount, b = $1.key.nonzeroBitCount
                return a == b ? $0.value < $1.value : a > b
            }.map(\.value)
        }
        let lanes = [lane(required), best, lane(providers)]
        var chosen = [Int](), selected = Set<Int>()
        for position in 0..<(lanes.map(\.count).max() ?? 0) {
            for lane in lanes where lane.indices.contains(position) {
                let index = lane[position]
                if selected.insert(index).inserted { chosen.append(index) }
                if chosen.count == width { return chosen.map { ranked[$0] } }
            }
        }
        var distances = Array(repeating: Double.infinity, count: ranked.count), processed = 0
        while chosen.count < width {
            var next: Int?, distance = -Double.infinity
            for (i, core) in ranked.enumerated() where !selected.contains(i) {
                try Task.checkCancellation()
                for candidate in chosen.dropFirst(processed) {
                    var squared = 0.0
                    for d in 0..<dimensions {
                        let delta = core.vector[d] - ranked[candidate].vector[d]
                        squared += delta * delta
                    }
                    distances[i] = min(distances[i], squared)
                }
                if distances[i] > distance { distance = distances[i]; next = i }
            }
            guard let next else { break }
            processed = chosen.count
            chosen.append(next)
            selected.insert(next)
        }
        return chosen.map { ranked[$0] }
    }
}

extension AdaptiveEngine {
    /// Extend a fixed prefix to four with a bounded, deterministic beam. For
    /// each retained core, stream *all* legal tails from the exact enumerator.
    /// The first-result callback is for timing or progress only. A cancelled
    /// call never returns a partial pool.
    public static func bounded(_ request: CompletionRequest, goals: AdaptiveGoals, pins: [ThreatTarget] = [],
                               catalog: Catalog, index: RecommendationIndex? = nil, width: Int = 12,
                               onFirst: (@Sendable (PlanRow) -> Void)? = nil) async throws -> AdaptivePool {
        try Task.checkCancellation()
        let team = request.team, options = request.constraints
        guard options == goals.completion, index == nil || index?.revision == catalog.revision,
              request.anchor?.matches(team, catalog: catalog) != false else { throw RecommendationFailure.stale }
        guard (1...64).contains(width) else { throw PlanError.invalidGoal("Choose a search width from 1 to 64.") }
        let comparison = RecommendationEngine.Comparison(request.seed, catalog: catalog)
        let readiness = comparison.readiness
        let context = try PlanContext(goals, pins: pins, tier: readiness.evidence, catalog: catalog,
                                      savedTeams: request.savedTeams)
        let original = PlanCounts(context.original(team))
        let ids = (0..<max(0, 4 - team.members.count)).map { _ in UUID() } + [request.fifthID, request.sixthID]
        var pool = AdaptivePool(sourceRequestID: request.id, team: team, context: context, original: original, readiness: readiness) { row, live in
            try request.revalidate(row, ids: ids, readiness: readiness, catalog: live)
        }
        pool.bounds = PlanBounds(width: width, examined: 0, skipped: 0, cores: 0)
        // No redundancy claim follows from the retained subset alone.
        pool.redundantCaps.removeAll()
        guard (1...3).contains(team.members.count) else {
            pool.message = "Choose one to three teammates before planning the remaining slots."
            return pool
        }
        guard readiness.canEvaluate(.add) else {
            pool.message = readiness.diagnostics(for: comparison.baseline)
            return pool
        }
        pool.message = "No plan found within this search. Try a wider search or pin a partner."
        let compiled = try CompletionPool(request, comparison: comparison, index: index ?? RecommendationIndex(catalog: catalog),
                                          catalog: catalog)
        let preliminary = try CompletionGoals(constraints: options, team: team, comparison: comparison, catalog: catalog)
        let candidates = try compiled.candidates(for: preliminary, catalog: catalog)
        var sources = [String: PlanSource](), prefixChoices = [PlanSource]()
        var attainable = original.matches
        let reserve = options.fifth != CompletionSlot() || options.sixth != CompletionSlot()
        var fifths = [PlanSource](), sixths = [PlanSource]()
        for candidate in candidates {
            try Task.checkCancellation()
            for (position, item) in candidate.sources.enumerated() {
                let record = item.record
                guard position == 0 || record.id == options.fifth.pinnedSet || record.id == options.sixth.pinnedSet else { continue }
                let source = context.source(record, features: item.features, key: candidate.key)
                sources[record.id] = source
                attainable |= source.matches
                if position == 0 { prefixChoices.append(source) }
            }
            if reserve {
                let a = candidate.build(for: options.fifth).source
                let b = candidate.build(for: options.sixth).source
                if options.fifth.accepts(a), let source = sources[a.record.id] { fifths.append(source) }
                if options.sixth.accepts(b), let source = sources[b.record.id] { sixths.append(source) }
            }
        }
        guard attainable == context.requiredMask else {
            pool.message = "A required teammate is unavailable in this collection with these exclusions."
            return pool
        }
        var reserved = Set<Int>()
        for pin in [options.fifth.pinnedSet, options.sixth.pinnedSet].compactMap({ $0 }) {
            guard let build = sources[pin], reserved.insert(build.number).inserted else {
                pool.message = "The pinned slots need two available builds of different species."
                return pool
            }
        }
        prefixChoices.removeAll { reserved.contains($0.number) }

        // Slot requirements are reserved for the tail. Reject a partial core
        // only when it would consume the last legal assignment. An anywhere
        // requirement can otherwise pull the only sixth-slot provider forward.
        func keepsAssignment(_ core: PartialCore) throws -> Bool {
            guard reserve else { return true }
            for a in fifths where core.accepts(a) {
                try Task.checkCancellation()
                for b in sixths where a.number != b.number && core.accepts(b) {
                    let name = a.record.set.nickname
                    if name == nil || name == "" || name != b.record.set.nickname { return true }
                }
            }
            return false
        }
        let partial = PlanScoreBasis(original, profile: .init(), tier: context.tier)
        let standard = PlanScoreBasis(original, profile: options.profile, tier: context.tier)
        var beam = [PartialCore([], counts: original, basis: partial, context: context)]
        var examined = 0, skipped = 0
        for _ in team.members.count..<4 {
            var next = [PartialCore](), seen = Set<String>()
            for parent in beam {
                for candidate in prefixChoices {
                    try Task.checkCancellation()
                    guard parent.accepts(candidate) else { continue }
                    var counts = parent.counts
                    counts.add(candidate)
                    // A weakness count can only increase as we add members.
                    // Move, provider and Speed conditions wait until the end.
                    guard counts.exceeds(goals.weaknessCaps).isEmpty else { continue }
                    let child = PartialCore(parent.generated + [candidate], counts: counts, basis: partial, context: context)
                    if seen.insert(child.key).inserted, try keepsAssignment(child) { next.append(child) }
                }
            }
            examined += next.count
            beam = try PartialCore.retain(next, width: width)
            skipped += next.count - beam.count
        }

        var seen = Set<String>()
        var rejected = [String: Int]()
        for core in beam {
            try Task.checkCancellation()
            var four = team
            for (i, source) in core.generated.enumerated() { four.members.append(Member(id: ids[i], set: source.record.set)) }
            let seed = RecommendationRequest(team: four, options: .init(mode: .add))
            let current = RecommendationEngine.Comparison(seed, catalog: catalog)
            guard current.readiness.canEvaluate(.add) else { skipped += 1; continue }
            let exact = try CompletionGoals(constraints: options, team: four, comparison: current,
                                            catalog: catalog, reusing: preliminary)
            let tail = try candidates.filter { candidate in
                try Task.checkCancellation()
                guard let first = candidate.sources.first, let source = sources[first.record.id] else { return false }
                return core.accepts(source)
            }
            let totals = try CompletionEngine.enumerate(tail, goals: exact, pair: true) { first, second, _ in
                guard let first, let a = sources[first.source.record.id], let b = sources[second.source.record.id] else { return }
                var counts = core.counts
                counts.add(a)
                counts.add(b)
                guard counts.meetsRequirements(context), counts.exceeds(goals.weaknessCaps).isEmpty else { return }
                var free = core.generated.map(\.key)
                var slots = ""
                if options.fifth == CompletionSlot() { free.append(a.key) } else { slots += "|5=" + a.key }
                if options.sixth == CompletionSlot() { free.append(b.key) } else { slots += "|6=" + b.key }
                let key = free.sorted().joined(separator: "|") + slots
                guard seen.insert(key).inserted else { return }
                let measured = counts.measurement(context, basis: standard)
                pool.append(core.generated + [a, b], key: key, evidence: measured.evidence,
                            points: measured.points, index: pool.rows.count)
                if pool.rows.count == 1, let row = pool.rows.first { onFirst?(row) }
            }
            examined += totals.evaluated
            if !preliminary.matchups.isEmpty { rejected.merge(totals.rejected, uniquingKeysWith: +) }
        }
        pool.bounds = PlanBounds(width: width, examined: examined, skipped: skipped, cores: beam.count)
        if !pool.rows.isEmpty { pool.message = nil }
        else { pool.message = preliminary.matchups.diagnose(pool.message ?? "", rejected: rejected) }
        var compared = 0
        try pool.rows.sort {
            compared += 1
            if compared.isMultiple(of: 128) { try Task.checkCancellation() }
            return $0.quarterPoints == $1.quarterPoints ? $0.key < $1.key : $0.quarterPoints > $1.quarterPoints
        }
        try Task.checkCancellation()
        return pool
    }
}

private extension CompletionRequest {
    /// Resolve the chosen records only, against the frozen saved pool and the
    /// live catalog. Preserve every original field and every incoming UUID on
    /// retry. A successful application is always one edit.
    func revalidate(_ row: PlanRow, ids: [UUID], readiness: RecommendationReadiness, catalog: Catalog) throws -> Team {
        let live = RecommendationEngine.Comparison(seed, catalog: catalog)
        guard live.readiness == readiness, readiness.canEvaluate(.add), ids.count == row.sources.count,
              anchor?.matches(team, catalog: catalog) != false else { throw RecommendationFailure.stale }
        var result = team
        for (id, source) in zip(ids, row.sources) {
            let record = source.record
            let saved = record.id.hasPrefix("saved/")
            let resolved: CatalogSet?
            if saved {
                let parts = record.id.split(separator: "/")
                guard parts.count == 3, let owner = savedTeams.first(where: { $0.id.uuidString == parts[1] }),
                      let member = owner.members.first(where: { $0.id.uuidString == parts[2] }),
                      let proof = catalog.sets.first(where: { $0.id == source.key && $0.validated }) else {
                    throw RecommendationFailure.noLongerEligible
                }
                resolved = RecommendationEngine.savedCandidate(member, team: owner, catalog: catalog,
                    proven: [RecommendationEngine.validationKey(proof.set, catalog: catalog)])
            } else {
                resolved = catalog.sets.first { $0.id == record.id }
            }
            let candidate = CompiledCandidate(record, catalog: catalog)
            guard resolved == record, record.validated, candidate.features.missing.isEmpty,
                  constraints.scope == .all || constraints.scope == (saved ? .saved : .catalog),
                  !constraints.excludedSets.contains(record.id),
                  !constraints.excludedSpecies.contains(where: { catalog.resolve($0) == candidate.speciesID }),
                  result.members.count != 4 || constraints.fifth.accepts(candidate),
                  result.members.count != 5 || constraints.sixth.accepts(candidate) else {
                throw RecommendationFailure.noLongerEligible
            }
            result.members.append(Member(id: id, set: record.set))
        }
        guard result.members.count == 6 else { throw RecommendationFailure.noLongerEligible }
        let incoming = Set(ids)
        for issue in TeamValidator.issues(result, catalog: catalog) where issue.severity != .warning {
            guard readiness.permits(issue, incomingIDs: incoming) else { throw RecommendationFailure.noLongerEligible }
        }
        let score = TeamScorer.compare(before: live.baseline, after: TeamAnalyzer.analyze(result, catalog: catalog),
                                       profile: constraints.profile, evidence: readiness.evidence)
        guard score.quarterPoints == row.quarterPoints else { throw RecommendationFailure.noLongerEligible }
        result.editRevision += 1
        return result
    }
}
