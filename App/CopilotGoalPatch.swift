import PokelyticsCore

/// Diffs are applied to a local copy. A conflict discards the entire patch.
/// In particular a third move never silently evicts an earlier requirement.
struct GoalPatch: Sendable {
    enum Change: Sendable {
        case move(String, remove: Bool)
        case role(UtilityRole, remove: Bool)
        case replaceRemoval, split(Bool)
        case teammate(String, remove: Bool)
        case slot(String, fifth: Bool)
        case weakness(PokeType, Int?)
        case fast(FastSpecialGoal?)
        case clearExtra, clarifySpeed, clarifyOffense
    }

    let changes: [Change]

    func preview(in snapshot: CopilotContext, input: CopilotInput) -> CopilotProposal {
        var goals = snapshot.goals
        let catalog = snapshot.catalog
        var details = [String]()
        var askedOnly = true
        var requestedSplit: Bool?
        let invalid = CopilotProposal(message: "That request conflicts with the current goals. Review the requirements manually.")
        guard (1...12).contains(changes.count) else { return invalid }
        for change in changes {
            switch change {
            case .clarifySpeed:
                details.append(CopilotIntent.Clarification.speed.message)
                continue
            case .clarifyOffense:
                details.append("Coverage can stand in for offensive breadth. Is that what you mean by offense?")
                continue
            case .clearExtra:
                goals = AdaptiveGoals(completion: goals.completion)
                details.append("Clear teammate requirements, weakness caps and the fast special attacker goal. Keep existing finish goals and slot pins.")
            case .move(let id, let remove):
                guard let move = catalog.moves[id], move.eligible else { return invalid }
                if remove {
                    goals.completion.moves.removeAll { $0 == id }
                    details.append("Drop \(move.name).")
                } else {
                    if !goals.completion.moves.contains(id) { goals.completion.moves.append(id) }
                    details.append("Require \(move.name).")
                }
            case .replaceRemoval:
                guard catalog.moves["rapidspin"]?.eligible == true else { return invalid }
                let replaced = goals.completion.requiredRoles.remove(.hazardRemoval) != nil
                if !goals.completion.moves.contains("rapidspin") { goals.completion.moves.append("rapidspin") }
                details.append(replaced ? "Replace general hazard removal with Rapid Spin." : "Require Rapid Spin.")
            case .role(let role, let remove):
                if remove { goals.completion.requiredRoles.remove(role) }
                else { goals.completion.requiredRoles.insert(role) }
                details.append((remove ? "Drop " : "Require ") + role.label.lowercased() + ".")
            case .split(let split):
                guard requestedSplit == nil || requestedSplit == split else { return invalid }
                requestedSplit = split
                details.append(split ? "Use different teammates." : "Allow one teammate to carry both moves.")
            case .weakness(let type, let cap):
                if let cap, !(0...6).contains(cap) { return invalid }
                goals.weaknessCaps[type] = cap
                let name = type.rawValue.capitalized
                details.append(cap.map { "At most \($0) weaknesses to \(name) by base typing." } ?? "Remove the \(name) cap.")
            case .fast(let goal):
                if let goal {
                    guard (1...6).contains(goal.count), (1...999).contains(goal.threshold) else { return invalid }
                    details.append("Require \(goal.count) special attacker(s) with Speed \(goal.inclusive ? "≥" : ">") \(goal.threshold) and an equipped ordinary special attack.")
                } else { details.append("Drop the fast special attacker requirement.") }
                goals.fastSpecial = goal
            case .teammate(let id, let remove):
                guard let species = catalog.species[id], species.eligible else { return invalid }
                let builds = input.matchingBuilds(for: id, in: catalog)
                let visible = Set(snapshot.cards.flatMap(\.builds).map(\.id))
                let matching = builds.filter { visible.contains($0.id) }
                if remove {
                    goals.requiredSpecies.remove(id)
                    goals.requiredBuilds.subtract(builds.map(\.id))
                    details.append("Drop the \(species.name) requirement. Existing protections remain.")
                } else if let index = snapshot.species.firstIndex(of: id), snapshot.protectedSlots.contains(index + 1) {
                    details.append("Keep your existing \(species.name) in slot \(index + 1).")
                } else if goals.completion.excludedSpecies.contains(id) {
                    return invalid
                } else if let build = matching.count == 1 ? matching.first : (builds.count == 1 ? builds.first : nil) {
                    guard !goals.completion.excludedSets.contains(build.id) else { return invalid }
                    goals.requiredBuilds.insert(build.id)
                    details.append("Require \(describe(build, catalog)).")
                } else if builds.count > 1 && input.has("keep") && !input.has("too", "any set") {
                    let names = builds.prefix(3).map { describe($0, catalog) }.joined(separator: " or ")
                    return .init(message: "Which \(species.name) set? \(names). To accept any set, say “Require \(species.name)”.")
                } else {
                    goals.requiredSpecies.insert(id)
                    details.append("Require \(species.name) in any slot.")
                }
            case .slot(let id, let fifth):
                guard snapshot.species.count < (fifth ? 5 : 6), let species = catalog.species[id], species.eligible,
                      !goals.completion.excludedSpecies.contains(id) else { return invalid }
                let builds = input.matchingBuilds(for: id, in: catalog).filter { !goals.completion.excludedSets.contains($0.id) }
                let prior = fifth ? goals.completion.fifth.pinnedSet : goals.completion.sixth.pinnedSet
                let visible = Set(snapshot.cards.flatMap(\.builds).map(\.id))
                let matches = builds.filter { visible.contains($0.id) }
                guard let selected = builds.first(where: { $0.id == prior })
                        ?? (builds.count == 1 ? builds.first : nil)
                        ?? (matches.count == 1 ? matches.first : nil) else {
                    let names = builds.prefix(3).map { describe($0, catalog) }.joined(separator: " or ")
                    return .init(message: builds.isEmpty ? "No matching eligible build in this collection."
                                 : "Which \(species.name) set should occupy that slot? \(names).")
                }
                if fifth { goals.completion.fifth.pinnedSet = selected.id }
                else { goals.completion.sixth.pinnedSet = selected.id }
                details.append("Pin \(describe(selected, catalog)) \(fifth ? "fifth" : "sixth").")
            }
            askedOnly = false
        }
        guard goals.completion.moves.count <= 2 else {
            return .init(message: "You can require two moves. Remove one before adding another.")
        }
        if requestedSplit == true && goals.completion.moves.count != 2 {
            return .init(message: "Which two moves should different teammates carry?")
        }
        goals.completion.differentProviders = goals.completion.moves.count == 2
            && (requestedSplit ?? goals.completion.differentProviders)
        if !snapshot.protectedSlots.isEmpty {
            let slots = snapshot.protectedSlots.map(String.init).joined(separator: ", ")
            details.append("Protected slots \(slots).")
        }
        return .init(command: askedOnly ? nil : .propose(goals), message: details.joined(separator: " "))
    }

    private func describe(_ build: CatalogSet, _ catalog: Catalog) -> String {
        let species = catalog.effectiveSpecies(for: build.set)?.name ?? "Unknown"
        let strategy = build.id.split(separator: "-").last.map(String.init) ?? build.strategyID
        let item = build.set.item.flatMap { catalog.items[$0]?.name } ?? "No item"
        return "\(species) (\(strategy), \(item))"
    }
}
