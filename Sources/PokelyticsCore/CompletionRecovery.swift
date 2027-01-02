import Foundation

extension CompletionReport {
    /// Only a zero-result request pays for diagnostics. Recount every proposed
    /// relaxation with the other slot, exclusions, validation and goals intact.
    /// Counts include all qualifying builds, not just the featured cards.
    mutating func diagnose(pool: CompletionPool, goals: CompletionGoals, catalog: Catalog) throws {
        let original = request.constraints, team = request.team
        let pair = team.members.count == 4
        let pending = readiness.evidence.isProvisional
        for (scope, excluded) in pool.rejected where original.scope == .all || original.scope == scope {
            for (reason, count) in excluded { reasons["Excluded builds · " + reason, default: 0] += count }
        }
        var proposals: [CompletionRepair] = []
        try request.eachRelaxation(catalog: catalog) { title, id, changed in
            let revised = try CompletionGoals(constraints: changed, team: team, comparison: comparison,
                                              catalog: catalog, reusing: goals)
            let choices = try pool.candidates(for: revised, catalog: catalog)
            let counts = try CompletionEngine.enumerate(choices, goals: revised, pair: pair) { _, _, _ in }
            guard counts.eligible > 0 else { return }
            proposals.append(CompletionRepair(id: id, title: title, count: counts.eligible, speciesCount: counts.species.count,
                                              constraints: changed))
        }
        repairs = try proposals.sorted {
            try Task.checkCancellation()
            if $0.count != $1.count { return $0.count > $1.count }
            return ($0.title, $0.id) < ($1.title, $1.id)
        }

        let pin = original.fifth.pinnedSet.flatMap { availableSources[$0] }
        if sixths.isEmpty || (pair && fifths.count < 2) {
            message = "Not enough eligible builds in this collection. Review the collection and exclusions."
        } else if pair, let pin, original.differentProviders, goals.original.moves == 0, pin.goals.moves == 0 {
            let name = catalog.species[pin.species]?.name ?? pin.species
            message = "With \(name) fifth, only one slot remains for both moves. Choose another fifth or allow one teammate to provide both."
        } else if repairs.isEmpty {
            message = "No confirmed finish in this collection. Review the pins and goals together or clear the requirements."
        } else {
            message = "No confirmed finish meets every requirement. Try one of the changes below."
        }
        if pending { message = (message ?? "") + " Only equipped moves count on unfinished sets." }
    }
}

extension CompletionRequest {
    /// Share the proposed edits only. Each caller must independently re-count
    /// every edit under its complete set of final constraints before offering it.
    func eachRelaxation(catalog: Catalog,
                        visit: (String, String, CompletionConstraints) throws -> Void) throws {
        let original = constraints, pair = team.members.count == 4
        let moves = original.moves.map(catalog.resolve)
        func tryChange(_ title: String, id: String? = nil, _ edit: (inout CompletionConstraints) -> Void) throws {
            try Task.checkCancellation()
            var changed = original
            edit(&changed)
            try visit(title, id ?? title, changed)
        }
        if original.differentProviders {
            try tryChange("Allow one teammate to provide both moves") { $0.differentProviders = false }
        }
        for test in team.allMatchupTests where original.requiredMatchupTests.contains(test.id) {
            try tryChange("Stop requiring “\(test.name)”", id: "matchup-" + test.id.uuidString) {
                $0.requiredMatchupTests.remove(test.id)
            }
        }
        for (index, move) in moves.enumerated() {
            let name = catalog.moves[move]?.name ?? move
            let suffix = original.differentProviders ? " and the separate-teammate condition" : ""
            try tryChange("Drop the \(name) requirement" + suffix) {
                $0.moves.remove(at: index)
                $0.differentProviders = false
            }
        }
        if original.scope != .all && (original.scope == .saved || !savedTeams.isEmpty) {
            try tryChange("Search catalog and saved teams") { $0.scope = .all }
        }
        for role in original.requiredRoles {
            try tryChange("Drop the \(role.label.lowercased()) requirement") { $0.requiredRoles.remove(role) }
        }
        for type in original.keepCoverage {
            try tryChange("Allow missing coverage against \(type.rawValue.capitalized)") { $0.keepCoverage.remove(type) }
        }
        for id in original.excludedSets {
            let name = seed.setLabel(id, catalog: catalog)
            try tryChange("Allow \(name)", id: "allow-set-" + id) { $0.excludedSets.remove(id) }
        }
        for id in original.excludedSpecies {
            let name = catalog.species[catalog.resolve(id)]?.name ?? id
            try tryChange("Allow \(name)", id: "allow-species-" + id) { $0.excludedSpecies.remove(id) }
        }
        for fifth in pair ? [true, false] : [false] {
            let name = fifth ? "fifth" : "sixth"
            let key = fifth ? \CompletionConstraints.fifth : \CompletionConstraints.sixth
            let slot = original[keyPath: key]
            if slot.pinnedSet != nil {
                try tryChange("Unpin the \(name) build") { $0[keyPath: key].pinnedSet = nil }
            }
            for role in slot.roles {
                try tryChange("Allow a \(name) without \(role.label.lowercased())") {
                    $0[keyPath: key].roles.remove(role)
                }
            }
            for type in slot.resist {
                try tryChange("Drop the \(name) slot’s \(type.rawValue.capitalized) resistance") {
                    $0[keyPath: key].resist.remove(type)
                }
            }
        }
    }
}
