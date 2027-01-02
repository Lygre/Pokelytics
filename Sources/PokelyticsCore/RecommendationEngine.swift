import Foundation

public enum ActionMode: String, CaseIterable, Sendable { case add, swap }

public enum CandidateScope: String, CaseIterable, Sendable { case catalog, saved, all }

public struct SearchOptions: Equatable, Sendable {
    public var scope: CandidateScope = .catalog
    public var mode: ActionMode?
    public var query = ""
    public var species: String?
    public var resist: Set<PokeType> = []
    public var reduceWeaknesses: Set<PokeType> = []
    public var keepCoverage: Set<PokeType> = []
    public var candidateRoles: Set<UtilityRole> = []
    public var requiredRoles: Set<UtilityRole> = []
    public var requiredMatchupTests: Set<UUID> = []
    public var excludedSpecies: Set<String> = []
    public var excludedSets: Set<String> = []
    public var pinnedSet: String?
    public var pinnedOutgoing: UUID?
    public var profile = ScoringProfile()

    public init(mode: ActionMode? = nil) { self.mode = mode }
}

public struct RecommendationRequest: Identifiable, Sendable {
    public let id: UUID
    public let team: Team
    public let options: SearchOptions
    public let savedTeams: [Team]
    public let profileVersion = ScoringProfile.version
    public let assumptions = TeamAnalyzer.assumptions
    // The preview and its applied member share one identity. A new request owns a new instance.
    let incomingID: UUID
    public var mode: ActionMode { options.mode ?? (team.members.count < 6 ? .add : .swap) }

    public init(team: Team, options: SearchOptions = SearchOptions(), savedTeams: [Team] = []) {
        id = UUID()
        incomingID = UUID()
        self.team = team
        self.options = options
        self.savedTeams = savedTeams
    }
}

public enum TeamChange: Equatable, Sendable {
    case add(String)
    case replace(outgoing: UUID, incoming: String)
}

public enum ValidationStatus: String, Sendable {
    case rejected = "Rejected"
    case draft = "Draft · Set details pending"
    case local = "Local team checks passed"
    case full = "Exact team validated by the pinned Showdown validator"
}

public struct Recommendation: Identifiable, Equatable, Sendable {
    public let requestID: UUID
    public let incoming: CatalogSet
    /// The canonical starting form. The incoming build retains the player's saved spelling.
    public let speciesID: String
    public let outgoingID: UUID?
    public let before, after: TeamSnapshot
    public let score: ScoreBreakdown
    public let validation: ValidationStatus
    public var evidence: RecommendationEvidence { score.evidence }
    public let displayEvidence: RecommendationEvidence
    public var isStarter: Bool { evidence == .starter }
    public var id: String { incoming.id + "/" + (outgoingID?.uuidString ?? "add") }
    public var change: TeamChange {
        if let outgoingID { return .replace(outgoing: outgoingID, incoming: incoming.id) }
        return .add(incoming.id)
    }
    public var quarterPoints: Int? { isStarter ? nil : score.quarterPoints }
}

public struct RecommendationGroup: Identifiable, Sendable {
    public var id: String { species }
    public let species: String
    public let choices: [Recommendation]
}

public enum Rejection: Hashable, Sendable {
    case team(String), unavailable(String), locked, identical, name, species(String), pin(String)
    case catalogOnly, savedOnly, pinOutgoing, excludedSet(String), excludedSpecies(String)
    case resistance(PokeType), fewerWeaknesses(PokeType), coverage(PokeType)
    case candidateRole(UtilityRole), teamRole(UtilityRole)
    case matchup(UUID, String)

