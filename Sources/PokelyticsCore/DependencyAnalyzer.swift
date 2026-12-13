import Foundation

public struct ProviderChange: Equatable, Sendable {
    public let intent: AnalysisIntent
    public let original, remaining: Set<UUID>
    public let incomplete: Bool
    public var lastProvider: Bool { !incomplete && remaining.isEmpty }
}

public struct DependencyDelta: Equatable, Sendable {
    public let before, after: TeamReport
    public let losses: [ProviderChange]
    public let removedOverrides: Bool
    public let fewerWeaknesses: [PokeType]
}

public enum DependencyAnalyzer {
    public static func bench(_ id: UUID, in team: Team, context: AnalysisContext = .init(), catalog: Catalog) -> DependencyDelta {
        let original = TeamReport.make(team: team, context: context, catalog: catalog)
        var remaining = team
        remaining.members.removeAll { $0.id == id }
        let old = context.scenario
        var modifiers = old.speed
        modifiers[id] = nil
        let scenario = AnalysisScenario(withAbilities: old.withAbilities,
                                        tera: old.tera?.memberID == id ? nil : old.tera, opposingTera: old.opposingTera,
                                        speed: modifiers, trickRoom: old.trickRoom, opponent: old.opponent,
                                        opponentSpeed: old.opponentSpeed)
        let next = AnalysisContext(scenario: scenario, targets: context.targets, benchmark: context.benchmark)
        let after = TeamReport.make(team: remaining, context: next, catalog: catalog)
        var changes: [ProviderChange] = []
        func change(_ intent: AnalysisIntent, _ before: Set<UUID>, _ now: Set<UUID>, partial: Bool) {
            guard before.count > now.count else { return }
            changes.append(ProviderChange(intent: intent, original: before, remaining: now, incomplete: partial))
        }
        for role in TeamRole.allCases {
            change(.role(role), Set((original.roles[role] ?? [:]).keys), Set((after.roles[role] ?? [:]).keys),
                   partial: !after.base.missing.isEmpty)
        }
        for target in context.targets {
            guard let first = original.threats[target], let second = after.threats[target] else { continue }
            change(.attackers(target), first.attackerIDs, second.attackerIDs, partial: !second.unknownIDs.isEmpty)
        }
        if let threshold = context.benchmark {
            change(.speed(threshold), original.earlier, after.earlier, partial: after.speeds.values.contains { $0.effective == nil })
        }
        var fewer: [PokeType] = []
        for type in PokeType.allCases {
            guard let first = original.defense[type], let second = after.defense[type] else { continue }
            change(.resistance(type), Set(first.multipliers.filter { $0.value < 1 }.keys),
                   Set(second.multipliers.filter { $0.value < 1 }.keys), partial: second.multipliers.count < remaining.members.count)
            if second.weak < first.weak { fewer.append(type) }
        }
        // Stable within each group. A removed weakness is never credited as a new resistance.
        return DependencyDelta(before: original, after: after,
                               losses: changes.sorted { $0.remaining.count < $1.remaining.count },
                               removedOverrides: old != scenario, fewerWeaknesses: fewer)
    }
}
