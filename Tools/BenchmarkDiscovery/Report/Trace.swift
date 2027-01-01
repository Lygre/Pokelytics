import Foundation
import PokelyticsCore

// Capture only real input fields. Expected identities and scores are consumed by trace.py afterwards.
private struct ReducedInput: Decodable {
    let source: String
    let widths: [Int]
    let pool: [String]
}

@main
struct BeamTrace {
    static func main() async throws {
        let args = CommandLine.arguments
        let input = URL(fileURLWithPath: args[2], isDirectory: true)
        let lab = try Lab(kit: URL(fileURLWithPath: args[1], isDirectory: true), output: input)
        let cases = try read([Scenario].self, input.appendingPathComponent("scenarios.json"))
        func trace(_ id: String, _ root: Team, _ rule: Goal, _ c: Catalog, _ widths: [Int]) async throws {
            let goals = rule.adaptive()
            let index = RecommendationIndex(catalog: c)
            for width in widths {
                let request = CompletionRequest(team: root, constraints: goals.completion)
                let pool = try await AdaptiveEngine.bounded(request, goals: goals, catalog: c, index: index, width: width)
                let bounds = pool.bounds!
                let top = pool.rows.first
                let event: JSON = ["id":id, "width":width, "size":root.members.count, "rows":pool.rows.count,
                                   "examined":bounds.examined, "skipped":bounds.skipped, "retainedCores":bounds.cores,
                                   "gainQ":nullable(top?.quarterPoints), "additions":nullable(top?.incoming.map(\.id))]
                print(String(decoding: try JSONSerialization.data(withJSONObject:event, options:.sortedKeys), as:UTF8.self))
            }
        }
        for r in lab.fixtures {
            try await trace(r.id, lab.root(r), Goal(r,native:true), lab.catalog, [1,12,24])
        }
        for s in cases where s.size <= 3 {
            var goal = Goal()
            goal.moves = s.moves
            goal.distinct = s.distinct
            let c = lab.subset(s.pool.map { lab.byID[$0]! })
            try await trace(s.id, lab.materialize(s), goal, c, [1,12,24])
        }
        let reduced = try read([String: ReducedInput].self, URL(fileURLWithPath:"Tools/BenchmarkDiscovery/reduced-v1.json"))
        for key in reduced.keys.sorted() {
            let spec = reduced[key]!
            let c = lab.subset(spec.pool.map { lab.byID[$0]! })
            if let s = cases.first(where:{ $0.id == spec.source }) {
                var goal = Goal()
                goal.moves = s.moves
                try await trace(key,lab.materialize(s),goal,c,spec.widths)
            } else {
                let r = lab.fixtures.first(where:{ $0.id == spec.source })!
                try await trace(key,lab.root(r),Goal(r),c,spec.widths)
            }
        }
    }
}