    public var label: String {
        switch self {
        case .team(let message), .unavailable(let message): message
        case .locked: "Locked slot"
        case .identical: "Same build already occupies the slot"
        case .catalogOnly: "Catalog only"
        case .savedOnly: "Saved teams only"
        case .name: "Name search"
        case .species(let id): "Species or form: \(id)"
        case .pin(let id): "Pinned set: \(id)"
        case .pinOutgoing: "Pinned outgoing member"
        case .excludedSet(let id): "Excluded set: \(id)"
        case .excludedSpecies(let id): "Excluded species: \(id)"
        case .resistance(let type): "Resist \(type.rawValue)"
        case .fewerWeaknesses(let type): "Reduce \(type.rawValue) weaknesses"
        case .coverage(let type): "Keep coverage against \(type.rawValue)"
        case .candidateRole(let role): "Incoming set supplies \(role.label)"
        case .teamRole(let role): "Resulting team supplies \(role.label)"
        case .matchup(_, let name): RequiredMatchups.label(name)
        }
    }
    fileprivate var relaxable: Bool {
        switch self {
        case .team, .unavailable, .locked, .identical: false
        default: true
        }
    }
}

public struct SearchReport: Sendable {
    public let requestID: UUID
    public let baseline: TeamSnapshot
    public let readiness: RecommendationReadiness
    public fileprivate(set) var ranked: [Recommendation] = []
    public fileprivate(set) var reasons: [Rejection: Int] = [:]
    public fileprivate(set) var restoredByRemoving: [Rejection: Int] = [:]
    public fileprivate(set) var message: String?
    public fileprivate(set) var currentPassesMatchups = true
    public var isPartial: Bool { readiness.evidence.isProvisional }
    public var exclusions: [String: Int] { labels(reasons) }
    public var relaxations: [String: Int] { labels(restoredByRemoving) }

    public var groups: [RecommendationGroup] {
        let bySpecies = Dictionary(grouping: ranked, by: \.speciesID)
        var seen: Set<String> = []
        return ranked.compactMap {
            let species = $0.speciesID
            guard seen.insert(species).inserted else { return nil }
            return RecommendationGroup(species: species, choices: bySpecies[species] ?? [])
        }
    }

    private func labels(_ counts: [Rejection: Int]) -> [String: Int] {
        var result: [String: Int] = [:]
        for (reason, count) in counts { result[reason.label, default: 0] += count }
        return result
    }

    fileprivate mutating func reject(_ failures: Set<Rejection>) {
        for failure in failures { reasons[failure, default: 0] += 1 }
        if failures.count == 1, let reason = failures.first, reason.relaxable {
            restoredByRemoving[reason, default: 0] += 1
        }
    }
}

struct CompiledCandidate: Sendable {
    let record: CatalogSet
    let features: MemberFeatures
    let speciesID: String
    let searchable: String

    init(_ record: CatalogSet, catalog: Catalog) {
        self.record = record
        features = TeamAnalyzer.compile(record.set, catalog: catalog)
        let species = catalog.effectiveSpecies(for: record.set)
        speciesID = species?.id ?? catalog.resolve(record.set.species)
        searchable = [species?.name ?? record.set.species, speciesID, record.id, record.purpose]
            .joined(separator: " ").lowercased()
    }
}

/// Keep this value for the lifetime of one immutable catalog revision.
public struct RecommendationIndex: Sendable {
    public let revision: String
    let candidates: [CompiledCandidate]

    public init(catalog: Catalog) {
        revision = catalog.revision
        candidates = catalog.sets.sorted { $0.id < $1.id }.map { CompiledCandidate($0, catalog: catalog) }
    }
}

public enum RecommendationFailure: LocalizedError {
    case stale, noLongerEligible, undoConflict
    public var errorDescription: String? {
        switch self {
        case .stale: "The team, catalog or search has changed. Review a fresh preview."
        case .noLongerEligible: "This action no longer meets the current constraints."
        case .undoConflict: "The team changed after this edit."
        }
    }
}

public struct UndoChange: Sendable {
    fileprivate let before, applied: Team
    public let incomingID: UUID
    public let outgoingID: UUID?

