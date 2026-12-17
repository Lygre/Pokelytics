import Foundation

/// A change the player can explicitly choose after a search returns no actions.
/// The count comes from the same eligibility checks as the original search.
public struct FilterChange: Identifiable, Sendable {
    public let id: Rejection
    public let title: String
    public let count: Int
    public let options: SearchOptions
}

extension SearchReport {
    /// These suggestions change one constraint each, never locks or legality.
    /// A request ID check also rejects changes from an earlier A → B → A search.
    public func filterChanges(for request: RecommendationRequest, catalog: Catalog) -> [FilterChange] {
        guard ranked.isEmpty, request.id == requestID, request.team.catalogRevision == catalog.revision else { return [] }
        return request.filterChanges(restoredByRemoving, isPartial: isPartial, catalog: catalog)
    }
}

extension RecommendationRequest {
    func filterChanges(_ restoredByRemoving: [Rejection: Int], isPartial: Bool, catalog: Catalog) -> [FilterChange] {
        return restoredByRemoving.compactMap { reason, count -> FilterChange? in
            var options = self.options
            let title: String
            switch reason {
            case .locked, .team, .unavailable, .identical:
                return nil
            case .savedOnly, .catalogOnly:
                title = "Search catalog and saved teams"
                options.scope = .all
            case .name:
                title = "Clear the name search"
                options.query = ""
            case .species:
                title = "Allow any species or form"
                options.species = nil
            case .pin:
                title = "Unpin the incoming set"
                options.pinnedSet = nil
            case .pinOutgoing:
                title = "Consider every unlocked member"
                options.pinnedOutgoing = nil
            case .excludedSet(let id):
                title = "Allow " + setLabel(id, catalog: catalog)
                options.excludedSets.remove(id)
            case .excludedSpecies(let id):
                title = "Allow " + (catalog.species[id]?.name ?? id)
                // Multiple spellings in an older request can denote one form.
                options.excludedSpecies = options.excludedSpecies.filter { catalog.resolve($0) != id }
            case .resistance(let type):
                title = "Drop the " + type.rawValue.capitalized + " resistance requirement"
                options.resist.remove(type)
            case .fewerWeaknesses(let type):
                title = "Allow the same or more " + type.rawValue.capitalized + " weaknesses"
                options.reduceWeaknesses.remove(type)
            case .coverage(let type):
                title = isPartial ? "Drop the confirmed coverage requirement against " + type.rawValue.capitalized
                                  : "Allow losing coverage against " + type.rawValue.capitalized
                options.keepCoverage.remove(type)
            case .candidateRole(let role):
                title = "Allow incoming sets without " + role.label.lowercased()
                options.candidateRoles.remove(role)
            case .teamRole(let role):
                title = isPartial ? "Drop the requirement for confirmed " + role.label.lowercased()
                                  : "Allow teams without " + role.label.lowercased()
                options.requiredRoles.remove(role)
            }
            return FilterChange(id: reason, title: title, count: count, options: options)
        }.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.id.label < $1.id.label
        }
    }

    /// Keep storage UUIDs out of player-facing explanations.
    public func rejectionLabel(_ reason: Rejection, catalog: Catalog) -> String {
        switch reason {
        case .pin(let id): "Pinned to " + setLabel(id, catalog: catalog)
        case .excludedSet(let id): "Excluded " + setLabel(id, catalog: catalog)
        case .species(let id): "Limited to " + (catalog.species[catalog.resolve(id)]?.name ?? id)
        case .excludedSpecies(let id): "Excluded " + (catalog.species[id]?.name ?? id)
        default: reason.label
        }
    }

    fileprivate func setLabel(_ id: String, catalog: Catalog) -> String {
        if let build = catalog.sets.first(where: { $0.id == id }) {
            let species = catalog.effectiveSpecies(for: build.set)?.name ?? build.set.species
            let item = build.set.item.flatMap { catalog.items[$0]?.name } ?? "No item"
            return species + " · " + item
        }
        for team in savedTeams {
            if let member = team.members.first(where: { "saved/\(team.id.uuidString)/\($0.id.uuidString)" == id }) {
                let species = catalog.effectiveSpecies(for: member.set)?.name ?? member.set.species
                return species + " · " + team.name
            }
        }
        return "unavailable set"
    }
}
