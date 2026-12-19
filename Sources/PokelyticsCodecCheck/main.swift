import Foundation
import PokelyticsCore

struct Exchange: Encodable {
    let sets: [PokemonSet]
    let text: String
    var selectedIDs: [String]?
}

@main
struct CodecCheck {
    static func main() async throws {
        guard [2, 3, 5].contains(CommandLine.arguments.count) else {
            throw UsageError()
        }
        let catalog = try Catalog.load(from: URL(fileURLWithPath: CommandLine.arguments[1]), requireComplete: true)
        if CommandLine.arguments.count == 3, CommandLine.arguments[2] == "--catalog" {
            let pool = catalog.sets.filter(\.validated).map {
                Exchange(sets: [$0.set], text: ShowdownCodec.export($0.set, catalog: catalog))
            }
            FileHandle.standardOutput.write(try JSONEncoder().encode(pool))
            return
        }
        let text = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        let preview = ImportPreview(text: text, mode: .newTeam, active: Team(), catalog: catalog)
        guard preview.canConfirm else {
            let messages = preview.diagnostics.filter { $0.severity == .blocking }.map { "L\($0.line) \($0.field): \($0.message)" }
            FileHandle.standardError.write(Data((messages.joined(separator: "\n") + "\n").utf8))
            throw ImportPreview.ConfirmationError.blocked
        }
        var team = preview.proposed
        if CommandLine.arguments.count == 3 {
            guard CommandLine.arguments[2] == "--plans", team.members.count == 4 else { throw UsageError() }
            func exchange(_ team: Team) -> Exchange {
                Exchange(sets: team.members.map(\.set), text: ShowdownCodec.export(team, catalog: catalog))
            }
            var plans = [String: Exchange]()
            let favorite = Member(set: .init(species: "dragonite"))
            let draft = Team(catalogRevision: catalog.revision, members: [favorite])
            let anchor = try BuildAnchor(team: draft, memberID: favorite.id, catalog: catalog)
            for strategy in DragoniteStrategy.allCases {
                let plan = try BuildAroundPlan(team: draft, anchor: anchor, choice: .strategy(strategy), catalog: catalog)
                guard let fullTeam = plan.fullTeam else { throw CheckError("Missing full plan.") }
                plans[strategy.rawValue] = exchange(fullTeam)
                if strategy == .dance {
                    let four = try plan.checkedTeam(current: draft, catalog: catalog)
                    try await adaptivePlans(four, catalog: catalog, plans: &plans)
                }
            }
            var goals = CompletionConstraints()
            goals.fifth.pinnedSet = "greattusk-offensive"
            goals.sixth.pinnedSet = "clefable-rocks"
            let request = CompletionRequest(team: team, constraints: goals)
            let report = try await CompletionEngine.search(request, catalog: catalog)
            guard report.ranked.count == 1, let pair = report.ranked.first else {
                throw CheckError("Expected one pinned finish on the imported four.")
            }
            let evidence = try report.preview(pair)
            _ = try report.apply(pair, currentRequest: request, team: &team, catalog: catalog)
            guard evidence.after == TeamAnalyzer.analyze(team, catalog: catalog) else {
                throw CheckError("The applied six differ from the preview.")
            }
            plans["nonTemplate"] = exchange(team)
            FileHandle.standardOutput.write(try JSONEncoder().encode(plans))
            return
        }
        if CommandLine.arguments.count == 5 {
            let arguments = CommandLine.arguments
            guard arguments[2] == "--swap", let slot = Int(arguments[4]), team.members.indices.contains(slot) else {
                throw UsageError()
            }
            let before = team
            var options = SearchOptions(mode: .swap)
            options.pinnedSet = arguments[3]
            options.pinnedOutgoing = team.members[slot].id
            let request = RecommendationRequest(team: team, options: options)
            let report = try await RecommendationEngine.search(request, catalog: catalog)
            guard report.ranked.count == 1, let change = report.ranked.first, team == before else {
                throw CheckError("Expected one swap and an untouched preview baseline.")
            }
            let undo = try RecommendationEngine.apply(change, currentRequest: request, team: &team, catalog: catalog)
            try undo.restore(team: &team)
            guard team.id == before.id, team.members == before.members else {
                throw CheckError("Undo failed to restore original roster identities.")
            }
            let refreshed = RecommendationRequest(team: team, options: options)
            let retried = try await RecommendationEngine.search(refreshed, catalog: catalog)
            guard let reviewed = retried.ranked.first else { throw CheckError("Swap was lost after undo.") }
            _ = try RecommendationEngine.apply(reviewed, currentRequest: refreshed, team: &team, catalog: catalog)
            let restored = try JSONDecoder().decode(Team.self, from: JSONEncoder().encode(team))
            guard restored == team else { throw CheckError("Encoded team failed to reload.") }
            team = restored
        }
        let payload = Exchange(sets: team.members.map(\.set), text: ShowdownCodec.export(team, catalog: catalog))
        FileHandle.standardOutput.write(try JSONEncoder().encode(payload))
    }

