import Foundation

public typealias EditMetric = AnalysisIntent

public struct EditGoal: Hashable, Sendable {
    public let metric: EditMetric
    public let desired: Int
    public let memberID: UUID?

    public init(metric: EditMetric, desired: Int, memberID: UUID? = nil) {
        self.metric = metric
        self.desired = desired
        self.memberID = memberID
    }

    public var decreasing: Bool {
        if case .weakness = metric { return true }
        return false
    }

    public func gap(_ count: Int) -> Int {
        max(0, decreasing ? count - desired : desired - count)
    }
}

public struct EditRequest: Identifiable, Sendable {
    public let id = UUID()
    public let team: Team
    public let analysisRevision = AnalysisContext.version
    public let context: AnalysisContext
    public let goal: EditGoal
    public let constraints: [EditGoal]
    public let requiredMatchupTests: Set<UUID>
    public let protected: [UUID: Set<EditField>]
    public let allowed: Set<EditKind>
    public let profile: ScoringProfile
    /// Optional per-member move preferences also bound the exact enumeration oracle.
    public let movePool: [UUID: Set<String>]
    public var catalogRevision: String { team.catalogRevision }

    public init(team: Team, goal: EditGoal, context: AnalysisContext = .init(), constraints: [EditGoal] = [],
                protected: [UUID: Set<EditField>] = [:], allowed: Set<EditKind> = Set(EditKind.allCases),
                profile: ScoringProfile = .init(), movePool: [UUID: Set<String>] = [:],
                requiredMatchupTests: Set<UUID> = []) {
        self.team = team
        self.goal = goal
        self.constraints = constraints
        self.requiredMatchupTests = requiredMatchupTests
        self.protected = protected
        self.allowed = allowed
        self.profile = profile
        self.movePool = movePool
        // Put required opponents first. If more than six are required, validation fails closed.
        let required = ([goal] + constraints).compactMap { goal -> ThreatTarget? in
            if case .attackers(let target) = goal.metric { return target }
            return nil
        }
        self.context = AnalysisContext(scenario: context.scenario, targets: required + context.targets,
                                       benchmark: context.benchmark)
    }

    var objectives: [EditGoal] { [goal] + constraints }

    /// A protected Speed benchmark can be the only reason to try a nature
    /// outside the species' catalog builds.
    var needsSpeedAlternatives: Bool {
        if objectives.contains(where: { if case .speed = $0.metric { true } else { false } }) { return true }
        guard !requiredMatchupTests.isEmpty else { return false }
        return team.allMatchupTests.contains { test in
            requiredMatchupTests.contains(test.id) && (test.rule.kind == .speed || test.rule.kind == .endgame
                || (test.rule.kind == .answers && test.rule.standard == .fasterKO))
        }
    }

    func permits(_ edit: MemberEdit, catalog: Catalog) -> Bool {
        edit.fields.isDisjoint(with: protected[edit.memberID] ?? []) && edit.fields.allSatisfy { field in
            guard allowed.contains(field.kind) else { return false }
            guard case let .move(i) = field, let pool = movePool[edit.memberID] else { return true }
            return pool.contains { catalog.resolve($0) == catalog.resolve(edit.proposed.moves[i]) }
        }
    }

    func validate(catalog: Catalog) throws {
        guard catalogRevision == catalog.revision, analysisRevision == AnalysisContext.version else {
            throw EditError.review
        }
        if let issue = TeamValidator.issues(team, catalog: catalog).first(where: { $0.severity != .warning }) {
            throw EditError.invalid(issue.message)
        }
        let ids = Set(team.members.map(\.id))
        guard Set(protected.keys).isSubset(of: ids), Set(movePool.keys).isSubset(of: ids) else { throw EditError.stale }
        for condition in objectives {
            let limit = condition.memberID == nil ? team.members.count : 1
            guard (0...limit).contains(condition.desired), condition.memberID.map(ids.contains) ?? true else {
                throw EditError.invalid("Check the target count and selected member.")
            }
            switch condition.metric {
            case .speed(let speed) where !(1...10000).contains(speed):
                throw EditError.invalid("Enter a Speed benchmark between 1 and 10,000.")
            case .attackers(let target) where !context.targets.contains(target):
                throw EditError.invalid("Use at most six distinct targets.")
            default: break
            }
        }
    }
}

public enum EditError: LocalizedError {
    case review, stale, invalid(String)
    public var errorDescription: String? {
        switch self {
        case .review: "Review this team against the current catalog first."
        case .stale: "The team or request changed. Run the search again."
        case .invalid(let reason): reason
        }
    }
}
