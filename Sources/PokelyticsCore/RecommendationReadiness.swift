import Foundation

/// The comparison uses the same evidence for every action, even when one
/// proposed swap would remove the last incomplete set.
public enum RecommendationEvidence: String, Sendable {
    case starter, typesOnly, knownMoves, complete

    public var label: String {
        switch self {
        case .starter: "Starter sets"
        case .typesOnly: "Provisional · Types only"
        case .knownMoves: "Provisional · Known moves"
        case .complete: "Complete sets"
        }
    }

    public var isProvisional: Bool { self == .typesOnly || self == .knownMoves }

    public var metrics: Set<ScoreMetric> {
        switch self {
        case .starter: []
        case .typesOnly: [.defense]
        case .knownMoves, .complete: [.defense, .coverage, .role]
        }
    }
}

/// Separate information that can arrive later from problems that must be
/// resolved. The validator remains strict for export and other search modes.
public struct RecommendationReadiness: Equatable, Sendable {
    public let evidence: RecommendationEvidence
    /// Short sets are legal. Use this tier only for the UI, never for search or learning.
    public let displayEvidence: RecommendationEvidence
    public let pending: [ValidationIssue]
    public let blocking: [ValidationIssue]

    init(request: RecommendationRequest, catalog: Catalog, roster: [(UUID, MemberFeatures)]) {
        let team = request.team
        var pending: [ValidationIssue] = [], blocking: [ValidationIssue] = []
        func block(_ field: String, _ message: String) {
            blocking.append(ValidationIssue(kind: .general, severity: .error, memberID: nil,
                                            field: field, message: message, moveIndex: nil))
        }
        if team.catalogRevision != catalog.revision {
            block("Catalog", "Review the team against the current catalog revision.")
        }
        switch request.mode {
        case .add where team.members.count >= 6: block("Team", "All six slots are filled. Choose Swap.")
        case .swap where team.members.isEmpty: block("Team", "Add a starter before choosing Swap.")
        case .swap where team.members.allSatisfy(\.locked): block("Locks", "All slots are locked.")
        default: break
        }
        for issue in TeamValidator.issues(team, catalog: catalog) where issue.severity != .warning {
            // Empty teams are valid starter requests.
            if team.members.isEmpty && issue.severity == .incomplete { continue }
            if case .pending = issue.kind, issue.severity == .incomplete, issue.memberID != nil {
                pending.append(issue)
            } else {
                blocking.append(issue)
            }
        }
        // The validator can recognize a species even if its typing is missing.
        // Never compare against assumed neutral matchups in that case.
        for (id, features) in roster where features.incoming.count != PokeType.allCases.count {
            guard !blocking.contains(where: { $0.memberID == id && $0.kind == .unresolvedSpecies }) else { continue }
            blocking.append(ValidationIssue(kind: .unresolvedSpecies, severity: .error, memberID: id,
                field: "Species", message: "Choose a form with known base typing.", moveIndex: nil))
        }

        self.pending = pending
        self.blocking = blocking
        if team.members.isEmpty {
            evidence = .starter
        } else if pending.isEmpty && blocking.allSatisfy({ $0.memberID == nil }) {
            evidence = .complete
        } else {
            let equipped = team.members.contains { member in
                member.set.moves.contains { catalog.moves[catalog.resolve($0)] != nil }
            }
            evidence = equipped ? .knownMoves : .typesOnly
        }
        displayEvidence = evidence == .complete && team.members.contains { $0.set.moves.count != 4 }
            ? .knownMoves : evidence
    }

    /// A swap may repair e.g. a species clause violation. Unknown moves or
    /// typing would make the starting point unreliable for every comparison.
    func canEvaluate(_ mode: ActionMode) -> Bool {
        blocking.allSatisfy {
            mode == .swap && $0.memberID != nil && $0.kind != .unresolvedMove && $0.kind != .unresolvedSpecies
        }
    }

    func diagnostics(for baseline: TeamSnapshot) -> String {
        if let global = blocking.first(where: { $0.memberID == nil }) { return global.message }
        var lines = baseline.missing
        for issue in blocking + pending {
            // The analyzer already names unresolved fields and empty moves.
            switch issue.kind {
            case .unresolvedMove, .unresolvedSpecies, .pending(.moves): continue
            default: break
            }
            let name = issue.memberID.flatMap { baseline.names[$0] } ?? "Team"
            lines.append("\(name) · \(issue.message)")
        }
        return lines.joined(separator: "\n")
    }

    /// The proposed team retains existing members verbatim. Only those members
    /// may still need the exact same fields, never the incoming build.
    func permits(_ issue: ValidationIssue, incomingID: UUID) -> Bool {
        permits(issue, incomingIDs: [incomingID])
    }

    func permits(_ issue: ValidationIssue, incomingIDs: Set<UUID>) -> Bool {
        guard issue.severity == .incomplete, let id = issue.memberID, !incomingIDs.contains(id) else { return false }
        return pending.contains(issue)
    }
}
