import Foundation

extension AdaptiveGoals {
    struct Change {
        let title, id: String
        let goals: AdaptiveGoals
    }

    /// Independent of any original slot, outgoing pin, search term or source
    /// filter. Singles can replay these against their already validated pool.
    func relaxations(catalog: Catalog, extrasOnly: Bool = false) -> [Change] {
        var proposals = [Change]()
        func consider(_ title: String, id: String? = nil, edit: (inout AdaptiveGoals) -> Void) {
            var revised = self
            edit(&revised)
            proposals.append(Change(title: title, id: id ?? title, goals: revised))
        }
        for type in PokeType.allCases where weaknessCaps[type] != nil {
            consider("Remove the \(type.rawValue.capitalized) weakness cap") { $0.weaknessCaps[type] = nil }
        }
        for id in requiredBuilds.sorted() {
            let label = catalog.sets.first(where: { $0.id == id }).map { build in
                let form = catalog.effectiveSpecies(for: build.set)?.name ?? build.set.species
                return form + " · " + build.purpose
            } ?? id
            consider("Stop requiring \(label)", id: "require-build-" + id) { $0.requiredBuilds.remove(id) }
        }
        for id in requiredSpecies.sorted() {
            let name = catalog.species[catalog.resolve(id)]?.name ?? id
            consider("Stop requiring \(name)", id: "require-form-" + id) { $0.requiredSpecies.remove(id) }
        }
        if fastSpecial != nil {
            consider("Remove the fast special attacker requirement") { $0.fastSpecial = nil }
        }
        guard !extrasOnly else { return proposals }
        if completion.differentProviders {
            consider("Allow one teammate to provide both moves") { $0.completion.differentProviders = false }
        }
        for (i, move) in completion.moves.enumerated() {
            let suffix = completion.differentProviders ? " and the separate-teammate condition" : ""
            consider("Drop the \(catalog.moves[catalog.resolve(move)]?.name ?? move) requirement" + suffix) {
                $0.completion.moves.remove(at: i)
                $0.completion.differentProviders = false
            }
        }
        for type in PokeType.allCases where completion.keepCoverage.contains(type) {
            consider("Allow missing coverage against \(type.rawValue.capitalized)") { $0.completion.keepCoverage.remove(type) }
        }
        for role in UtilityRole.allCases where completion.requiredRoles.contains(role) {
            consider("Drop the \(role.label.lowercased()) requirement") { $0.completion.requiredRoles.remove(role) }
        }
        return proposals
    }

    func repairs(for report: CompletionReport) throws -> [AdaptiveRepair] {
        let request = report.request, catalog = report.catalog
        var changes = relaxations(catalog: catalog, extrasOnly: true)
        guard !changes.isEmpty else {
            // With no additional conditions the original solver already
            // verified each repair. It remains the single source of truth.
            return report.repairs.map { repair in
                AdaptiveRepair(id: repair.id, title: repair.title, count: repair.count,
                               speciesCount: repair.speciesCount, goals: .init(completion: repair.constraints))
            }
        }
        guard report.readiness.canEvaluate(.add), [4, 5].contains(request.team.members.count),
              request.anchor?.matches(request.team, catalog: catalog) != false else { return [] }
        try request.eachRelaxation(catalog: catalog) { title, id, completion in
            var candidate = self
            candidate.completion = completion
            changes.append(Change(title: title, id: id, goals: candidate))
        }
        let pool = try CompletionPool(request, comparison: report.comparison, index: RecommendationIndex(catalog: catalog),
                                      catalog: catalog)
        let starting = try CompletionGoals(constraints: request.constraints, team: request.team,
                                            comparison: report.comparison, catalog: catalog)
        var offered = [AdaptiveRepair]()
        for change in changes {
            try Task.checkCancellation()
            let context = try PlanContext(change.goals, pins: [], tier: report.readiness.evidence,
                                          catalog: catalog, savedTeams: request.savedTeams)
            let original = PlanCounts(context.original(request.team))
            let goals = try CompletionGoals(constraints: change.goals.completion, team: request.team,
                                            comparison: report.comparison, catalog: catalog, reusing: starting)
            let candidates = try pool.candidates(for: goals, catalog: catalog)
            var sources = [String: PlanSource](), species = Set<SpeciesPair>(), count = 0
            func resolve(_ build: CompletionBuild) -> PlanSource {
                let record = build.source.record
                if let hit = sources[record.id] { return hit }
                let source = context.source(record, features: build.source.features, key: build.candidate.key)
                sources[record.id] = source
                return source
            }
            _ = try CompletionEngine.enumerate(candidates, goals: goals, pair: request.team.members.count == 4) { a, b, _ in
                var final = original
                if let a { final.add(resolve(a)) }
                final.add(resolve(b))
                guard final.meetsRequirements(context), final.exceeds(change.goals.weaknessCaps).isEmpty else { return }
                count += 1
                species.insert(SpeciesPair(a?.candidate.number, b.candidate.number))
            }
            if count > 0 {
                offered.append(AdaptiveRepair(id: change.id, title: change.title, count: count,
                                              speciesCount: species.count, goals: change.goals))
            }
        }
        return offered.sorted { $0.count == $1.count ? $0.id < $1.id : $0.count > $1.count }
    }
}
