import PokelyticsCore
import SwiftUI

struct ReviewAnswer: View {
    let model: AdaptivePlanner
    let session: StrategyReviewSession
    let card: ReviewCard

    var body: some View {
        Section {
            Text(session.assisted ? "AI-assisted review" : "Local review")
                .font(.subheadline.bold()).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
                .id("answer")
            switch card {
            case .clarification(let reason):
                Text(reason.message).accessibilityIdentifier("review-result")
            case .cap(let index):
                if let cap = session.evidence.difference, cap.examples.indices.contains(index) {
                    Text(cap.summary).font(.headline).accessibilityIdentifier("review-result")
                    CapReviewProof(model: model, session: session, diff: cap, index: index)
                }
            case .comparison(let focus, let baseline, let support, let costs):
                comparison(focus, baseline, support, costs)
            }
            NavigationLink("Inspect evidence") { ReviewInspection(model: model, session: session) }
            Button("Edit question") { session.edit(session.question) }
            Button("Ask a new question") { session.edit("") }
        } footer: {
            Text("Only the reviewed options are compared. A review never changes your goals, team or ranking.")
        }
    }

    private func conclusion(_ focus: String, _ baseline: String, support: [ReviewFact]) -> String {
        if let speed = support.first(where: { $0.metric == .speed2 }),
           let value = speed.values[focus], let before = speed.values[baseline], value > before {
            let match = session.evidence.aliases.first { $0 != focus && speed.values[$0] == value }
            return "\(focus) reaches \(speed.formatted(value)) Speed" + (match.map { ", matching " + $0 } ?? "") + "."
        }
        return "Plan \(focus) compared with \(baseline)"
    }

    @ViewBuilder private func comparison(_ focus: String, _ baseline: String, _ support: [ReviewFact], _ costs: [ReviewFact]) -> some View {
        let evidence = session.evidence
        if let f = evidence.aliases.firstIndex(of: focus), let b = evidence.aliases.firstIndex(of: baseline) {
            let first = evidence.rows[b], second = evidence.rows[f]
            Text(conclusion(focus, baseline, support: support))
                .font(.headline).accessibilityIdentifier("review-result")
            ForEach(support) { fact in
                ReviewFactLink(model: model, session: session, fact: fact, focus: focus, baseline: baseline)
            }
            if costs.isEmpty {
                Text("No loss on the measures shown. Other trade-offs may be outside this comparison.")
            } else {
                Text("What you give up against \(baseline)").font(.subheadline.bold())
                ForEach(costs) { fact in
                    ReviewFactLink(model: model, session: session, fact: fact, focus: focus, baseline: baseline)
                }
            }
            NavigationLink("Compare \(baseline) and \(focus)") {
                List {
                    if session.current {
                        PlanDifferences(model: model, a: first, b: second, heading: "\(focus) compared with \(baseline)")
                        ForEach([b, f], id: \.self) { index in
                            let row = evidence.rows[index]
                            Section("Plan " + evidence.aliases[index]) {
                                PlanCard(model: model, row: row, detailed: true, selectable: false)
                                ReviewActions(model: model, session: session, row: row)
                            }
                        }
                    }
                }.navigationTitle("Compare plans")
            }
        }
    }
}

private struct ReviewFactLink: View {
    let model: AdaptivePlanner
    let session: StrategyReviewSession
    let fact: ReviewFact
    let focus, baseline: String

    private var title: String {
        if let axis = fact.metric.axis { return axis.label }
        let key = fact.term ?? ""
        switch fact.metric {
        case .weaknesses: return key.capitalized + " weaknesses"
        case .moveProviders: return model.catalog.moves[key]?.name ?? key
        case .roleProviders: return UtilityRole(rawValue: key)?.label ?? key
        default: return ""
        }
    }

