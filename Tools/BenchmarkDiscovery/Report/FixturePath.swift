import Foundation
import PokelyticsCore

// Use the original XCTest application order and temporary B lock as a separate control.
// The main benchmark also re-searches after the fifth for every A, on a copy.
@main
struct FixturePath {
    static func main() async throws {
        let args = CommandLine.arguments
        let output = URL(fileURLWithPath:args[2])
        try check(!FileManager.default.fileExists(atPath: output.path),"choose a new fixture report path")
        let lab = try Lab(kit: URL(fileURLWithPath:args[1],isDirectory:true),output:output.deletingLastPathComponent())
        let c = lab.catalog
        var result = [JSON]()
        for fixture in lab.fixtures {
            for local in fixture.id == "core-hazard-stack-b" ? [false,true] : [false] {
                let t = try lab.root(fixture,local:local)
                var team = t
                let split = fixture.variant == "B"
                let anchor = split ? try BuildAnchor(team:t,memberID:t.members[0].id,policy:.exact,catalog:c) : nil
                var requestGoals = CompletionConstraints()
                requestGoals.moves = fixture.finishMoves
                requestGoals.sixth.resist = Set(fixture.resist.map { PokeType(rawValue:$0.lowercased())! })
                if fixture.features.contains("Required matchup test") {
                    var rule = MatchupRule(kind:.speed)
                    rule.subject = t.members[0].set.species
                    rule.benchmark = fixture.slug == "screens-ho" ? 420 : 100
                    let test = MatchupTest(name:"Speed", rule:rule)
                    team.matchupTests = [test]
                    requestGoals.requiredMatchupTests = [test.id]
                    try check(MatchupEvaluator(catalog:c).evaluate(test,in:team).status == .pass,fixture.id)
                }
                var ids = [String](), firstRows = [String](), examined = [Int]()
                for size in fixture.members..<4 {
                    var protected = team
                    if split { protected.members[0].locked = true }
                    let request = RecommendationRequest(team:protected)
                    let report = try await RecommendationEngine.search(request,catalog:c,index:lab.index)
                    guard let first = report.ranked.first else { throw Failure(fixture.id) }
                    firstRows.append(first.incoming.id)
                    var required = size == fixture.members ? fixture.support : nil
                    if fixture.slug == "standard-rain" && first.speciesID == "zapdos" && !first.incoming.set.moves.contains("thunder") {
                        required = "zapdos-rain"
                    }
                    guard let choice = report.ranked.first(where:{ required == nil || $0.incoming.id == required }) else {
                        throw Failure("missing fixture choice")
                    }
                    _ = try RecommendationEngine.apply(choice,currentRequest:request,team:&protected,catalog:c)
                    if let anchor { protected.members[0].locked = anchor.locked }
                    try check(protected.members.dropLast().elementsEqual(team.members),"lock or prefix changed")
                    ids.append(choice.incoming.id)
                    team = protected
                }
                for justFifth in split ? [true,false] : [false] {
                    let request = CompletionRequest(team:team,constraints:requestGoals,anchor:anchor)
                    let solved = try await CompletionEngine.search(request,catalog:c,index:lab.index)
                    guard let winner = solved.ranked.first else { throw Failure("fixture finish missing") }
                    examined.append(solved.evaluatedPairs)
                    if let first = winner.first { ids.append(first.id) }
                    if !justFifth { ids.append(winner.second.id) }
                    try solved.apply(winner,currentRequest:request,team:&team,catalog:c,firstOnly:justFifth)
                }
                try lab.legal(team,preserving:t)
                try check(Goal(fixture,native:true).accepts(team.members.map(\.set),additions:ids,catalog:c),fixture.id+" goals")
                for test in team.matchupTests {
                    try check(MatchupEvaluator(catalog:c).evaluate(test,in:team).status == .pass,fixture.id)
                }
                let text = ShowdownCodec.export(team,catalog:c)
                let copy = try lab.parse(text)
                try check(ShowdownCodec.semanticallyEqual(team,copy,catalog:c),"fixture reimport")
                result.append(["id":fixture.id,"source": local ? "local alternate" : "kit","split":split,
                               "earlyFirst":firstRows,"additions":ids,"examined":examined,"gainQ":lab.score(t,team),"export":text])
            }
        }
        try encode(result,to:output)
        print("Rechecked \(result.count) ordered fixture paths.")
    }
}
