import Foundation

/// Immediate requirements belong to a particular incoming slot. In particular,
/// a pinned fifth can never silently become the sixth because of tie-breaking.
public struct CompletionSlot: Equatable, Sendable {
    public var pinnedSet: String?
    public var resist: Set<PokeType> = []
    public var roles: Set<UtilityRole> = []

    public init() {}

    func accepts(_ build: CompiledCandidate) -> Bool {
        (pinnedSet == nil || pinnedSet == build.record.id)
            && resist.allSatisfy { (build.features.incoming[$0] ?? 1) < 1 }
            && roles.allSatisfy { build.features.roleMask.contains($0) }
    }
}

/// Deliberately separate from SearchOptions. A fifth need not meet the goals
/// alone, and an outgoing pin or reducing a raw weakness count cannot apply.
public struct CompletionConstraints: Equatable, Sendable {
    public var moves: [String] = []
    public var differentProviders = false
    public var requiredRoles: Set<UtilityRole> = []
    public var requiredMatchupTests: Set<UUID> = []
    public var keepCoverage: Set<PokeType> = []
    public var scope = CandidateScope.catalog
    public var excludedSets: Set<String> = []
    public var excludedSpecies: Set<String> = []
    public var profile = ScoringProfile()
    public var fifth = CompletionSlot()
    public var sixth = CompletionSlot()

    public init() {}
}

public struct CompletionRequest: Identifiable, Sendable {
    // Reuse the unfiltered single-add validation path, never the player's live
    // single-pick preferences. The seed contains the frozen saved-team snapshot.
    let seed: RecommendationRequest
    public let constraints: CompletionConstraints
    public let anchor: BuildAnchor?
    public var id: UUID { seed.id }
    public var team: Team { seed.team }
    public var savedTeams: [Team] { seed.savedTeams }
    public var profileVersion: Int { seed.profileVersion }
    public let fifthID, sixthID: UUID

    public init(team: Team, constraints: CompletionConstraints = .init(),
                savedTeams: [Team] = [], anchor: BuildAnchor? = nil) {
        seed = RecommendationRequest(team: team, options: SearchOptions(mode: .add), savedTeams: savedTeams)
        self.constraints = constraints
        self.anchor = anchor
        fifthID = team.members.count == 5 ? team.members[4].id : seed.incomingID
        sixthID = team.members.count == 5 ? seed.incomingID : UUID()
    }
}

/// The rows keep references into a request-local pool rather than duplicate
/// two complete sets, score ledgers and provider dictionaries thousands of times.
public struct CompletionPair: Identifiable, Sendable {
    public let requestID: UUID
    let fifth: CompletionBuild?
    let sixth: CompletionBuild
    let reversible: Bool
    public let quarterPoints: Int
    public let evidence: RecommendationEvidence
    public let validation: ValidationStatus
    public var first: CatalogSet? { fifth?.source.record }
    public var second: CatalogSet { sixth.source.record }
    public var firstSources: [CatalogSet] { fifth?.candidate.sources.map(\.record) ?? [] }
    public var secondSources: [CatalogSet] { sixth.candidate.sources.map(\.record) }
    public var id: String { (first?.id ?? "") + "|" + second.id }

    func orient(fifth sourceID: String) -> CompletionPair? {
        guard let fifth else { return nil }
        let a: CompletionBuild, b: CompletionBuild
        if let chosen = fifth.withSource(sourceID) {
            a = chosen
            b = sixth
        } else if reversible, let chosen = sixth.withSource(sourceID) {
            a = chosen
            b = fifth
        } else { return nil }
        return CompletionPair(requestID: requestID, fifth: a, sixth: b, reversible: reversible,
                              quarterPoints: quarterPoints, evidence: evidence, validation: validation)
    }
}

public struct CompletionPreview: Equatable, Sendable {
    public let before, intermediate, after: TeamSnapshot
    public let firstScore: ScoreBreakdown?
    public let secondScore, score: ScoreBreakdown
    public let moveProviders: [String: Set<UUID>]
}

public struct CompletionRepair: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let count, speciesCount: Int
    public let constraints: CompletionConstraints
}

public struct CompletionReport: Sendable {
    let request: CompletionRequest
    let comparison: RecommendationEngine.Comparison
    let catalog: Catalog
    public var requestID: UUID { request.id }
    public var baseline: TeamSnapshot { comparison.baseline }
    public var readiness: RecommendationReadiness { comparison.readiness }
    public internal(set) var ranked: [CompletionPair] = []
    public internal(set) var featured: [CompletionPair] = []
    public internal(set) var evaluatedPairs = 0
    public var eligiblePairs: Int { ranked.count }
    public internal(set) var speciesPairs = 0
    public internal(set) var fifths: [CatalogSet] = []
    public internal(set) var sixths: [CatalogSet] = []
    public internal(set) var message: String?
    public internal(set) var reasons: [String: Int] = [:]
    public internal(set) var repairs: [CompletionRepair] = []
    var moveIDs: [String] = []
    var partnerRows: [String: [Int]] = [:]
    var speciesCounts: [String: Int] = [:]
    var availableSources: [String: CompletionCandidate] = [:]

    /// Build IDs can name a catalog record or any eligible, proven saved alias.
    public func partners(for fifthID: String) -> [CompletionPair] {
        guard let key = availableSources[fifthID]?.key,
              request.constraints.fifth.pinnedSet.map({ $0 == fifthID }) ?? true else { return [] }
        return (partnerRows[key] ?? []).compactMap { ranked[$0].orient(fifth: fifthID) }
    }

    public func speciesCount(for fifthID: String) -> Int {
        guard let key = availableSources[fifthID]?.key,
              request.constraints.fifth.pinnedSet.map({ $0 == fifthID }) ?? true else { return 0 }
        return speciesCounts[key] ?? 0
    }

    public func sources(for buildID: String) -> [CatalogSet] {
        availableSources[buildID]?.sources.map(\.record) ?? []
    }
}