    private var summary: String {
        guard let before = fact.values[baseline], let after = fact.values[focus] else { return "" }
        if fact.metric == .moveProviders || fact.metric == .roleProviders {
            let names = session.evidence.detail(fact, alias: focus, catalog: model.catalog)
            return "\(title) · " + names.formatted() + (before > 0 ? " (retained)" : "")
        }
        let amount = fact.formatted(after)
        let delta = after - before
        let change = delta == 0 ? "tied" : (delta > 0 ? "+" : "−") + fact.formatted(abs(delta))
        var result = "\(title) · \(fact.formatted(before)) → \(amount) (\(change))"
        if fact.metric == .speed2 {
            let ties = session.evidence.aliases.filter { $0 != focus && $0 != baseline && fact.values[$0] == after }
            if !ties.isEmpty { result += " · matches " + ties.formatted() }
        }
        return result
    }

    var body: some View {
        NavigationLink {
            List {
                if session.current {
                    ForEach(session.evidence.aliases, id: \.self) { alias in
                        if let value = fact.values[alias], let i = session.evidence.aliases.firstIndex(of: alias) {
                            Section("Plan \(alias)" + (alias == baseline ? " · Reference" : "")) {
                                LabeledContent(title, value: fact.formatted(value))
                                let details = session.evidence.detail(fact, alias: alias, catalog: model.catalog)
                                ForEach(details, id: \.self) { Text($0) }
                                if fact.metric == .speed2 {
                                    Text("Default effective Speed includes held items. No assumed activation, weather, priority, boosts or Tera.")
                                } else if fact.metric.axis != nil {
                                    ProviderEvidence(model: model, row: session.evidence.rows[i])
                                }
                            }
                        }
                    }
                }
            }.navigationTitle(title)
        } label: {
            Text(summary).monospacedDigit()
        }
        .accessibilityLabel("Plan \(focus) compared with reference \(baseline). \(summary). " +
                            (fact.lowerIsBetter ? "Lower is better." : "Higher is better.") + " Inspect evidence.")
    }
}

struct ReviewInspection: View {
    let model: AdaptivePlanner
    let session: StrategyReviewSession

    var body: some View {
        List {
            if session.current {
                if let diff = session.evidence.difference {
                    ForEach(Array(diff.examples.prefix(2).indices), id: \.self) { i in
                        Section("Example \(i + 1)") { CapReviewProof(model: model, session: session, diff: diff, index: i) }
                    }
                } else {
                    ForEach(Array(session.evidence.rows.enumerated()), id: \.element.id) { index, row in
                        Section("Plan " + session.evidence.aliases[index] + " · " + model.title(row)) {
                            ProviderEvidence(model: model, row: row)
                        }
                    }
                }
            }
        }.navigationTitle("Evidence")
    }
}

struct CapReviewProof: View {
    let model: AdaptivePlanner
    let session: StrategyReviewSession
    let diff: CapSearchDifference
    let index: Int

    var body: some View {
        let proof = diff.examples[index]
        let old = proof.historicalSetIDs.compactMap { id in model.catalog.sets.first { $0.id == id } }
        let heading = old.map { model.catalog.finishName($0) + " · " + model.catalog.finishDetail($0) }.joined(separator: " + ")
        Text("N\(index + 1) · Now efficient").font(.subheadline.bold())
        PlanCard(model: model, row: proof.current, selectable: false)
        Text("H\(index + 1) · Earlier search only").font(.subheadline.bold())
        Text(heading)
        Text("The earlier plan had \(proof.historicalWeaknesses) \(diff.type.rawValue.capitalized) weaknesses. The current plan has \(proof.currentWeaknesses). The cap is \(diff.limit).")
        Text("Earlier → Current").font(.subheadline.bold())
        ForEach(diff.axes.indices, id: \.self) { i in
            let axis = diff.axes[i]
            LabeledContent(axis.label, value: axis.formatted(proof.historicalVector.values[i]) + " → " + axis.formatted(proof.currentVector.values[i]))
        }
        Text("The earlier plan matched or beat this one on every selected measure and improved at least one. It failed the new cap. No remaining plan dominates this one.").font(.callout)
        ReviewActions(model: model, session: session, row: proof.current)
    }
}
