import Foundation
import PokelyticsCore

/// Local evidence and references never conform to Encodable. A question may
/// only select from the supported measurements on these re-checked rosters.
struct ReviewEvidence {
    static let letters = ["A", "B", "C"]
    let rows: [PlanRow]
    let teams: [Team]
    private let draftNicknames: [String]
    let reports: [TeamSnapshot]
    let axes: [PlanAxis]
    let difference: CapSearchDifference?
    let scope: ReviewPacket.Scope

    @MainActor init(_ planner: AdaptivePlanner, rows: [PlanRow], cap: Bool) throws {
        guard planner.current, !planner.pending, planner.learning.question == nil, let pool = planner.pool,
              cap ? planner.capDifference != nil : (2...3).contains(rows.count),
              Set(rows.map(\.id)).count == rows.count else { throw ReviewIssue.stale }
        difference = cap ? planner.capDifference : nil
        self.rows = rows
        draftNicknames = planner.live.team.members.compactMap(\.set.nickname)
        teams = try rows.map(planner.checked)
        reports = teams.map { TeamAnalyzer.analyze($0, catalog: planner.catalog) }
        axes = planner.axes
        var conditions = ["Base types", "local checks only"]
        if axes.contains(.speed) { conditions.append("default second-fastest effective Speed") }
        scope = .init(evidence: pool.readiness.evidence.rawValue, bounded: pool.bounds != nil,
                      conditions: conditions.joined(separator: " · "))
    }

    var aliases: [String] { Array(Self.letters.prefix(rows.count)) }
    var nicknames: [String] { draftNicknames + teams.flatMap { $0.members.compactMap(\.set.nickname) } }

    func packet(question: String, baseline: String?, catalog: Catalog) throws -> ReviewRequest {
        try ReviewPrivacy.check(question, names: nicknames)
        let query = try ReviewQuery(question, catalog: catalog, cap: difference != nil)
        if let difference { return try capPacket(question, difference, query) }
        guard let baseline, aliases.contains(baseline) else { throw ReviewIssue.baseline }
        try query.checkAliases(aliases, baseline)
        var facts = [ReviewFact]()
        func append(_ metric: ReviewFact.Metric, term: String? = nil, values: [Int]) throws {
            guard values.count == aliases.count else { throw ReviewIssue.missing }
            facts.append(ReviewFact(facts.count + 1, metric, term: term,
                                    values: Dictionary(uniqueKeysWithValues: zip(aliases, values))))
        }
        for axis in axes {
            try append(.init(axis), values: rows.compactMap { row in
                row.evidence[axis].map { axis == .defense ? -$0 : $0 }
            })
        }
        if axes.contains(.defense) {
            for type in PokeType.allCases {
                let counts = rows.map { $0.evidence.weaknesses(to: type) }
                if query.keys.contains(type.rawValue) || Set(counts).count > 1 {
                    try append(.weaknesses, term: type.rawValue, values: counts)
                }
            }
        }
        if scope.evidence != RecommendationEvidence.typesOnly.rawValue {
            for move in query.moves {
                let counts = teams.map { team in
                    team.members.filter { member in member.set.moves.contains { catalog.resolve($0) == move } }.count
                }
                try append(.moveProviders, term: move, values: counts)
            }
            for role in query.roles {
                try append(.roleProviders, term: role.rawValue, values: reports.map { $0.roles[role]?.count ?? 0 })
            }
        }
        let packet = ReviewPacket(schema: 1, kind: .compare, question: question, baseline: baseline, plans: aliases,
                                  scope: scope, search: nil, facts: facts)
        return try ReviewRequest(packet: packet, query: query)
    }

    private func capPacket(_ question: String, _ diff: CapSearchDifference, _ query: ReviewQuery) throws -> ReviewRequest {
        guard !diff.examples.isEmpty, query.types.allSatisfy({ $0 == diff.type }),
              query.numbers.allSatisfy({ $0 == Double(diff.limit) }), query.moves.isEmpty,
              query.roles.isEmpty else { throw ReviewIssue.missing }
        let search = ReviewPacket.Search(type: diff.type, previousLimit: diff.previousLimit, limit: diff.limit,
            previousEligible: diff.previousEligible, currentEligible: diff.currentEligible, removedPairs: diff.removedPairs,
            previousEfficient: diff.previousEfficient, currentEfficient: diff.currentEfficient,
            retainedEfficient: diff.retainedEfficient, removedEfficient: diff.removedEfficient, newlyEfficient: diff.newlyEfficient)
        var facts = [ReviewFact]()
        var aliases = [String]()
        for (index, example) in diff.examples.prefix(2).enumerated() {
            let old = "H\(index + 1)", new = "N\(index + 1)", id = "w\(index + 1)"
            aliases += [old, new]
            for (i, axis) in diff.axes.enumerated() {
                let sign = axis == .defense ? -1 : 1
                facts.append(.init(facts.count + 1, .init(axis),
                    values: [old: sign * example.historicalVector.values[i], new: sign * example.currentVector.values[i]],
                    example: id, historical: old))
            }
            facts.append(.init(facts.count + 1, .weaknesses, term: diff.type.rawValue,
                values: [old: example.historicalWeaknesses, new: example.currentWeaknesses], example: id, historical: old))
        }
        return try ReviewRequest(packet: .init(schema: 1, kind: .explainCap, question: question,
            baseline: "previousSearch", plans: aliases, scope: scope, search: search, facts: facts), query: query)
    }

    /// Draw provider names only from the exact roster behind this alias.
    func detail(_ fact: ReviewFact, alias: String, catalog: Catalog) -> [String] {
        guard let index = aliases.firstIndex(of: alias) else { return [] }
        let team = teams[index], report = reports[index]
        func name(_ member: Member) -> String {
            catalog.effectiveSpecies(for: member.set)?.name ?? member.set.species
        }
        switch fact.metric {
        case .speed2:
            return team.members.compactMap { member -> (Int, String)? in
                let line = SpeedAnalyzer.defaultLine(set: member.set, catalog: catalog)
                guard let value = line.effective else { return nil }
                return (value, ([name(member), String(value)] + line.factors + line.limitations).joined(separator: " · "))
            }.sorted { $0.0 > $1.0 }.prefix(2).map(\.1)
        case .weaknesses:
            guard let type = PokeType(rawValue: fact.term ?? ""), let defense = report.defense[type] else { return [] }
            return team.members.filter { defense.multipliers[$0.id, default: 1] >= 2 }.map(name)
        case .moveProviders:
            return team.members.filter { $0.set.moves.contains { catalog.resolve($0) == fact.term } }.map(name)
        case .roleProviders:
            guard let role = UtilityRole(rawValue: fact.term ?? "") else { return [] }
            return team.members.compactMap { member in
                guard let moves = report.roles[role]?[member.id] else { return nil }
                return name(member) + " · " + moves.map { catalog.moves[catalog.resolve($0)]?.name ?? $0 }.formatted()
            }
        default: return []
        }
    }
}
