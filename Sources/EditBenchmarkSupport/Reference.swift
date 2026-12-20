import Foundation
import PokelyticsCore

package struct ReferenceProof: Codable, Sendable {
    package var version = 1
    package var status = "unknown"
    package var stopReason = ""
    package var domainsComplete = false
    /// A true feasibility flag proves the yes/no answer, including a positive
    /// witness from a stopped traversal. Count and order proofs are separate.
    package var feasibility = false
    package var topK = false
    package var allCounts = false
    package var fullRanks = false
    package var partials = false
    package var domainSizes = [Int]()
    package var rawCount: Int?
    package var candidates = 0
    package var nodes = 0
    package var leaves = 0
    package var prunes = [String: Int]()
    /// Zero-based indices into request.constraints, excluding the primary.
    package var unsatisfied = [Int]()
    package var seconds = 0.0
}

package struct ReferenceResult: Sendable {
    package var proof = ReferenceProof()
    package var domains = [UUID: Set<PokemonSet>]()
    package var provenance = [String: [String]]()
    /// Save only rank tuples for the leaf-capped fixtures, never full reports.
    /// These allow arbitrary post-hoc rank and incremental Deep queries.
    package var complete = [ReferenceRank]()
    package var partial = [ReferenceRank]()
    package var bestComplete = [ReferenceRank]()
    package var bestPartial = [ReferenceRank]()

    private static func offer(_ rank: ReferenceRank, to best: inout [ReferenceRank]) {
        if best.count == 5, let last = best.last, last < rank { return }
        let position = best.firstIndex { rank < $0 } ?? best.count
        best.insert(rank, at: position)
        if best.count > 5 { best.removeLast() }
    }

    mutating func record(_ rank: ReferenceRank) {
        if rank.gap == 0 {
            complete.append(rank)
            Self.offer(rank, to: &bestComplete)
        } else {
            partial.append(rank)
            Self.offer(rank, to: &bestPartial)
        }
    }
}