    /// Exercise the same choices as the planner. The Node validator independently
    /// compares their identities and ordered Showdown sets with the authored TSV.
    private static func adaptivePlans(_ four: Team, catalog: Catalog, plans: inout [String: Exchange]) async throws {
        let axes: [PlanAxis] = [.defense, .coverage, .roles, .speed]
        var goals = AdaptiveGoals()
        goals.completion.moves = ["stealthrock", "rapidspin"]
        goals.completion.differentProviders = true
        let request = CompletionRequest(team: four, constraints: goals.completion)
        let report = try await CompletionEngine.search(request, catalog: catalog)
        let pool = try AdaptiveEngine.finishes(report, goals: goals)
        let frontier = try pool.frontier(axes: axes)
        let options = frontier.vectors.flatMap { vector in
            (frontier.groups[vector] ?? []).map { PreferenceCandidate(key: $0.key, vector: vector) }
        }
        var model = try PreferencePosterior(axes: axes)
        guard let question = QuestionSelector.best(in: options, posterior: model) else {
            throw CheckError("No informative question for the four-member reference.")
        }
        try model.observe(winner: question.b.vector, loser: question.a.vector)
        guard let leader = model.ranked(options).first else { throw CheckError("No learned leader.") }
        for (name, option) in [("initialA", question.a), ("initialB", question.b), ("learned", leader)] {
            guard let row = frontier.groups[option.vector]?.first(where: { $0.key == option.key }) else {
                throw CheckError("An adaptive selection did not resolve.")
            }
            let preview = try report.preview(report.ranked[row.index])
            let selected = try pool.proposed(row, team: four, catalog: catalog)
            guard preview.after == TeamAnalyzer.analyze(selected, catalog: catalog),
                  selected.members.suffix(2).map(\.set) == row.incoming.map(\.set) else {
                throw CheckError("The exported roster differs from its adaptive preview.")
            }
            plans[name] = Exchange(sets: selected.members.map(\.set), text: ShowdownCodec.export(selected, catalog: catalog),
                                   selectedIDs: row.incoming.map(\.id))
        }

        guard let rotom = catalog.sets.first(where: { $0.id == "rotomwash-pivot" }) else {
            throw CheckError("Missing early favorite.")
        }
        let favorite = Member(set: rotom.set)
        let draft = Team(catalogRevision: catalog.revision, members: [favorite])
        let anchor = try BuildAnchor(team: draft, memberID: favorite.id, policy: .exact, catalog: catalog)
        let early = try await AdaptiveEngine.bounded(CompletionRequest(team: draft, anchor: anchor),
                                                     goals: .init(), catalog: catalog)
        guard let row = try early.frontier(axes: axes).explore(limit: 1).first else {
            throw CheckError("No complete plan for the early favorite.")
        }
        let team = try early.proposed(row, team: draft, catalog: catalog)
        guard team.members.first == favorite, team.members.dropFirst().map(\.set) == row.incoming.map(\.set) else {
            throw CheckError("A generated plan changed the favorite or the order of its additions.")
        }
        plans["earlyFavorite"] = Exchange(sets: team.members.map(\.set), text: ShowdownCodec.export(team, catalog: catalog),
                                          selectedIDs: [rotom.id] + row.incoming.map(\.id))
    }

    struct CheckError: LocalizedError {
        let errorDescription: String?
        init(_ detail: String) { errorDescription = detail }
    }

    struct UsageError: LocalizedError {
        var errorDescription: String? { "Pass a complete catalog.sqlite path and pipe in Showdown text." }
    }
}
