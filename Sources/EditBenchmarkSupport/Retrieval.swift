import Foundation
import PokelyticsCore

struct Retrieval: Codable {
    struct Difference: Codable {
        let objective: String
        /// The canonical tie-break is ordinal and has no numeric distance.
        let magnitude: Int?
    }
    let k, boundaryTies: Int
    let ranks: [Int?]
    let recall, ndcg: Double
    let top1, tiedTop1, ordered: Bool
    let difference: Difference?
    let quarterPointRegret: Int?

    private static func tied(_ a: ReferenceRank, _ b: ReferenceRank) -> Bool {
        (a.gap, a.members, a.lost, a.fields, a.points) == (b.gap, b.members, b.lost, b.fields, b.points)
    }

    /// Empty ground truth is outside the denominator. A short answer is
    /// implicitly padded with misses, never used to shrink the denominator.
    init?(exact: [ReferenceRank], shown: [ReferenceRank]) {
        guard let winner = exact.first else { return nil }
        let limit = min(5, exact.count)
        k = limit
        boundaryTies = exact.dropFirst(limit).prefix { Self.tied($0, exact[limit - 1]) }.count
        let returned = Array(shown.prefix(5))
        ranks = returned.map { row in exact.firstIndex(of: row).map { $0 + 1 } }
        let ideal = Array(exact.prefix(limit))
        ordered = returned == ideal
        top1 = returned.first == winner
        tiedTop1 = returned.first.map { exact.contains($0) && Self.tied($0, winner) } ?? false
        var dcg = 0.0, idcg = 0.0, hits = Set<Int>()
        for i in 0..<limit {
            let discount = log2(Double(i + 2))
            idcg += Double(limit - i) / discount
            if i < ranks.count, let rank = ranks[i], rank <= limit, hits.insert(rank).inserted {
                dcg += Double(limit + 1 - rank) / discount
            }
        }
        recall = Double(hits.count) / Double(limit)
        ndcg = dcg / idcg
        guard let first = returned.first, exact.contains(first) else {
            difference = nil
            quarterPointRegret = nil
            return
        }
        let deltas = [("gap", first.gap - winner.gap), ("members", first.members - winner.members),
                      ("lost", first.lost - winner.lost), ("fields", first.fields - winner.fields)]
        if let (name, delta) = deltas.first(where: { $0.1 != 0 }) {
            difference = Difference(objective: name, magnitude: delta)
            quarterPointRegret = nil
        } else {
            let cost = winner.points - first.points
            quarterPointRegret = cost
            if cost != 0 { difference = Difference(objective: "quarterPoints", magnitude: cost) }
            else if first.key != winner.key { difference = Difference(objective: "key", magnitude: nil) }
            else { difference = nil }
        }
    }
}

/// A section can show its own partials even if another section is complete.
/// Only the analytical union selects a class across the two sections.
struct Scope: Codable {
    let shown: [ReferenceRank]
    let discoveredComplete, discoveredPartial: Int
    let feasible: Bool?
    let completeCount, partialCount: Int?
    let reachedFraction: Double?
    let retrieval, bestPartial: Retrieval?
    let blocker: String?
    let rawOrderValid: Bool

    init(shown: [ReferenceRank], discovered: Set<String>, partials: Set<String>,
         complete: [ReferenceRank], partial: [ReferenceRank], proof: ReferenceProof,
         explain: (String) -> String) {
        self.shown = shown
        rawOrderValid = shown == shown.sorted()
        discoveredComplete = discovered.count
        discoveredPartial = partials.count
        feasible = proof.allCounts ? !complete.isEmpty : (complete.isEmpty ? nil : true)
        completeCount = proof.allCounts ? complete.count : nil
        partialCount = proof.partials ? partial.count : nil
        reachedFraction = proof.allCounts && !complete.isEmpty ? Double(discovered.count) / Double(complete.count) : nil
        retrieval = proof.fullRanks ? Retrieval(exact: complete, shown: shown.filter { $0.gap == 0 }) : nil
        bestPartial = proof.partials && complete.isEmpty ? Retrieval(exact: partial, shown: shown) : nil
        if proof.topK, let winner = (complete.first ?? partial.first), shown.first != winner {
            blocker = explain(winner.key)
        } else { blocker = nil }
    }

    var hasAnswer: Bool { shown.first?.gap == 0 }

    static func union(_ quick: [ReferenceRank], _ deep: [ReferenceRank]) -> [ReferenceRank] {
        let ranks = Set(quick + deep).sorted()
        return Array(ranks.prefix { ($0.gap == 0) == (ranks.first?.gap == 0) }.prefix(5))
    }
}
