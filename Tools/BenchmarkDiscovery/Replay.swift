import Foundation
import PokelyticsCore

private struct Reproducer: Decodable { let pool: [String]; let source: String; let widths: [Int] }

extension Lab {
    /// Re-execute the frozen input, even if the old quality miss is later fixed.
    func reduced() async throws {
        let cases = try read([String:Reproducer].self, URL(fileURLWithPath:"Tools/BenchmarkDiscovery/reduced-v1.json"))
        let generated = try read([Scenario].self,output.appendingPathComponent("scenarios.json"))
        for label in cases.keys.sorted() {
            let s = cases[label]!
            let team: Team
            var goal = Goal()
            if let input = generated.first(where: { $0.id == s.source }) {
                team = try materialize(input)
                goal.moves = input.moves
            } else {
                let input = fixtures.first { $0.id == s.source }!
                team = try root(input)
                goal = Goal(input)
            }
            let candidates = s.pool.map { byID[$0]! }
            let c = subset(candidates), idx = RecommendationIndex(catalog:c)
            let x = exhaust(team,goal:goal,catalog:c,choices:candidates)
            let report = try await RecommendationEngine.search(RecommendationRequest(team:team),catalog:c,index:idx)
            var plans = [JSON]()
            for width in s.widths {
                let (plan,_) = try await plan(team,goal:goal,exact:x,c:c,index:idx,width:width)
                plans.append(plan)
            }
            let record: JSON = ["id":s.source,"root":ShowdownCodec.export(team,catalog:c),
                                "display":try ranking(report,exact:x),"exact":x.summary,"plans":plans,
                                "exports":x.winners.map { ShowdownCodec.export(appended(team,$0),catalog:c) }]
            try encode(record,to:output.appendingPathComponent(label+".reproducer.json"))
        }
    }

    /// One warm-up per method and three timed runs in rotated order per input.
    /// Only the production search is inside the clock. Emit the raw samples separately.
    func timings() async throws {
        var measurements = [JSON]()
        for row in fixtures where ["core-core-utility-b", "core-webs-ho-b", "core-standard-sand-a",
                                  "core-screens-ho-a","core-grassy-terrain-bo-a"].contains(row.id) {
            let t = try root(row)
            let goal = Goal(row,native:true).adaptive()
            var signatures = [Int:[String]](), samples = [Int:[Double]]()
            for trial in 0...3 {
                let order = [[1,12,24],[1,12,24],[12,24,1],[24,1,12]][trial]
                let single = RecommendationRequest(team:t)
                let clock = now()
                let result = try await RecommendationEngine.search(single,catalog:catalog,index:index)
                let ms = elapsed(clock)
                let signature = result.ranked.prefix(3).map(\.incoming.id)
                if trial == 0 { signatures[0] = signature }
                else {
                    try check(signatures[0] == signature, "unstable recommendation")
                    samples[0,default:[]].append(ms)
                }
                for width in order {
                    let request = CompletionRequest(team:t,constraints:goal.completion)
                    let start = now()
                    let pool = try await AdaptiveEngine.bounded(request,goals:goal,catalog:catalog,index:index,width:width)
                    let duration = elapsed(start)
                    let signature = [String(pool.bounds!.examined),String(pool.bounds!.skipped),String(pool.rows.count),
                                     pool.rows.first?.key ?? "empty", String(pool.rows.first?.quarterPoints ?? Int.min)]
                    if trial == 0 { signatures[width] = signature }
                    else {
                        try check(signatures[width] == signature,"unstable plan")
                        samples[width,default:[]].append(duration)
                    }
                }
            }
            for width in [0,1,12,24] {
                let values = samples[width]!
                measurements.append(["id":row.id, "method":width == 0 ? "single" : "width\(width)",
                                     "rawMs":values, "medianMs":values.sorted()[1], "signature":signatures[width]!])
            }
            note("timed " + row.id)
        }
        try encode(measurements,to:output.appendingPathComponent("matched.timing.json"))
    }
}
