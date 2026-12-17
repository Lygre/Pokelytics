import Foundation

/// Weights are whole points. Coverage is independently evaluated in exact quarter-points.
public struct ScoringProfile: Equatable, Sendable {
    public static let version = 1
    public var typeWeights: [PokeType: Int]
    public var roleWeights: [UtilityRole: Int]
    public init(typeWeights: [PokeType: Int] = [:], roleWeights: [UtilityRole: Int] = [:]) {
        self.typeWeights = typeWeights
        self.roleWeights = roleWeights
    }
    public func weight(for type: PokeType) -> Int { typeWeights[type] ?? 1 }
    public func weight(for role: UtilityRole) -> Int {
        if let priority = roleWeights[role] { return priority }
        switch role {
        case .hazardRemoval: return 4
        case .hazards: return 3
        default: return 0
        }
    }
}

public enum ScoreMetric: String, CaseIterable, Sendable { case defense, coverage, role }

public enum MetricEvidence: Equatable, Sendable {
    case defense(DefenseEvidence)
    case coverage(OffenseEvidence)
    case role([UUID: [String]])

    public var providers: [UUID] {
        let keys: [UUID]
        switch self {
        case .defense(let evidence): keys = Array(evidence.multipliers.keys)
        case .coverage(let evidence): keys = Array(evidence.moves.keys)
        case .role(let moves): keys = Array(moves.keys)
        }
        return keys.sorted { $0.uuidString < $1.uuidString }
    }
    public var moves: [UUID: [String]] {
        switch self {
        case .defense: [:]
        case .coverage(let evidence): evidence.moves
        case .role(let moves): moves
        }
    }
    public var summary: String {
        switch self {
        case .defense(let evidence):
            return "\(evidence.weak) weak, \(evidence.resistant) resistant, \(evidence.immune) immune (risk \(evidence.risk))"
        case .coverage(let evidence):
            let stab = evidence.stabMoves.isEmpty ? "no STAB" : "with STAB"
            return "\(evidence.count) attacker\(evidence.count == 1 ? "" : "s"), \(stab)"
        case .role(let moves):
            return "\(moves.count) provider\(moves.count == 1 ? "" : "s")"
        }
    }
}

public struct Contribution: Equatable, Sendable {
    public let metric: ScoreMetric
    public let type: PokeType?
    public let role: UtilityRole?
    public let before, after: MetricEvidence
    public let quarterPoints: Int
    public var label: String { role?.label ?? "\(type?.rawValue.capitalized ?? "") \(metric.rawValue)" }
    public var explanation: String { "\(label) · \(before.summary) → \(after.summary)" }
}

/// A concrete benefit or trade-off can differ from the net score. Losing a
/// backup attacker, for example, can be offset by gaining STAB on the same type.
public struct ScoreNote: Equatable, Sendable {
    public enum Direction: Sendable { case gain, loss }
    public let metric: ScoreMetric
    public let direction: Direction
    public let text: String
}

public struct ScoreBreakdown: Equatable, Sendable {
    public let contributions: [Contribution]
    public let warningNotes: [ScoreNote]
    public let lostSoleProviders: Int
    public var quarterPoints: Int { contributions.reduce(0) { $0 + $1.quarterPoints } }
    public var warnings: [String] { warningNotes.map(\.text) }
    public var gains: [String] { gainNotes.map(\.text) }

    /// Derive benefits from the scored evidence, including first-time roles with
    /// zero weight. Neutral provider substitutions are still visible in detail.
    public var gainNotes: [ScoreNote] {
        contributions.compactMap { change in
            func gain(_ text: String) -> ScoreNote {
                ScoreNote(metric: change.metric, direction: .gain, text: text)
            }
            switch (change.before, change.after) {
            case let (.defense(before), .defense(after)):
                guard let type = change.type?.rawValue.capitalized else { return nil }
                if before.weak > after.weak {
                    return gain("\(type) weaknesses fall from \(before.weak) to \(after.weak).")
                }
                if before.resistant + before.immune == 0, after.resistant + after.immune > 0 {
                    return gain("Adds the first \(after.immune > 0 ? "immunity" : "resistance") to \(type).")
                }
            case let (.coverage(before), .coverage(after)):
                guard let type = change.type?.rawValue.capitalized else { return nil }
                if before.count == 0, after.count > 0 {
                    return gain("Gains super-effective coverage against \(type).")
                }
            case let (.role(before), .role(after)):
                if before.isEmpty, !after.isEmpty, let role = change.role {
                    return gain("Gains \(role.label.lowercased()).")
                }
            default: break
            }
            return nil
        }
    }

