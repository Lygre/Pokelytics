import PokelyticsCore
import SwiftUI

extension RecommendationEvidence {
    var assumptions: String {
        switch self {
        case .typesOnly:
            "Uses the starting form’s base typing. Ability, item and field effects and Terastallization are excluded."
        case .starter:
            "Starter builds are grouped by role. Team scoring begins with your first member."
        case .knownMoves, .complete:
            TeamAnalyzer.assumptions
        }
    }

    var explanation: String {
        switch self {
        case .typesOnly:
            "Only defensive matchups count. Equip a move to include coverage and team roles."
        case .knownMoves:
            "Only equipped moves count toward coverage and roles. Unfinished sets may supply more."
        case .starter:
            "Choose a starter to see how teammates fit."
        case .complete:
            "Scores include defensive matchups, attacking coverage and utility roles."
        }
    }
}

extension SearchReport {
    var firstRepairID: UUID? { readiness.blocking.compactMap(\.memberID).first }

    var pendingSummary: String? {
        let pending = readiness.pending
        guard !pending.isEmpty else { return nil }
        let ids = Set(pending.compactMap(\.memberID))
        guard ids.count == 1, let id = ids.first, let name = baseline.names[id] else {
            return "Set details pending for \(ids.count) members"
        }
        return "\(name) · Review " + pending.map(\.field).formatted(.list(type: .and))
    }
}

extension Recommendation {
    /// Only use scored evidence. In particular, an incoming set's move list
    /// can be inspected in a types-only preview but cannot explain its rank.
    func reason(in catalog: Catalog) -> String {
        if isStarter { return incoming.purpose }
        let benefit: String?
        if let gain = score.strongestGain {
            switch (gain.before, gain.after) {
            case (.defense, .defense):
                benefit = defensiveBenefit(gain)
            case let (.coverage(old), .coverage(new)):
                let type = gain.type?.rawValue.capitalized ?? ""
                let qualifier = displayEvidence.isProvisional ? "confirmed " : ""
                if old.count >= new.count { benefit = "Adds \(qualifier)super-effective STAB against \(type)." }
                else if old.count > 0 { benefit = "Adds another \(qualifier)attacker against \(type)." }
                else { benefit = "Adds \(qualifier)coverage against \(type)." }
            case (.role, .role):
                let role = gain.role?.label.lowercased() ?? "utility"
                let source = gain.after.moves.values.flatMap { $0 }.sorted().first
                let move = source.flatMap { catalog.moves[$0]?.name }
                let qualifier = displayEvidence.isProvisional ? "confirmed " : ""
                benefit = "Adds \(qualifier)\(role)" + (move.map { " with \($0)." } ?? ".")
            default: benefit = nil
            }
        } else {
            benefit = score.gains.first
        }

        let cost: String?
        if let loss = score.strongestLoss, let type = loss.type?.rawValue.capitalized,
           case .defense(let old) = loss.before, case .defense(let new) = loss.after {
            cost = new.weak > old.weak ? "Adds a weakness to \(type)." : "Raises \(type) risk."
        } else {
            cost = score.warnings.first
        }
        let reason = [benefit, cost].compactMap { $0 }.joined(separator: " ")
        return reason.isEmpty ? "The assessed score stays the same." : reason
    }

    /// When defensive gains tie, highlight a new immunity and a resistance
    /// covering the biggest starting risk. This only affects the wording.
    private func defensiveBenefit(_ gain: Contribution) -> String {
        var immunity: String?
        var resistance: (type: String, risk: Int)?
        for change in score.contributions where change.quarterPoints == gain.quarterPoints {
            guard let type = change.type?.rawValue.capitalized,
                  case let .defense(old) = change.before, case let .defense(new) = change.after else { continue }
            if new.immune > old.immune && immunity == nil { immunity = type }
            if new.resistant > old.resistant && old.risk > (resistance?.risk ?? -1) {
                resistance = (type, old.risk)
            }
        }
        if let immunity, let resistance { return "Immune to \(immunity) and resists \(resistance.type)." }
        if let immunity { return "Immune to \(immunity)." }
        if let resistance { return "Resists \(resistance.type)." }
        let type = gain.type?.rawValue.capitalized ?? ""
        if case let .defense(old) = gain.before, case let .defense(new) = gain.after,
           old.weak > new.weak {
            return "\(type) weaknesses fall from \(old.weak) to \(new.weak)."
        }
        return "Reduces a fourfold weakness to \(type)."
    }
}

/// A partial ranking and a blocked search can both have unfinished sets.
/// Keep field-level advice available without pushing the first result offscreen.
struct RecommendationGuidance: View {
    let report: SearchReport
    let workspace: Workspace

    var body: some View {
        let readiness = report.readiness
        if readiness.displayEvidence.isProvisional && (readiness.blocking.isEmpty || !report.ranked.isEmpty) {
            VStack(alignment: .leading, spacing: 4) {
                Text(readiness.displayEvidence.label).font(.headline)
                Text(readiness.displayEvidence.explanation).font(.subheadline)
            }
        }
        if !readiness.blocking.isEmpty {
            ForEach(readiness.blocking, id: \.self) { issue in
                guidance(issue)
            }
            if report.firstRepairID == nil {
                if !workspace.needsCatalogReview, let first = workspace.team.members.first,
                   workspace.team.members.allSatisfy(\.locked) {
                    Button("Edit a member to unlock swaps") { workspace.editMember(first.id) }
                } else {
                    Button("Review in Builder") { workspace.destination = .builder }
                }
            }
        }
        if let summary = report.pendingSummary {
            DisclosureGroup(summary) {
                ForEach(readiness.pending, id: \.self) { issue in guidance(issue) }
            }
        }
    }

    @ViewBuilder private func guidance(_ issue: ValidationIssue) -> some View {
        if let id = issue.memberID, let name = report.baseline.names[id] {
            Button {
                workspace.editMember(id)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Label("Edit \(name) · \(issue.field)", systemImage: "pencil")
                    Text(issue.message).font(.subheadline).foregroundStyle(Color.primary)
                }
                .frame(minHeight: 44)
            }
        } else {
            Text(issue.message)
        }
    }
}
