import Foundation

public struct AttackDistribution: Equatable, Sendable {
    public let physical, special: [String]
}

/// An immutable, revision-bound report. Contextual data never changes the
/// legacy ledger, including when a Tera choice is active.
public struct TeamReport: Equatable, Sendable {
    public let team: Team
    public let context: AnalysisContext
    public let catalogRevision, analysisVersion: String
    public let base: TeamSnapshot
    public let defense: [PokeType: DefenseEvidence]
    public let hits: [PokeType: [UUID: HitEvidence]]
    public let roles: [TeamRole: [UUID: [RoleEvidence]]]
    public let threats: [ThreatTarget: ThreatReport]
    public let speeds: [UUID: SpeedLine]
    public let opponentSpeeds: [ThreatTarget: SpeedLine]
    public let attacks: [UUID: AttackDistribution]
    public let limitations: [String]
    public let canSearch: Bool

    public var earlier: Set<UUID> {
        guard let benchmark = context.benchmark else { return [] }
        return Set(speeds.compactMap { id, line in
            guard let value = line.effective else { return nil }
            return SpeedAnalyzer.compare(value, benchmark, trickRoom: context.scenario.trickRoom) == .earlier ? id : nil
        })
    }

    public static func make(team: Team, context: AnalysisContext = .init(), catalog: Catalog) -> TeamReport {
        let scenario = context.scenario
        let compiled = team.members.map { ($0.id, TeamAnalyzer.compile($0.set, catalog: catalog)) }
        let base = TeamAnalyzer.analyze(compiled)
        var hits: [PokeType: [UUID: HitEvidence]] = [:]
        var roles: [TeamRole: [UUID: [RoleEvidence]]] = [:]
        var speeds: [UUID: SpeedLine] = [:], opponentSpeeds: [ThreatTarget: SpeedLine] = [:]
        var distribution: [UUID: AttackDistribution] = [:]
        var threats: [ThreatTarget: ThreatReport] = [:]
        var blocked: [String] = []
        var notes = base.missing

        if let choice = scenario.tera, base.names[choice.memberID] == nil {
            blocked.append("Re-select the Tera member.")
        }
        if scenario.tera?.type == .stellar || scenario.opposingTera == .stellar {
            blocked.append("Reset Stellar before searching. Its offensive bonuses depend on prior turns.")
        }
        if scenario.opposingTera != nil {
            let selected = scenario.opponent ?? (context.targets.count == 1 ? context.targets.first : nil)
            if selected.map({ context.targets.contains($0) && $0.knownSet(catalog: catalog) != nil }) != true {
                blocked.append("Choose a single known opposing set for the Tera preview.")
            }
        }
        for (member, (_, features)) in zip(team.members, compiled) {
            let id = member.id, set = member.set
            let profile = BattleProfile(set: set, types: catalog.effectiveSpecies(for: set)?.types ?? [],
                                        tera: scenario.tera?.memberID == id ? scenario.tera?.type : nil,
                                        scenario: scenario, catalog: catalog)
            notes += profile.limits
            if profile.types.isEmpty { blocked.append("Review \(features.name)’s typing.") }
            if scenario.withAbilities, profile.ability == nil, profile.tera == nil {
                notes.append("\(features.name) has no confirmed ability. Showing base typing.")
            }
            for type in PokeType.allCases {
                hits[type, default: [:]][id] = MatchupResolver.resolve(attack: AttackInput(type: type),
                                                                       defender: profile.defender, catalog: catalog)
            }
            let evidence = RoleEvidence.collect(set: set, base: features.utility, ability: profile.ability, catalog: catalog)
            for (role, sources) in evidence { roles[role, default: [:]][id] = sources }
            let moves = set.moves.compactMap { catalog.moves[catalog.resolve($0)] }
            distribution[id] = AttackDistribution(physical: moves.filter { $0.category == .physical }.map(\.id),
                                                   special: moves.filter { $0.category == .special }.map(\.id))
            let modifiers = scenario.speed[id] ?? .init()
            let line = SpeedAnalyzer.line(set: set, modifiers: modifiers, tera: profile.tera,
                                          withAbilities: scenario.withAbilities, catalog: catalog)
            speeds[id] = line
            if modifiers != .init(), line.effective == nil { blocked += line.limitations }
        }
        let defense = Dictionary(uniqueKeysWithValues: PokeType.allCases.map { type in
            (type, DefenseEvidence(multipliers: hits[type]?.compactMapValues(\.effective) ?? [:]))
        })
        for target in context.targets {
            let threat = ThreatAnalyzer.report(team: team, target: target, scenario: scenario, catalog: catalog)
            threats[target] = threat
            if !threat.available { blocked.append("Review the unavailable target \(threat.name).") }
            if let set = threat.set {
                let modifiers = scenario.opponent == target ? scenario.opponentSpeed : .init()
                let active = scenario.opponent == target || scenario.opponent == nil
                let line = SpeedAnalyzer.line(set: set, modifiers: modifiers, tera: active ? scenario.opposingTera : nil,
                                              withAbilities: scenario.withAbilities, catalog: catalog)
                opponentSpeeds[target] = line
                if modifiers != .init(), line.effective == nil { blocked += line.limitations }
            }
        }
        return TeamReport(team: team, context: context, catalogRevision: catalog.revision,
                          analysisVersion: AnalysisContext.version, base: base, defense: defense, hits: hits,
                          roles: roles, threats: threats, speeds: speeds, opponentSpeeds: opponentSpeeds,
                          attacks: distribution, limitations: notes + blocked, canSearch: blocked.isEmpty)
    }
}