    public func restore(team: inout Team) throws {
        guard team == applied else { throw RecommendationFailure.undoConflict }
        var restored = before
        restored.editRevision = team.editRevision + 1
        team = restored
    }
}

public enum RecommendationEngine {
    /// Freeze the evidence once for this request. Search, recovery and Apply
    /// all pass through the same validation and scoring path.
    struct Comparison: Sendable {
        let roster: [(UUID, MemberFeatures)]
        let baseline: TeamSnapshot
        let readiness: RecommendationReadiness

        init(_ request: RecommendationRequest, catalog: Catalog) {
            roster = request.team.members.map { ($0.id, TeamAnalyzer.compile($0.set, catalog: catalog)) }
            baseline = TeamAnalyzer.analyze(roster)
            readiness = RecommendationReadiness(request: request, catalog: catalog, roster: roster)
        }
    }

    /// This nonisolated async function searches immutable in-memory values on the cooperative executor.
    public static func search(_ request: RecommendationRequest, catalog: Catalog,
                              index: RecommendationIndex? = nil) async throws -> SearchReport {
        try Task.checkCancellation()
        let comparison = Comparison(request, catalog: catalog)
        let readiness = comparison.readiness
        var report = SearchReport(requestID: request.id, baseline: comparison.baseline, readiness: readiness)
        let matchups = try RequiredMatchups(request.options.requiredMatchupTests, team: request.team, catalog: catalog)
        report.currentPassesMatchups = matchups.passes(request.team.members.map(\.set))
        guard readiness.canEvaluate(request.mode) else {
            let reason = readiness.diagnostics(for: comparison.baseline)
            report.message = reason
            report.reject([.team(reason)])
            return report
        }
        if let index, index.revision != catalog.revision { throw RecommendationFailure.stale }
        let pool = index ?? RecommendationIndex(catalog: catalog)
        let slots: [Int?] = request.mode == .add ? [nil] : request.team.members.indices.map { Optional($0) }
        let scope = request.options.scope
        func compileSaved() throws -> [CompiledCandidate] {
            guard !request.savedTeams.isEmpty else { return [] }
            return try savedCandidates(request, catalog: catalog).map {
                try Task.checkCancellation()
                return CompiledCandidate($0, catalog: catalog)
            }
        }
        var candidates = scope == .saved ? [] : pool.candidates
        if scope != .catalog { candidates += try compileSaved() }
        for candidate in candidates {
            for slot in slots {
                try Task.checkCancellation()
                switch evaluate(request, candidate: candidate, slot: slot, comparison: comparison, catalog: catalog, matchups: matchups) {
                case .success(let choice): report.ranked.append(choice)
                case .rejected(let failures): report.reject(failures)
                }
            }
        }
        report.ranked.sort(by: precedes)
        if report.ranked.isEmpty {
            // Count only actions restored by expanding the collection alone. Keep
            // locks, legality, pins and every other filter in force, and never rank
            // a build that the player did not ask to see.
            let hidden: [CompiledCandidate]
            switch scope {
            case .all: hidden = []
            case .catalog: hidden = try compileSaved()
            case .saved: hidden = pool.candidates
            }
            for candidate in hidden {
                for slot in slots {
                    try Task.checkCancellation()
                    if case .success = evaluate(request, candidate: candidate, slot: slot,
                                                comparison: comparison, catalog: catalog, matchups: matchups) {
                        report.reject([scope == .catalog ? .catalogOnly : .savedOnly])
                    }
                }
            }
            var message = emptyMessage(request, candidates: candidates, hidden: hidden)
            if !readiness.blocking.isEmpty {
                message = readiness.diagnostics(for: report.baseline) + "\n" + message
            } else if report.isPartial, report.reasons.keys.contains(where: { reason in
                switch reason {
                case .coverage, .teamRole: true
                default: false
                }
            }) {
                message += " Only equipped moves can confirm coverage and team roles."
            }
            report.message = matchups.isEmpty ? message : matchups.diagnose(message, rejected: report.exclusions)
        } else if let best = report.ranked.first?.quarterPoints, best <= 0 {
            switch request.mode {
            case .add:
                report.message = "No addition raises the score under these preferences. Review the trade-offs before adding a teammate."
            case .swap where !report.currentPassesMatchups:
                report.message = "These swaps pass the required matchup tests without raising the score."
            case .swap where !readiness.blocking.isEmpty:
                report.message = "These swaps resolve the team issues without raising the score. Review the trade-offs."
            case .swap:
                report.message = "Keeping this team scores 0. No swap improves the score under these preferences."
            }
        }
        try Task.checkCancellation()
        return report
    }