    public var strongestGain: Contribution? {
        contributions.lazy.filter { $0.quarterPoints > 0 }.max { $0.quarterPoints < $1.quarterPoints }
    }
    public var strongestLoss: Contribution? {
        contributions.lazy.filter { $0.quarterPoints < 0 }.min { $0.quarterPoints < $1.quarterPoints }
    }

    public func quarterPoints(for metric: ScoreMetric) -> Int {
        contributions.lazy.filter { $0.metric == metric }.reduce(0) { $0 + $1.quarterPoints }
    }
}

public enum TeamScorer {
    public static func compare(before: TeamSnapshot, after: TeamSnapshot,
                               profile: ScoringProfile = ScoringProfile()) -> ScoreBreakdown {
        var contributions: [Contribution] = [], warnings: [ScoreNote] = []
        func warn(_ metric: ScoreMetric, _ text: String) {
            warnings.append(ScoreNote(metric: metric, direction: .loss, text: text))
        }
        var soleLosses = 0
        for type in PokeType.allCases {
            let name = type.rawValue.capitalized
            if let old = before.defense[type], let new = after.defense[type], old != new {
                contributions.append(Contribution(metric: .defense, type: type, role: nil,
                    before: .defense(old), after: .defense(new),
                    quarterPoints: (old.risk - new.risk) * profile.weight(for: type) * 4))
                if old.weak < new.weak {
                    warn(.defense, "\(name) weaknesses increase from \(old.weak) to \(new.weak).")
                }
                let oldAnswers = old.resistant + old.immune, newAnswers = new.resistant + new.immune
                if oldAnswers > 0 && newAnswers == 0 {
                    soleLosses += 1
                    warn(.defense, "Loses the last resistance or immunity to \(name).")
                } else if oldAnswers > 1 && newAnswers == 1 {
                    warn(.defense, "Only one resistance or immunity to \(name) remains.")
                }
            }
            if let old = before.offense[type], let new = after.offense[type], old != new {
                contributions.append(Contribution(metric: .coverage, type: type, role: nil,
                    before: .coverage(old), after: .coverage(new),
                    quarterPoints: new.quarterPoints - old.quarterPoints))
                if old.count > 0 && new.count == 0 {
                    soleLosses += 1
                    warn(.coverage, "Loses the only super-effective coverage against \(name).")
                } else if old.count > 1 && new.count == 1 {
                    warn(.coverage, "Loses backup coverage against \(name).")
                }
                if !old.stabMoves.isEmpty && new.stabMoves.isEmpty {
                    warn(.coverage, "Loses super-effective STAB against \(name).")
                }
            }
        }
        for role in UtilityRole.allCases {
            let old = before.roles[role] ?? [:], new = after.roles[role] ?? [:]
            guard old != new else { continue }
            let presenceChange = (new.isEmpty ? 0 : 1) - (old.isEmpty ? 0 : 1)
            contributions.append(Contribution(metric: .role, type: nil, role: role,
                before: .role(old), after: .role(new),
                quarterPoints: presenceChange * profile.weight(for: role) * 4))
            if !old.isEmpty && new.isEmpty {
                soleLosses += 1
                warn(.role, "Loses the last provider of \(role.label.lowercased()).")
            } else if new.count < old.count {
                warn(.role, "\(role.label) drops from \(old.count) providers to \(new.count).")
            }
        }
        return ScoreBreakdown(contributions: contributions, warningNotes: warnings, lostSoleProviders: soleLosses)
    }
}