package enum Reference {
    /// The explicit domain supplies final sets directly, with no field-depth
    /// filter. Only the generated vocabulary uses the independent field limit.
    package static func solve(_ request: EditRequest, catalog: Catalog, depth: Int = 3,
                              explicit: [UUID: [PokemonSet]]? = nil, maxLeaves: Int = 50_000,
                              maxCandidates: Int = 100_000, prune: Bool = true) -> ReferenceResult {
        let start = ContinuousClock.now
        var result = ReferenceResult()
        do {
            try Task.checkCancellation()
            let evidence = try ReferenceEvidence(request, catalog: catalog)
            let members = request.team.members
            guard (1...8).contains(depth), maxLeaves >= 0, maxCandidates >= 0,
                  explicit.map({ Set($0.keys).isSubset(of: Set(members.map(\.id))) }) ?? true else {
                throw ReferenceError.invalid("invalid bounds or unknown explicit member")
            }
            if evidence.initialGap == 0 {
                result.proof.status = "alreadyMet"
                result.proof.stopReason = "primary already satisfied"
                result.proof.unsatisfied = request.constraints.indices.filter {
                    request.constraints[$0].deficit(evidence.initial[$0 + 1]) > 0
                }
            } else {
                let options = try domains(evidence, depth: depth, explicit: explicit,
                                          maxCandidates: maxCandidates, result: &result)
                guard maxLeaves > 0 else { throw ReferenceError.stop("leafLimit") }
                let bounds = try prune && members.count > 1 ? Envelopes(evidence, options) : nil
                try traverse(evidence, options, bounds: bounds, maxLeaves: maxLeaves, result: &result)
                try Task.checkCancellation()
                result.proof.status = "exhausted"
                result.proof.stopReason = "exhausted"
                result.proof.feasibility = true
                result.proof.topK = true
                result.proof.allCounts = true
                result.proof.fullRanks = true
                result.proof.partials = true
            }
        } catch {
            switch error {
            case ReferenceError.invalid(let reason):
                result.proof.status = "invalid"
                result.proof.stopReason = reason
            case ReferenceError.stop(let reason): result.proof.stopReason = reason
            case is CancellationError: result.proof.stopReason = "cancelled"
            default:
                // Internal discrepancies require a replay. Never classify a
                // broken invariant as infeasibility or a policy miss.
                result.proof.status = "error"
                result.proof.stopReason = String(describing: error)
            }
            if result.proof.status == "unknown", !result.complete.isEmpty {
                result.proof.status = "witnessed"
                result.proof.feasibility = true
            }
        }
        result.complete.sort()
        result.partial.sort()
        let duration = start.duration(to: .now).components
        result.proof.seconds = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
        return result
    }

    static func checkedProduct(_ sizes: [Int]) -> Int? {
        var count = 1
        for size in sizes {
            let (next, overflow) = count.multipliedReportingOverflow(by: size)
            guard size >= 0, !overflow else { return nil }
            count = next
        }
        return count
    }

    private static func domains(_ evidence: ReferenceEvidence, depth: Int, explicit: [UUID: [PokemonSet]]?,
                                maxCandidates: Int, result: inout ReferenceResult) throws -> [[PokemonSet]] {
        var options = [[PokemonSet]]()
        func charge() throws {
            try Task.checkCancellation()
            guard result.proof.candidates < maxCandidates else { throw ReferenceError.stop("candidateLimit") }
            result.proof.candidates += 1
        }
        for (i, member) in evidence.request.team.members.enumerated() {
            try Task.checkCancellation()
            let domain: ReferenceDomain
            if let explicit {
                domain = try evidence.explicitDomain(explicit[member.id] ?? [], for: member, charge: charge)
            } else {
                domain = try evidence.generatedDomain(at: i, depth: depth, charge: charge)
            }
            let ordered = [member.set] + domain.options.sorted { $0.key < $1.key }.map(\.value)
            options.append(ordered)
            result.domains[member.id] = domain.actual.union([member.set])
            result.provenance.merge(domain.provenance, uniquingKeysWith: +)
            result.proof.domainSizes.append(ordered.count)
        }
        result.proof.domainsComplete = true
        result.proof.rawCount = checkedProduct(result.proof.domainSizes)
        guard result.proof.rawCount != nil else { throw ReferenceError.stop("overflow") }
        return options
    }

    private static func traverse(_ evidence: ReferenceEvidence, _ options: [[PokemonSet]],
                                 bounds: Envelopes?, maxLeaves: Int, result: inout ReferenceResult) throws {
        var team = evidence.request.team
        let zero = Array(repeating: 0, count: evidence.goals.count)
        func visit(_ i: Int, _ counts: [Int], changed: Bool) throws {
            try Task.checkCancellation()
            guard result.proof.nodes < Int.max else { throw ReferenceError.stop("overflow") }
            result.proof.nodes += 1
            if i == options.count {
                guard changed else { return } // Included only in rawCount.
                guard result.proof.leaves < maxLeaves else { throw ReferenceError.stop("leafLimit") }
                result.proof.leaves += 1
                if let rank = try evidence.evaluate(team, predicted: bounds == nil ? nil : counts) {
                    result.record(rank)
                }
                return
            }
            if let reason = bounds?.unreachable(evidence, at: i, counts: counts) {
                result.proof.prunes[reason, default: 0] += 1
                return
            }
            for (j, set) in options[i].enumerated() {
                team.members[i].set = set
                let next = bounds.map { zip(counts, $0.vectors[i][j]).map(+) } ?? counts
                try visit(i + 1, next, changed: changed || j != 0)
            }
        }
        try visit(0, zero, changed: false)
    }
}

/// With a fixed scenario each member either supplies each goal or does not.
/// The best suffix for one goal need not be compatible with any other goal's
/// best suffix. This optimism can only weaken pruning. A later member is always
/// given the chance to restore providers lost earlier in the prefix.
private struct Envelopes {
    let vectors: [[[Int]]]
    let optimistic: [[Int]]

    init(_ evidence: ReferenceEvidence, _ options: [[PokemonSet]]) throws {
        let goals = evidence.goals
        let members = evidence.request.team.members
        var vectors = [[[Int]]]()
        for (i, sets) in options.enumerated() {
            vectors.append(try sets.map { set in
                try Task.checkCancellation()
                return try evidence.vector(for: members[i].id, in: evidence.replacing(i, with: set))
            })
        }
        var suffix = Array(repeating: Array(repeating: 0, count: goals.count), count: members.count + 1)
        for i in members.indices.reversed() {
            for g in goals.indices {
                let values = vectors[i].map { $0[g] }
                let best = goals[g].isUpperBound ? values.min() : values.max()
                suffix[i][g] = suffix[i + 1][g] + (best ?? 0)
            }
        }
        self.vectors = vectors
        optimistic = suffix
    }

    func unreachable(_ evidence: ReferenceEvidence, at i: Int, counts: [Int]) -> String? {
        for (g, goal) in evidence.goals.enumerated() {
            let gap = goal.deficit(counts[g] + optimistic[i][g])
            if g == 0 {
                if gap >= evidence.initialGap { return "noImprovement" }
            } else if gap > 0 { return "constraint-\(g - 1)" }
        }
        return nil
    }
}