    private static func emptyMessage(_ request: RecommendationRequest, candidates: [CompiledCandidate],
                                     hidden: [CompiledCandidate]) -> String {
        if request.mode == .swap, let id = request.options.pinnedOutgoing {
            guard let outgoing = request.team.members.first(where: { $0.id == id }) else {
                return "The pinned member is no longer on the team. Choose another member to replace."
            }
            if outgoing.locked { return "The pinned member is locked. Choose an unlocked member to replace." }
        }
        if let pin = request.options.pinnedSet {
            guard let candidate = candidates.first(where: { $0.record.id == pin }) else {
                if hidden.contains(where: { $0.record.id == pin }) {
                    return "The pinned set is outside this collection. Change the collection or unpin the set."
                }
                return "The pinned set is no longer available. Choose another set or remove the pin."
            }
            if !candidate.record.validated { return "The pinned set lacks upstream validation for this format." }
        }
        return candidates.isEmpty ? "There are no builds in the selected set collection."
            : "No change meets the current constraints."
    }

    /// Supply the live, current request. Replacing any preference creates a new request ID,
    /// including a change back to the previous value.
    public static func apply(_ choice: Recommendation, currentRequest request: RecommendationRequest,
                             team: inout Team, catalog: Catalog) throws -> UndoChange {
        guard request.id == choice.requestID, team == request.team,
              request.team.catalogRevision == catalog.revision else { throw RecommendationFailure.stale }
        let slot = choice.outgoingID.flatMap { id in team.members.firstIndex { $0.id == id } }
        let saved = choice.incoming.id.hasPrefix("saved/")
        guard request.options.scope == .all || request.options.scope == (saved ? .saved : .catalog) else {
            throw RecommendationFailure.noLongerEligible
        }
        let records = saved ? try savedCandidates(request, catalog: catalog) : catalog.sets
        guard let record = records.first(where: { $0.id == choice.incoming.id }),
              record == choice.incoming, record.validated,
              (request.mode == .swap) == (slot != nil) else { throw RecommendationFailure.noLongerEligible }
        let comparison = Comparison(request, catalog: catalog)
        let candidate = CompiledCandidate(record, catalog: catalog)
        let matchups = try RequiredMatchups(request.options.requiredMatchupTests, team: team, catalog: catalog)
        guard comparison.readiness.canEvaluate(request.mode),
              case .success(let checked) = evaluate(request, candidate: candidate, slot: slot,
                                                     comparison: comparison, catalog: catalog, matchups: matchups),
              checked == choice else {
            throw RecommendationFailure.noLongerEligible
        }
        var applied = proposedTeam(request, record: record, slot: slot)
        applied.editRevision += 1
        let undo = UndoChange(before: team, applied: applied, incomingID: request.incomingID, outgoingID: choice.outgoingID)
        team = applied
        return undo
    }

    // Reuse upstream validation only for the same complete set under this catalog revision.
    // Unknown fields and all battle-affecting data stay in the comparison key.
    static func validationKey(_ set: PokemonSet, catalog: Catalog) -> PokemonSet {
        var key = ShowdownCodec.normalized(set, catalog: catalog)
        key.nickname = set.nickname
        return key
    }

