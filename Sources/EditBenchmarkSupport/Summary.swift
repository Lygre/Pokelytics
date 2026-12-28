import Foundation

enum Summary {
    private enum View: String, CaseIterable {
        case quick, deepResidual, union
        func scope(_ row: QualityRow) -> Scope? {
            switch self {
            case .quick: row.quick
            case .deepResidual: row.deepResidual
            case .union: row.union
            }
        }
    }

    private struct Group: Hashable {
        let stratum, split: String
        let depth: Int
        init(_ row: QualityRow) { stratum = row.stratum; split = row.split; depth = row.depth }
    }

    private static func mean(_ values: [Double]) -> Double {
        values.reduce(0, +) / Double(values.count)
    }

    private static func format(_ value: Double) -> String {
        value.isFinite ? String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), value) : ""
    }

    /// Paired normal approximation over independent generated base rosters.
    /// Constructed anchors and timing replicates never contribute intervals.
    static func paired(_ differences: [Double], sampled: Bool) -> [String] {
        let avg = mean(differences)
        var fields = [String(differences.count), format(avg)]
        guard sampled, differences.count > 1 else { return fields + ["", ""] }
        let ss = differences.reduce(0.0) { $0 + ($1 - avg) * ($1 - avg) }
        let n = Double(differences.count)
        let radius = 1.96 * sqrt(ss / (n * (n - 1)))
        fields += [format(avg - radius), format(avg + radius)]
        return fields
    }

    static func write(_ results: [QualityRow], failures: Int, output: URL) throws {
        var lines = [String]()
        for (group, rows) in Dictionary(grouping: results, by: Group.init) {
            let policies = Dictionary(grouping: rows, by: \.policy)
            let baseline = Dictionary(uniqueKeysWithValues: (policies["baseline"] ?? []).map { ($0.id, $0) })
            for view in View.allCases {
                struct Point {
                    let work, quality: Double
                    let requests: Set<String>
                    let fields: [String]
                }
                var points = [Point]()
                for (name, samples) in policies {
                    let scopes = samples.compactMap(view.scope)
                    let feasible = scopes.filter { $0.feasible == true }
                    let noSolution = scopes.filter { $0.feasible == false }
                    let hits = feasible.filter(\.hasAnswer).count
                    let retrieval = scopes.compactMap(\.retrieval)
                    let partials = scopes.compactMap(\.bestPartial)
                    let pairedRows = samples.compactMap { row -> (Scope, Scope)? in
                        guard let a = view.scope(row), let b = baseline[row.id].flatMap(view.scope) else { return nil }
                        return (a, b)
                    }
                    let deltas = pairedRows.compactMap { a, b -> Double? in
                        guard let x = a.retrieval, let y = b.retrieval else { return nil }
                        return x.ndcg - y.ndcg
                    }
                    let regressions = pairedRows.filter { !$0.0.hasAnswer && $0.1.hasAnswer }.count
                    let winnersLost = pairedRows.filter { $0.0.retrieval?.top1 == false && $0.1.retrieval?.top1 == true }.count
                    func units(_ row: QualityRow) -> Double? {
                        guard let d = row.deepWork, let q = row.quickWork else { return nil }
                        return Double(view == .quick ? q.evaluated : d.composed)
                    }
                    let work = mean(samples.compactMap(units))
                    let workDeltas = samples.compactMap { row -> Double? in
                        guard let first = baseline[row.id], let a = units(row), let b = units(first) else { return nil }
                        return a - b
                    }
                    let missDeltas = pairedRows.compactMap { a, b -> Double? in
                        guard a.feasible == true, b.feasible == true else { return nil }
                        return (a.hasAnswer ? 0.0 : 1.0) - (b.hasAnswer ? 0.0 : 1.0)
                    }
                    let quality = mean(retrieval.map(\.ndcg))
                    let missed = feasible.count - hits
                    let counted = scopes.filter { ($0.completeCount ?? 0) > 0 }
                    let plans = counted.reduce(0) { $0 + ($1.completeCount ?? 0) }
                    let found = counted.reduce(0) { $0 + $1.discoveredComplete }
                    let unknown = samples.filter { $0.status == "unknown" || $0.status == "witnessed" }.count
                    let regrets = retrieval.compactMap(\.quarterPointRegret)
                    var fields = [group.split, group.stratum, "D\(group.depth)", view.rawValue, name]
                    fields += [samples.count, samples.filter { $0.status == "alreadyMet" }.count, unknown,
                               feasible.count, missed].map(String.init)
                    fields += [format(Double(missed) / Double(feasible.count)), String(noSolution.count),
                               String(partials.count), String(partials.filter(\.top1).count), format(mean(partials.map(\.ndcg)))]
                    fields += [String(retrieval.count), String(retrieval.filter(\.top1).count),
                               String(retrieval.filter(\.tiedTop1).count), String(retrieval.filter(\.ordered).count)]
                    fields += [format(mean(retrieval.map(\.recall))), format(quality),
                               String(regrets.count), format(mean(regrets.map { Double($0) }))]
                    fields += [String(found), String(plans), format(Double(found) / Double(plans)),
                               view == .union ? String(samples.filter(\.rescue).count) : "",
                               String(regressions), String(winnersLost), format(work)]
                    let sampled = group.split == "train" || group.split == "holdout"
                    fields += paired(deltas, sampled: sampled)
                    fields += paired(missDeltas, sampled: sampled)
                    fields += paired(workDeltas, sampled: sampled)
                    points.append(Point(work: work, quality: quality, requests: Set(samples.map(\.id)), fields: fields))
                }
                for point in points {
                    // A targeted probe may cover just one anchor within a stratum.
                    // Comparing it with a policy averaged over three is misleading.
                    let peers = points.filter { $0.requests == point.requests }
                    let dominated = peers.contains {
                        $0.work <= point.work && $0.quality >= point.quality &&
                        ($0.work < point.work || $0.quality > point.quality)
                    }
                    let frontier = peers.count > 1 && point.quality.isFinite && point.work.isFinite ? String(!dominated) : ""
                    lines.append((point.fields + [frontier]).map(csv).joined(separator: ","))
                }
            }
        }
        let header = "split,stratum,domain,scope,policy,n,alreadyMet,incomplete,feasible,miss,missRate,noSolution," +
            "partialN,partialTop1,partialNDCG,rankedN,top1,tiedTop1,ordered,recall,ndcg,regretN,meanRegretQP," +
            "plansReached,plansTotal,reachedFraction,rescues,answerRegressions,winnerRegressions,meanWork," +
            "pairedN,deltaNDCG,low95,high95,missPairs,deltaMiss,missLow95,missHigh95," +
            "workPairs,deltaWork,workLow95,workHigh95,pareto"
        try Data(([header] + lines.sorted() + [""]).joined(separator: "\n").utf8)
            .write(to: output.appendingPathComponent("summary.csv"))
        print("Correctness failures \(failures) · \(lines.count) summary rows")
    }

    private static func csv(_ value: String) -> String {
        if !value.contains(where: { ",\"\r\n".contains($0) }) { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
