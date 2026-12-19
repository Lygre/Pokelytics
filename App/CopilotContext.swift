import Foundation
import PokelyticsCore

/// The same review and preview operations used by the touch controls. No command
/// here can confirm a write, a protection change, or a preference answer.
enum PlannerCommand: Equatable, Sendable {
    case propose(AdaptiveGoals)
    case search, askPreference, keepSix(AdaptiveGoals)
    case compare(String, String), explain(String), preview(String)
    case proposeCopies(String, String), highlight(String)
    case favorite(String)
}

struct CopilotProposal: Sendable {
    var command: PlannerCommand?
    var message: String
    var favoriteChoices: [CatalogSet] = []
}

struct CopilotCard: Sendable {
    let id: String
    let builds: [CatalogSet]
    var metrics: [PlanAxis: Int] = [:]
}

/// A model never sees the team, saved aliases, request handles or catalog. These
/// immutable values are local inputs to the validator and the bounded read tools.
struct CopilotContext: Sendable {
    let id = UUID()
    let catalog: Catalog
    let goals: AdaptiveGoals
    let species: [String]
    let protectedSlots: [Int]
    let evidence: RecommendationEvidence?
    let cards: [CopilotCard]
    let question: Bool
    let eligibleCount: Int?
    let eligibleBuildIDs: Set<String>?

    init(catalog: Catalog, team: Team, goals: AdaptiveGoals, protectedIDs: Set<UUID> = [],
         evidence: RecommendationEvidence? = nil, cards: [CopilotCard] = [],
         question: Bool = false, eligibleCount: Int? = nil, eligibleBuildIDs: Set<String>? = nil) {
        self.catalog = catalog
        self.goals = goals
        species = team.members.map { catalog.effectiveSpecies(for: $0.set)?.id ?? "" }
        protectedSlots = team.members.enumerated().compactMap { index, member in
            team.members.count < 6 || member.locked || protectedIDs.contains(member.id) ? index + 1 : nil
        }
        self.evidence = evidence
        self.cards = Array(cards.prefix(3))
        self.question = question
        self.eligibleCount = eligibleCount
        self.eligibleBuildIDs = eligibleBuildIDs
    }

    func card(_ alias: String) -> CopilotCard? {
        guard let index = ["A", "B", "C"].firstIndex(of: alias), cards.indices.contains(index),
              Set(cards.map(\.id)).count == cards.count, !cards[index].id.isEmpty else { return nil }
        return cards[index]
    }
}