    static func savedCandidates(_ request: RecommendationRequest, catalog: Catalog) throws -> [CatalogSet] {
        let proven = try Set(catalog.sets.compactMap { record -> PokemonSet? in
            try Task.checkCancellation()
            return record.validated ? validationKey(record.set, catalog: catalog) : nil
        })
        return try request.savedTeams.flatMap { saved in
            try Task.checkCancellation()
            return try saved.members.map { member in
                try Task.checkCancellation()
                return savedCandidate(member, team: saved, catalog: catalog, proven: proven)
            }
        }
    }

    static func savedCandidate(_ member: Member, team: Team, catalog: Catalog, proven: Set<PokemonSet>) -> CatalogSet {
        CatalogSet(id: "saved/\(team.id.uuidString)/\(member.id.uuidString)", purpose: team.name, set: member.set,
                   validated: team.formatID == "gen9ou" && proven.contains(validationKey(member.set, catalog: catalog)),
                   source: "Saved team · \(team.name)")
    }

    private enum Evaluation { case success(Recommendation), rejected(Set<Rejection>) }

    private static func evaluate(_ request: RecommendationRequest, candidate: CompiledCandidate, slot: Int?,
                                 comparison: Comparison, catalog: Catalog, matchups: RequiredMatchups) -> Evaluation {
        switch eligibility(request, candidate: candidate, slot: slot, comparison: comparison, catalog: catalog, matchups: matchups) {
        case .rejected(let failures):
            return .rejected(failures)
        case let .eligible(roster, validation):
            let after = TeamAnalyzer.analyze(roster)
            let score = TeamScorer.compare(before: comparison.baseline, after: after, profile: request.options.profile,
                                           evidence: comparison.readiness.evidence)
            return .success(Recommendation(requestID: request.id, incoming: candidate.record, speciesID: candidate.speciesID,
                outgoingID: slot.map { request.team.members[$0].id }, before: comparison.baseline, after: after,
                score: score, validation: validation, displayEvidence: comparison.readiness.displayEvidence))
        }
    }

    enum Eligibility {
        case eligible([(UUID, MemberFeatures)], ValidationStatus)
        case rejected(Set<Rejection>)
    }

