import Foundation

/// Only these checked values can reach a card. No generated text is rendered.
enum ReviewCard: Equatable {
    case comparison(focus: String, baseline: String, support: [ReviewFact], costs: [ReviewFact])
    case cap(Int)
    case clarification(ReviewIssue)
}

/// A local table for precisely one preview. Facts are shared columns, so a
/// different focus changes both the allowable support and the required costs.
struct ReviewRequest {
    private struct Relationship {
        let support: [ReviewFact]
        let losses: [ReviewFact]
        let required: Set<String>
    }
    let packet: ReviewPacket
    let json: String
    private let choices: [String: Relationship]
    private let examples: [String]

    init(packet: ReviewPacket, query: ReviewQuery) throws {
        self.packet = packet
        json = try packet.serialized()
        var choices = [String: Relationship]()
        var examples = [String]()
        switch packet.kind {
        case .compare:
            for alias in packet.plans where query.permits(alias, in: packet) {
                let losses = packet.facts.filter { ($0.improvement(alias, over: packet.baseline) ?? 0) < 0 }
                let support = packet.facts.filter { fact in
                    guard let improvement = fact.improvement(alias, over: packet.baseline), improvement >= 0 else { return false }
                    return improvement > 0 || query.keys.contains(fact.key) || fact.metric.axis != nil
                }
                guard !support.isEmpty else { continue }
                if losses.filter({ query.keys.contains($0.key) }).count > 2 { throw ReviewIssue.narrow }
                choices[alias] = .init(support: support, losses: losses, required: query.keys)
            }
            guard !choices.isEmpty else { throw ReviewIssue.missing }
        case .explainCap:
            examples = ["w1", "w2"].filter { query.permitsExample($0, in: packet) }
            guard !examples.isEmpty else { throw ReviewIssue.missing }
        }
        self.choices = choices
        self.examples = examples
    }

    /// The deterministic template declines to choose between multiple valid
    /// interpretations. It never auto-selects a teammate or logs an answer.
    func localSelection() -> ReviewSelection {
        if packet.kind == .explainCap, let id = examples.first { return .explainCap(id) }
        guard choices.count == 1, let (alias, relationship) = choices.first else { return .clarify("ambiguousPlan") }
        func prioritize(_ facts: [ReviewFact]) -> [String] {
            let requested = facts.filter { relationship.required.contains($0.key) }
            let other = facts.filter { !relationship.required.contains($0.key) }
            return (requested + other).map(\.id)
        }
        return .compare(focus: alias, baseline: packet.baseline,
            support: Array(prioritize(relationship.support).prefix(4)),
            cost: Array(prioritize(relationship.losses).prefix(2)))
    }

    func validate(_ selection: ReviewSelection) throws -> ReviewCard {
        switch selection {
        case .unsupported: return .clarification(.unsupported)
        case .clarify(let reason):
            switch reason {
            case "missingBaseline": return .clarification(.baseline)
            case "ambiguousMove", "ambiguousPlan", "ambiguousMetric": return .clarification(.reference)
            case "missingEvidence": return .clarification(.missing)
            default: throw ReviewFailure.invalid
            }
        case .explainCap(let id):
            guard packet.kind == .explainCap, examples.contains(id) else { throw ReviewFailure.invalid }
            return .cap(id == "w1" ? 0 : 1)
        case .compare(let focus, let baseline, let support, let cost):
            guard packet.kind == .compare, baseline == packet.baseline, let relationship = choices[focus],
                  (1...4).contains(support.count), cost.count <= 2,
                  Set(support + cost).count == support.count + cost.count,
                  cost.isEmpty == relationship.losses.isEmpty else { throw ReviewFailure.invalid }
            let positives = support.compactMap { id in relationship.support.first { $0.id == id } }
            let negatives = cost.compactMap { id in relationship.losses.first { $0.id == id } }
            guard positives.count == support.count, negatives.count == cost.count,
                  relationship.required.isSubset(of: (positives + negatives).map(\.key)) else { throw ReviewFailure.invalid }
            let remaining = relationship.losses.filter { !cost.contains($0.id) }
            return .comparison(focus: focus, baseline: baseline, support: positives, costs: negatives + remaining)
        }
    }
}
