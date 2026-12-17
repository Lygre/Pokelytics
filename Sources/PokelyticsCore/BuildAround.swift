import Foundation

public enum AnchorPolicy: String, CaseIterable, Sendable {
    case species = "Keep species"
    case exact = "Keep exact set"
}

/// A session-only reference. The random identity prevents an old preview
/// from becoming current again after switching policies or ending a plan.
public struct BuildAnchor: Identifiable, Hashable, Sendable {
    public let id = UUID()
    public let teamID, memberID: UUID
    public let formID, catalogRevision: String
    public let policy: AnchorPolicy
    public let set: PokemonSet
    public let locked: Bool

    public init(team: Team, memberID: UUID, policy: AnchorPolicy? = nil, catalog: Catalog) throws {
        guard team.catalogRevision == catalog.revision else { throw RecommendationFailure.stale }
        guard team.formatID == "gen9ou", let member = team.members.first(where: { $0.id == memberID }),
              let form = catalog.effectiveSpecies(for: member.set), form.eligible else { throw BuildAroundError.unavailable }
        guard !member.locked || policy != .species else { throw BuildAroundError.locked }
        teamID = team.id
        self.memberID = memberID
        formID = form.id
        catalogRevision = catalog.revision
        locked = member.locked
        set = member.set
        let untouched = member.set == PokemonSet(species: member.set.species)
        self.policy = policy ?? (untouched && !member.locked ? .species : .exact)
    }

    /// Even in species mode every unconfirmed change must invalidate a preview.
    public func matches(_ team: Team, catalog: Catalog) -> Bool {
        guard team.id == teamID, team.formatID == "gen9ou", team.catalogRevision == catalogRevision,
              catalog.revision == catalogRevision, let member = team.members.first(where: { $0.id == memberID })
        else { return false }
        return member.locked == locked && set == member.set && catalog.effectiveSpecies(for: set)?.id == formID
    }

    public func alternatives(in catalog: Catalog) -> [CatalogSet] {
        guard policy == .species, !locked, catalogRevision == catalog.revision else { return [] }
        return catalog.sets.filter {
            $0.validated && $0.set != set && catalog.effectiveSpecies(for: $0.set)?.id == formID
        }.sorted { $0.id < $1.id }
    }
}

public enum BuildAroundChoice: Hashable, Sendable {
    case current
    case build(String)
    case strategy(DragoniteStrategy)
}

public enum BuildAroundError: LocalizedError, Equatable {
    case unavailable, locked, exact, conflict(String), invalid(String)
    public var errorDescription: String? {
        switch self {
        case .unavailable: "Choose a current, eligible favorite and a verified build of the same starting form."
        case .locked: "The favorite is locked. Unlock it in Builder to try another set."
        case .exact: "This plan changes your favorite. Select Keep species to review a different set."
        case .conflict(let name): "This core would replace \(name). Keep your roster and explore partners for your current set instead."
        case .invalid(let reason): reason
        }
    }
}

/// Value previews never touch the editor. A curated six can be copied
/// independently, while in-place application uses only its first four.
public struct BuildAroundPlan: Identifiable, Sendable {
    // Keep the option's identity stable when re-resolving the same catalog
    // strategy. The anchor and original draft guard against stale application.
    public var id: BuildAroundChoice { choice }
    public let original: Team
    public let anchor: BuildAnchor
    public let choice: BuildAroundChoice
    public let proposed: Team
    public let fullTeam: Team?
    public let builds: [CatalogSet]
    public let readiness: RecommendationReadiness
    public let changes: [TeamDiff.Field]

