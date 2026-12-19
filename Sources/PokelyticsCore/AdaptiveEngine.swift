import Foundation

/// A row is valid for one frozen screen request only. Re-adapting a cached
/// solver report for a different cap, set of pins, etc. issues fresh handles.
public struct PlanHandle: Hashable, Sendable {
    public let requestID: UUID
    fileprivate let position: Int
}

public struct PlanRow: Identifiable, Sendable {
    public let id: PlanHandle
    /// Stable canonical identity for ties and deduplication. Display and apply
    /// the actual oriented sources below, never the sorted canonical key.
    public let key: String
    public let evidence: PlanEvidence
    public let quarterPoints: Int
    /// Original Standard report index, or -1 for keep current.
    public let index: Int
    public let outgoingID: UUID?
    let sources: [PlanSource]

    public var isCurrent: Bool { sources.isEmpty }
    public var incoming: [CatalogSet] { sources.map(\.record) }
    var speciesKey: [Int] { sources.map(\.number).sorted() }
    public func vector(axes: [PlanAxis]) -> PlanVector? { evidence.vector(axes: axes) }
}

public struct PlanBounds: Sendable {
    public let width, examined, skipped, cores: Int
}

public struct AdaptiveRepair: Identifiable, Sendable {
    public let id, title: String
    public let count, speciesCount: Int
    public let goals: AdaptiveGoals
}

/// A pool is independent of objectives, active questions and learned weights.
/// Only the immutable source request can reconstruct an applied roster.
public struct AdaptivePool: Sendable {
    public let requestID = UUID()
    public let readiness: RecommendationReadiness
    public let goals: AdaptiveGoals
    public let pins: [ThreatTarget]
    public let baseline: PlanEvidence
    public internal(set) var rows: [PlanRow] = []
    public internal(set) var repairs: [AdaptiveRepair] = []
    public internal(set) var redundantCaps: Set<PokeType>
    public internal(set) var message: String?
    public internal(set) var bounds: PlanBounds?
    public private(set) var threatLimitation: String?
    public private(set) var supported: [PlanAxis]
    private let team: Team
    private let resolve: @Sendable (PlanRow, Catalog) throws -> Team

    init(team: Team, context: PlanContext, original: PlanCounts, readiness: RecommendationReadiness,
         resolve: @escaping @Sendable (PlanRow, Catalog) throws -> Team) {
        self.team = team
        self.resolve = resolve
        goals = context.goals
        self.readiness = readiness
        pins = context.pins
        baseline = original.evidence(context)
        redundantCaps = Set(goals.weaknessCaps.keys)
        switch readiness.evidence {
        case .starter: supported = []
        case .typesOnly: supported = [.defense]
        case .knownMoves: supported = [.defense, .coverage, .roles]
        case .complete: supported = [.defense, .coverage, .roles, .speed]
        }
        if !pins.isEmpty {
            if context.invalidPin { threatLimitation = "Correct the target with unknown typing." }
            else if readiness.evidence != .complete { threatLimitation = "Complete the original sets to compare pinned threats." }
            else { supported.append(.threats) }
        }
    }

    mutating func append(_ sources: [PlanSource], key: String, evidence: PlanEvidence,
                         points: Int, index: Int, outgoing: UUID? = nil) {
        if evidence[.threats] == nil, supported.contains(.threats) {
            supported.removeAll { $0 == .threats }
            threatLimitation = "Unresolved attackers could change a pinned target’s total. Inspect the target and moves."
        }
        if evidence[.speed] == nil, supported.contains(.speed) {
            supported.removeAll { $0 == .speed }
        }
        rows.append(PlanRow(id: PlanHandle(requestID: requestID, position: rows.count), key: key, evidence: evidence,
                            quarterPoints: points, index: index, outgoingID: outgoing, sources: sources))
    }

    public func frontier(axes: [PlanAxis]) throws -> ParetoFrontier {
        try Task.checkCancellation()
        guard !axes.isEmpty, supported.filter(axes.contains) == axes else { throw PlanError.invalidAxes }
        return try ParetoFrontier(rows: rows, axes: axes, pins: pins.count)
    }

    public func contains(_ row: PlanRow) -> Bool {
        row.id.requestID == requestID && rows.indices.contains(row.id.position) && rows[row.id.position].id == row.id
    }

    /// The UI checks the current saved-source, favorite and edit generations.
    /// Rebuild on a temporary team and repeat the hard filters and measurements
    /// from the original evidence tier. No global solver work is needed here.
    public func proposed(_ row: PlanRow, team: Team, catalog: Catalog) throws -> Team {
        guard team == self.team, team.catalogRevision == catalog.revision, contains(row) else { throw RecommendationFailure.stale }
        let result = try resolve(row, catalog)
        let context = try PlanContext(goals, pins: pins, tier: readiness.evidence, catalog: catalog)
        let counts = PlanCounts(context.original(result))
        guard counts.meetsRequirements(context), counts.exceeds(goals.weaknessCaps).isEmpty,
              counts.evidence(context) == row.evidence else { throw RecommendationFailure.noLongerEligible }
        return result
    }

    /// A cap is redundant precisely when dropping only that cap restores no
    /// additional rows. Test all other requirements before calling this.
    mutating func acceptsCaps(_ counts: PlanCounts) -> Bool {
        let failed = counts.exceeds(goals.weaknessCaps)
        if failed.count == 1, let type = failed.first { redundantCaps.remove(type) }
        return failed.isEmpty
    }
}

public enum AdaptiveEngine {
    /// Keep Standard's report and partner indices untouched. Walk every ranked
    /// pair, including those dominated under an earlier set of constraints.
    public static func finishes(_ report: CompletionReport, goals: AdaptiveGoals,
                                pins: [ThreatTarget] = []) throws -> AdaptivePool {
        try Task.checkCancellation()
        let request = report.request, team = request.team
        guard request.constraints == goals.completion else { throw RecommendationFailure.stale }
        let context = try PlanContext(goals, pins: pins, tier: report.readiness.evidence, catalog: report.catalog)
        let original = PlanCounts(context.original(team))
        var pool = AdaptivePool(team: team, context: context, original: original, readiness: report.readiness) { row, catalog in
            var result = team
            try report.apply(report.ranked[row.index], currentRequest: request, team: &result, catalog: catalog)
            return result
        }
        var cache = [String: PlanSource]()
        func resolve(_ build: CompletionBuild) -> PlanSource {
            let record = build.source.record
            if let hit = cache[record.id] { return hit }
            let source = context.source(record, features: build.source.features, key: build.candidate.key)
            cache[record.id] = source
            return source
        }
        for (index, pair) in report.ranked.enumerated() {
            try Task.checkCancellation()
            let sources = [pair.fifth, pair.sixth].compactMap { $0.map(resolve) }
            var counts = original
            for source in sources { counts.add(source) }
            guard counts.meetsRequirements(context), pool.acceptsCaps(counts) else { continue }
            let key = sources.map(\.key).sorted().joined(separator: "|")
            pool.append(sources, key: key, evidence: counts.evidence(context), points: pair.quarterPoints, index: index)
        }
        if pool.rows.isEmpty {
            pool.message = report.message ?? "No confirmed finish meets every requirement."
            pool.redundantCaps.removeAll()
        }
        return pool
    }
}
