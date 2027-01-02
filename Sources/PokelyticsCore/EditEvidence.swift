import Foundation

public extension EditGoal {
    func count(in report: TeamReport) -> Int {
        func selected(_ id: UUID) -> Bool { memberID == nil || memberID == id }
        switch metric {
        case .attackers(let target):
            return report.threats[target]?.attackerIDs.filter(selected).count ?? 0
        case .resistance(let type):
            return report.defense[type]?.multipliers.filter { selected($0.key) && $0.value < 1 }.count ?? 0
        case .weakness(let type):
            return report.defense[type]?.multipliers.filter { selected($0.key) && $0.value > 1 }.count ?? 0
        case .role(let role):
            return report.roles[role]?.keys.filter(selected).count ?? 0
        case .speed(let benchmark):
            return report.speeds.filter {
                guard selected($0.key), let speed = $0.value.effective else { return false }
                return SpeedAnalyzer.compare(speed, benchmark, trickRoom: report.context.scenario.trickRoom) == .earlier
            }.count
        }
    }

    func label(catalog: Catalog, trickRoom: Bool = false) -> String {
        switch metric {
        case .attackers(let target): "Attackers against " + target.name(catalog: catalog)
        case .resistance(let type): type.rawValue.capitalized + " resistances or immunities"
        case .weakness(let type): type.rawValue.capitalized + " weaknesses"
        case .role(let role): role.label
        case .speed(let threshold): trickRoom ? "Move before \(threshold) Speed in Trick Room" : "Move before \(threshold) Speed"
        }
    }
}

public struct EditPlan: Identifiable, Sendable {
    public let requestID: UUID
    public let edits: [MemberEdit]
    public let before, after: TeamReport
    public let beforeCount, afterCount: Int
    public let score: ScoreBreakdown
    public let warnings: [String]
    public let validation = ValidationStatus.local
    public var id: String { edits.map(\.key).sorted().joined(separator: ";") }
    public var fieldCount: Int { edits.reduce(0) { $0 + $1.fields.count } }
}

public struct EditReport: Sendable {
    public let requestID: UUID
    public let baseline: TeamReport
    public let results, partials: [EditPlan]
    public let rejected: [String: Int]
    public let progress: SearchProgress
    public let limits: String
    public var limited: Bool { progress.pruned > 0 }
}

public struct SearchProgress: Sendable {
    public internal(set) var phase = "Generating edits"
    public internal(set) var generated = 0
    public internal(set) var shortlisted = 0
    public internal(set) var evaluated = 0
    public internal(set) var pruned = 0
    public internal(set) var depth = 0
    public internal(set) var members = 0
    public internal(set) var composed = 0
    public internal(set) var firstResultSeconds: Double?
    public init() {}
}