    public init(team: Team, anchor: BuildAnchor, choice: BuildAroundChoice, catalog: Catalog) throws {
        guard anchor.matches(team, catalog: catalog),
              let slot = team.members.firstIndex(where: { $0.id == anchor.memberID }) else { throw RecommendationFailure.stale }
        let builds: [CatalogSet]
        switch choice {
        case .current: builds = []
        case .build(let id):
            guard let record = anchor.alternatives(in: catalog).first(where: { $0.id == id }) else {
                throw BuildAroundError.unavailable
            }
            builds = [record]
        case .strategy(let strategy):
            builds = try strategy.resolve(in: catalog)
        }

        var next = team
        if let first = builds.first {
            guard catalog.effectiveSpecies(for: first.set)?.id == anchor.formID else { throw BuildAroundError.unavailable }
            if anchor.set != first.set {
                guard !anchor.locked else { throw BuildAroundError.locked }
                guard anchor.policy == .species else { throw BuildAroundError.exact }
                next.members[slot].set = first.set
            }
        }
        var full: Team?
        if case .strategy = choice {
            // Only add missing partners. Preserve imported partner notation and
            // never replace a different build, even for the same Pokédex number.
            var needed = Array(builds[1..<4])
            for existing in team.members where existing.id != anchor.memberID {
                guard let i = needed.firstIndex(where: {
                    $0.set.nickname == existing.set.nickname &&
                    ShowdownCodec.semanticallyEqual($0.set, existing.set, catalog: catalog)
                }) else {
                    throw BuildAroundError.conflict(catalog.effectiveSpecies(for: existing.set)?.name ?? existing.set.species)
                }
                needed.remove(at: i)
            }
            next.members += needed.map { Member(set: $0.set) }
            var finished = next
            finished.members += builds.suffix(2).map { Member(set: $0.set) }
            full = finished
        }

        let roster = next.members.map { ($0.id, TeamAnalyzer.compile($0.set, catalog: catalog)) }
        let state = RecommendationReadiness(request: RecommendationRequest(team: next), catalog: catalog, roster: roster)
        if let issue = state.blocking.first(where: { $0.field != "Locks" }) {
            throw BuildAroundError.invalid("\(issue.field) · \(issue.message)")
        }
        if !builds.isEmpty && state.pending.contains(where: { $0.memberID == anchor.memberID }) {
            throw BuildAroundError.unavailable
        }
        self.original = team
        self.proposed = next
        self.fullTeam = full
        self.choice = choice
        self.anchor = anchor
        self.builds = builds
        self.readiness = state
        self.changes = TeamComparison.changes(team.members[slot], next.members[slot])
    }

    /// Re-resolve by catalog identity before committing, then retain preview UUIDs.
    public func checkedTeam(current: Team, catalog: Catalog) throws -> Team {
        guard original == current else { throw RecommendationFailure.stale }
        let checked = try BuildAroundPlan(team: current, anchor: anchor, choice: choice, catalog: catalog)
        guard builds == checked.builds, readiness.evidence == checked.readiness.evidence else {
            throw RecommendationFailure.stale
        }
        return proposed
    }
}

/// Keep ranking order, but give each slot a different concrete benefit. Even
/// an unscored move shown on a draft's card must not determine its placement.
public struct FavoritePartner: Identifiable, Sendable {
    public let choice: Recommendation
    public let benefit: String
    public var id: String { choice.id }

    public static func suggestions(in report: SearchReport, for anchor: BuildAnchor) -> [FavoritePartner] {
        var species = Set<String>(), benefits = Set<String>(), result: [FavoritePartner] = []
        for choice in report.ranked where choice.outgoingID == nil && !species.contains(choice.speciesID) {
            let answers = PokeType.allCases.filter { type in
                guard let old = choice.before.defense[type], let next = choice.after.defense[type],
                      (old.multipliers[anchor.memberID] ?? 1) >= 2 else { return false }
                return next.resistant + next.immune > old.resistant + old.immune
            }
            // Use the top scored contribution first. A new resistance can help
            // the favorite even when the defense score has already plateaued.
            let benefit: String?
            if let gain = choice.score.strongestGain {
                benefit = gain.label
            } else if let answer = answers.first {
                benefit = "Resists or avoids " + answer.rawValue.capitalized
            } else {
                benefit = choice.score.gains.first
            }
            guard let benefit, benefits.insert(benefit).inserted else { continue }
            species.insert(choice.speciesID)
            result.append(FavoritePartner(choice: choice, benefit: benefit))
            if result.count == 3 { break }
        }
        return result
    }
}