    /// Pair search reuses the full failure set for a single addition. Build the
    /// expensive dictionaries of providers only when the caller needs a preview.
    static func eligibility(_ request: RecommendationRequest, candidate: CompiledCandidate, slot: Int?,
                            comparison: Comparison, catalog: Catalog, matchups: RequiredMatchups? = nil) -> Eligibility {
        let options = request.options, record = candidate.record
        let baseline = comparison.baseline, readiness = comparison.readiness
        let outgoing = slot.map { request.team.members[$0] }
        guard record.validated else { return .rejected([.unavailable("Set lacks upstream validation")]) }
        guard candidate.features.missing.isEmpty else { return .rejected([.unavailable("Set has incomplete metadata")]) }
        if let outgoing {
            if outgoing.locked { return .rejected([.locked]) }
            if identicalBuild(outgoing.set, record.set, catalog: catalog) { return .rejected([.identical]) }
        }
        let proposed = proposedTeam(request, record: record, slot: slot)
        var failures: Set<Rejection> = []
        var draft = false
        for issue in TeamValidator.issues(proposed, catalog: catalog) where issue.severity != .warning {
            if readiness.permits(issue, incomingID: request.incomingID) {
                draft = true
            } else {
                failures.insert(.team(issue.message))
            }
        }
        if !failures.isEmpty { return .rejected(failures) }

        let species = candidate.speciesID
        let query = options.query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !query.isEmpty && !candidate.searchable.contains(query) && catalog.resolve(query) != species {
            failures.insert(.name)
        }
        if let selected = options.species, catalog.resolve(selected) != species { failures.insert(.species(selected)) }
        if let pin = options.pinnedSet, pin != record.id { failures.insert(.pin(pin)) }
        if let outgoing, let pin = options.pinnedOutgoing, outgoing.id != pin { failures.insert(.pinOutgoing) }
        if options.excludedSpecies.contains(where: { catalog.resolve($0) == species }) {
            failures.insert(.excludedSpecies(species))
        }
        if options.excludedSets.contains(record.id) { failures.insert(.excludedSet(record.id)) }
        for type in options.resist where (candidate.features.incoming[type] ?? 1) >= 1 {
            failures.insert(.resistance(type))
        }
        for role in options.candidateRoles where !candidate.features.roleMask.contains(role) {
            failures.insert(.candidateRole(role))
        }
        var evaluatedRoster = comparison.roster
        let newMember = (request.incomingID, candidate.features)
        if let slot { evaluatedRoster[slot] = newMember } else { evaluatedRoster.append(newMember) }
        // Test every requested outcome even after another filter fails. The
        // complete failure set determines whether one change restores a choice.
        // Build detailed provider dictionaries only for actions we will score.
        for type in options.reduceWeaknesses {
            let weak = evaluatedRoster.reduce(0) { count, entry in
                count + ((entry.1.incoming[type] ?? 1) >= 2 ? 1 : 0)
            }
            if weak >= (baseline.defense[type]?.weak ?? 0) { failures.insert(.fewerWeaknesses(type)) }
        }
        if !options.keepCoverage.isEmpty || !options.requiredRoles.isEmpty {
            var coverage = FeatureMask<PokeType>([])
            var roles = FeatureMask<UtilityRole>([])
            for (_, features) in evaluatedRoster {
                coverage.formUnion(features.coverageMask)
                roles.formUnion(features.roleMask)
            }
            for type in options.keepCoverage where !coverage.contains(type) { failures.insert(.coverage(type)) }
            for role in options.requiredRoles where !roles.contains(role) { failures.insert(.teamRole(role)) }
        }
        // CompletionPool uses unfiltered seeds. A later pick can still repair a test.
        if let matchups {
            for id in matchups.failures(proposed.members.map(\.set)) {
                failures.insert(.matchup(id, matchups.name(id)))
            }
        }
        guard failures.isEmpty else { return .rejected(failures) }
        let exact = proposed.members.count == 1 && catalog.complete && catalog.sourceRevision == Catalog.pinnedRevision
        return .eligible(evaluatedRoster, draft ? .draft : (exact ? .full : .local))
    }

    private static func identicalBuild(_ lhs: PokemonSet, _ rhs: PokemonSet, catalog: Catalog) -> Bool {
        func buildKey(_ set: PokemonSet) -> PokemonSet {
            var key = ShowdownCodec.normalized(set, catalog: catalog)
            key.nickname = nil
            key.shiny = nil
            key.pokeball = nil
            return key
        }
        return buildKey(lhs) == buildKey(rhs)
    }

    private static func proposedTeam(_ request: RecommendationRequest, record: CatalogSet, slot: Int?) -> Team {
        var result = request.team
        let member = Member(id: request.incomingID, set: record.set)
        if let slot { result.members[slot] = member } else { result.members.append(member) }
        return result
    }

    private static func precedes(_ lhs: Recommendation, _ rhs: Recommendation) -> Bool {
        if lhs.score.quarterPoints != rhs.score.quarterPoints { return lhs.score.quarterPoints > rhs.score.quarterPoints }
        if lhs.score.lostSoleProviders != rhs.score.lostSoleProviders {
            return lhs.score.lostSoleProviders < rhs.score.lostSoleProviders
        }
        if lhs.speciesID != rhs.speciesID { return lhs.speciesID < rhs.speciesID }
        if lhs.incoming.id != rhs.incoming.id { return lhs.incoming.id < rhs.incoming.id }
        return (lhs.outgoingID?.uuidString ?? "") < (rhs.outgoingID?.uuidString ?? "")
    }
}
