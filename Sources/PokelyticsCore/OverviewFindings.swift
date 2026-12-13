import Foundation

public enum FindingRoute: Hashable, Sendable {
    case edit(UUID?), threat(ThreatTarget), dependencies(UUID?), defense(PokeType), speed
}

public struct Finding: Identifiable, Equatable, Sendable {
    public let id, title, evidence: String
    public let severity: Int
    public let route: FindingRoute
    public let intent: AnalysisIntent?
    public let protecting: Set<UUID>
    fileprivate let rank, affected: Int
}

public enum OverviewFindings {
    public static func make(report: TeamReport, issues: [ValidationIssue]) -> [Finding] {
        guard !report.team.members.isEmpty else { return [] }
        let names = report.base.names
        var findings: [Finding] = []
        func append(_ id: String, _ title: String, _ evidence: String, rank: Int, severity: Int,
                    count: Int = 1, route: FindingRoute, intent: AnalysisIntent? = nil, protect: Set<UUID> = []) {
            findings.append(Finding(id: id, title: title, evidence: evidence, severity: severity, route: route,
                                    intent: intent, protecting: protect, rank: rank, affected: count))
        }
        for issue in issues where issue.severity != .warning {
            let name = issue.memberID.flatMap { names[$0] } ?? "Team"
            append("check-\(issue.memberID?.uuidString ?? "team")-\(issue.field)",
                   "\(name) · \(issue.field)", issue.message, rank: 0, severity: issue.severity == .error ? 2 : 1,
                   route: .edit(issue.memberID))
        }
        for target in report.context.targets {
            guard let threat = report.threats[target], threat.attackerIDs.count <= 1 else { continue }
            let providers = threat.attackerIDs
            let description: String
            if !threat.available { description = "Unavailable in this catalog. Review this pin." }
            else if let id = providers.first, let name = names[id] {
                description = "\(name) is the only confirmed super-effective attacker."
            } else { description = "No confirmed super-effective attacker." }
            let unknown = threat.unknownIDs.isEmpty ? "" : " \(threat.unknownIDs.count) unresolved."
            append("pin-\(target.stableKey)", threat.name, description + unknown, rank: 1,
                   severity: providers.isEmpty ? 2 : 1, count: names.count - providers.count,
                   route: .threat(target), intent: threat.available ? .attackers(target) : nil, protect: providers)
        }
        if let threshold = report.context.benchmark, report.earlier.count <= 1 {
            let phrase = report.context.scenario.trickRoom ? "below" : "above"
            append("speed-\(threshold)", "Speed · \(threshold)", "\(report.earlier.count) confirmed \(phrase) this benchmark.",
                   rank: 1, severity: report.earlier.isEmpty ? 2 : 1, route: .speed, intent: .speed(threshold), protect: report.earlier)
        }
        // Missing optional specialist roles are not findings by themselves.
        for role in TeamRole.allCases {
            let providers = Set((report.roles[role] ?? [:]).keys)
            let essential = role == .hazardRemoval || role == .hazards
            guard providers.count == 1 || (providers.isEmpty && essential && report.base.missing.isEmpty && names.count == 6) else { continue }
            let detail = providers.first.flatMap { names[$0] }.map { "Only \($0) provides this role." } ?? "No confirmed provider."
            append("role-\(role.rawValue)", role.label, detail, rank: 2,
                   severity: (essential ? 3 : 0) + (providers.isEmpty ? 2 : 1),
                   route: .dependencies(providers.first), intent: .role(role), protect: providers)
        }
        for type in PokeType.allCases {
            guard let row = report.defense[type], row.weak >= 2 else { continue }
            let label = type.rawValue.capitalized
            append("weak-\(type.rawValue)", "\(label) · \(row.weak) weak",
                   "\(row.resistant) resistant and \(row.immune) immune.", rank: 3, severity: row.risk,
                   count: row.weak, route: .defense(type), intent: .weakness(type))
        }
        let tiers = Dictionary(grouping: report.speeds.values.compactMap(\.effective), by: { $0 })
        for (speed, tier) in tiers where tier.count > 1 {
            append("tie-\(speed)", "Speed tie · \(speed)", "\(tier.count) teammates share this Speed at equal priority.",
                   rank: 4, severity: 1, count: tier.count, route: .speed, intent: .speed(speed))
        }
        findings.sort { left, right in
            if left.rank != right.rank { return left.rank < right.rank }
            if left.severity != right.severity { return left.severity > right.severity }
            if left.affected != right.affected { return left.affected > right.affected }
            return left.id < right.id
        }
        var seen = Set<String>()
        return Array(findings.filter { seen.insert($0.id).inserted }.prefix(3))
    }
}

private extension ThreatTarget {
    var stableKey: String {
        switch self {
        case .species(let id): return "species-" + Catalog.canonicalID(id)
        case .template(let id): return "template-" + id
        case .types(let types): return "types-" + types.map(\.rawValue).sorted().joined(separator: "-")
        case .set(var set):
            set.explicitEVStats = nil
            set.explicitIVStats = nil
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return "paste-" + ((try? encoder.encode(set))?.base64EncodedString() ?? set.species)
        }
    }
}
