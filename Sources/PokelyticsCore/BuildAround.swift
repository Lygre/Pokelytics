import Foundation

/// A favorite always refers to a specific team member or catalog record. The
/// proposed team is a value copy. Browsing strategies never edits the draft.
public enum BuildAroundChoice: Equatable, Sendable {
    case current(UUID)
    case species(String)
    case build(String)
    case strategy(DragoniteStrategy)
}

public enum BuildAroundError: LocalizedError, Equatable {
    case unavailable, locked, full, conflict(String), invalid(String)
    public var errorDescription: String? {
        switch self {
        case .unavailable: "This favorite or build is unavailable in the current catalog."
        case .locked: "The favorite is locked. Keep its current set or unlock it in the editor before changing strategies."
        case .full: "There aren’t enough empty slots for this plan. Choose a smaller core or remove a member first."
        case .conflict(let name): "Your team already includes a form of \(name). Choose another strategy or keep your current set."
        case .invalid(let reason): reason
        }
    }
}

public struct BuildAroundPlan: Identifiable, Sendable {
    public let id = UUID()
    public let original: Team
    public let proposed: Team
    public let favoriteID: UUID
    public let choice: BuildAroundChoice
    public let builds: [CatalogSet]
    public let readiness: RecommendationReadiness

    public init(team: Team, choice: BuildAroundChoice, catalog: Catalog) throws {
        guard team.catalogRevision == catalog.revision else { throw RecommendationFailure.stale }
        var next = team
        let builds: [CatalogSet]
        let favorite: Member
        switch choice {
        case .current(let id):
            guard let existing = team.members.first(where: { $0.id == id }) else {
                throw BuildAroundError.unavailable
            }
            favorite = existing
            builds = []
        case .species(let id):
            guard let species = catalog.species[catalog.resolve(id)], species.eligible else {
                throw BuildAroundError.unavailable
            }
            // Some starting forms only exist with a specific mask or move.
            let draft = PokemonSet(species: species.id, item: species.requiredItems?.first,
                                   ability: species.requiredAbility, moves: species.requiredMove.map { [$0] } ?? [])
            guard catalog.effectiveSpecies(for: draft)?.id == species.id else { throw BuildAroundError.unavailable }
            favorite = Member(set: draft)
            builds = []
        case .build(let id):
            guard let build = catalog.sets.first(where: { $0.id == id && $0.validated }) else {
                throw BuildAroundError.unavailable
            }
            builds = [build]
            favorite = Member(set: build.set)
        case .strategy(let strategy):
            builds = try strategy.resolve(in: catalog)
            guard let anchor = builds.first else { throw BuildAroundError.unavailable }
            favorite = Member(set: anchor.set)
        }

        // Reuse member IDs, preserve roster order and never silently replace a
        // partner. A different form of the same Pokédex number also conflicts.
        var anchorID = favorite.id
        for member in [favorite] + builds.dropFirst().map({ Member(set: $0.set) }) {
            guard let species = catalog.effectiveSpecies(for: member.set), species.eligible else {
                throw BuildAroundError.unavailable
            }
            let isFavorite = member.id == favorite.id
            if let slot = next.members.firstIndex(where: { catalog.effectiveSpecies(for: $0.set)?.num == species.num }) {
                let existing = next.members[slot]
                if isFavorite { anchorID = existing.id }
                // Preserve explicit defaults and stat formatting on a re-import.
                if !ShowdownCodec.semanticallyEqual(existing.set, member.set, catalog: catalog) {
                    guard isFavorite, !builds.isEmpty,
                          catalog.effectiveSpecies(for: existing.set)?.id == species.id else {
                        throw BuildAroundError.conflict(species.name)
                    }
                    guard !existing.locked else { throw BuildAroundError.locked }
                    next.members[slot].set = member.set
                }
                if isFavorite { next.members[slot].locked = true }
            } else {
                guard next.members.count < 6 else { throw BuildAroundError.full }
                next.members.append(Member(id: member.id, set: member.set, locked: isFavorite))
            }
        }
        let roster = next.members.map { ($0.id, TeamAnalyzer.compile($0.set, catalog: catalog)) }
        let state = RecommendationReadiness(request: RecommendationRequest(team: next), catalog: catalog, roster: roster)
        // A full, completely locked roster can still be previewed and saved.
        if let issue = state.blocking.first(where: { $0.field != "Locks" }) {
            throw BuildAroundError.invalid(issue.message)
        }
        self.original = team
        self.proposed = next
        self.choice = choice
        self.favoriteID = anchorID
        self.builds = builds
        self.readiness = state
    }

    /// Re-resolve catalog sources at the commit boundary. Keep the exact UUIDs
    /// shown in the preview so provider evidence and subsequent focus agree.
    public func checkedTeam(current: Team, catalog: Catalog) throws -> Team {
        guard original == current, current.catalogRevision == catalog.revision else { throw RecommendationFailure.stale }
        let checked = try BuildAroundPlan(team: current, choice: choice, catalog: catalog)
        guard builds == checked.builds, readiness.evidence == checked.readiness.evidence else {
            throw RecommendationFailure.stale
        }
        return proposed
    }
}
