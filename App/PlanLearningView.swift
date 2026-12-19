import PokelyticsCore
import SwiftUI

extension AdaptivePlanner {
    func resolve(_ choice: PreferenceCandidate) -> PlanRow? {
        front?.groups[choice.vector]?.first { $0.key == choice.key }
    }

    func orderedVectors(_ frontier: ParetoFrontier) -> [PlanVector] {
        guard order == .personal else { return frontier.vectors }
        var seen = Set<PlanVector>()
        return learning.ranking.map(\.vector).filter { seen.insert($0).inserted }
    }

    var personal: [PlanRow] {
        var seen = Set<PlanVector>()
        var cards: [PlanRow] = []
        for item in learning.ranking where seen.insert(item.vector).inserted {
            if let row = resolve(item) { cards.append(row) }
            if cards.count == 3 { break }
        }
        return cards
    }

    func ask(next: Bool = false) {
        guard current, !pending else { return }
        if next { learning.next() } else { learning.ask() }
        if let question = learning.question { sheet = .question(question) }
    }

    func respond(_ question: PreferenceQuestion, prefer choice: PreferenceCandidate?) {
        guard current, !pending, learning.question == question else { return }
        learning.answer(question, preferred: choice)
        if learning.question == nil {
            if choice != nil { order = .personal }
            sheet = nil
        }
    }
}

struct PreferenceControls: View {
    let model: AdaptivePlanner
    private var learning: PreferenceSession { model.learning }
    @State private var include = false
    @State private var reset = false

    var body: some View {
        if learning.eligible {
            Section {
                if learning.canAsk {
                    Button { model.ask(next: learning.canNext) } label: {
                        Label(learning.canNext ? "Next comparison" : "Help me choose", systemImage: "rectangle.split.2x1")
                    }.accessibilityIdentifier("adaptive-help")
                }
                if learning.canNext { Button("Done with this round") { learning.done() } }
                Text(learning.priorLabel).font(.subheadline.bold())
                if model.order == .personal, let leader = model.personal.first {
                    Text(model.title(leader)).font(.headline).accessibilityIdentifier("adaptive-leader")
                    if learning.leaders.count > 1 {
                        DisclosureGroup("\(learning.leaders.count) tied for first") {
                            ForEach(learning.leaders, id: \.key) { item in
                                if let row = model.resolve(item) {
                                    Button(model.title(row)) { model.sheet = .preview(row) }
                                }
                            }
                        }
                    }
                    Button("Preview top choice") { model.sheet = .preview(leader) }
                        .accessibilityIdentifier("adaptive-top-preview")
                    if let change = learning.lastChange { changeSummary(change, leader: leader) }
                }
                if learning.canUndo { Button("Undo answer") { learning.undo() } }
                if model.order != .standard { Button("Use Standard") { model.order = .standard } }
                PreferenceMessage(model: model)
                DisclosureGroup("Learned priorities and privacy") {
                    ForEach(Array(learning.axes.enumerated()), id: \.element) { i, axis in
                        if learning.weights.indices.contains(i) {
                            LabeledContent(axis.label, value: learning.weights[i].formatted(.percent.precision(.fractionLength(1))))
                        }
                    }
                    Text("These are estimated priorities, not win chances. Only an explicit preference teaches the model. Answers stay in this session unless you opt in.").font(.footnote)
                    Toggle("Pause learning", isOn: Binding(get: { learning.paused }, set: learning.setPaused))
                    Toggle("Remember my choices on this device", isOn: Binding(get: { learning.remembering }, set: { enabled in
                        if enabled && learning.hasSessionAnswers { include = true }
                        else { learning.setRemembering(enabled) }
                    }))
                    Text("Keeps up to 64 recent answers per set of measures, using only differences in their values. Turning this off stops new saves. Reset to delete earlier answers.").font(.footnote)
                    Button("Reset learned preferences", role: .destructive) { reset = true }
                }
            } header: { Text("For you") }
            .confirmationDialog("Include answers from this session?", isPresented: $include, titleVisibility: .visible) {
                Button("Include session answers") { learning.setRemembering(true, includeSession: true) }
                Button("Future answers only") { learning.setRemembering(true) }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Forget all saved and session answers?", isPresented: $reset, titleVisibility: .visible) {
                Button("Reset learned preferences", role: .destructive) { learning.reset() }
            }
        }
    }

    @ViewBuilder private func changeSummary(_ change: PreferenceChange, leader: PlanRow) -> some View {
        if let winner = model.resolve(change.winner), let reference = model.resolve(change.reference) {
            let stayed = change.oldLeader == change.newLeader
            Text(stayed ? "Your top choice stayed the same." : model.title(leader) + " moved up.").bold()
            if leader.id != winner.id {
                PreferenceTradeoff(model: model, a: winner, b: leader)
                Button("Compare with " + model.title(winner)) {
                    model.select([winner, leader])
                    model.sheet = .compare
                }.accessibilityIdentifier("adaptive-compare-winner")
            }
            DisclosureGroup(stayed ? "Why this stayed first" : "Why this moved up") {
                Text("You chose " + model.title(winner) + ". One choice can suggest several priorities.")
                Text("Weighted advantage over " + model.title(reference) + " · before → after").font(.subheadline)
                ForEach(Array(model.axes.enumerated()), id: \.element) { i, axis in
                    if change.before.indices.contains(i), change.after.indices.contains(i) {
                        LabeledContent(axis.label, value: String(format: "%+.3f → %+.3f", change.before[i], change.after[i]))
                    }
                }
                Text("A positive contribution favors the top choice. Hard requirements did not change.").font(.footnote)
            }
        }
    }
}

struct PreferenceTradeoff: View {
    let model: AdaptivePlanner
    let a, b: PlanRow

    var body: some View {
        let first = Set(a.incoming.flatMap(\.set.moves))
        let other = Set(b.incoming.flatMap(\.set.moves))
        let retained = first.intersection(other).sorted().compactMap { model.catalog.moves[$0]?.name }
        VStack(alignment: .leading, spacing: 5) {
            if !retained.isEmpty { Text("Keeps " + retained.formatted() + ".") }
            ForEach(model.axes, id: \.self) { axis in
                if let x = a.evidence[axis], let y = b.evidence[axis], x != y {
                    Text(axis.label + " · " + axis.formatted(x) + " → " + axis.formatted(y))
                }
            }
            ForEach(PokeType.allCases, id: \.self) { type in
                let x = a.evidence.weaknesses(to: type), y = b.evidence.weaknesses(to: type)
                if y > x { Text(type.rawValue.capitalized + " weaknesses · \(x) → \(y)") }
            }
        }.font(.footnote)
    }
}

struct PreferenceMessage: View {
    let model: AdaptivePlanner
    var body: some View {
        if let message = model.learning.message {
            Text(message).font(.footnote)
            if model.learning.canRetry && model.current {
                Button("Retry") { model.learning.retry() }
                Button("Use this session only") { model.learning.useSessionOnly() }
            }
        }
    }
}

struct PreferenceQuestionView: View {
    let model: AdaptivePlanner
    let question: PreferenceQuestion
    @Environment(\.dynamicTypeSize) private var textSize
    private var learning: PreferenceSession { model.learning }

    var body: some View {
        NavigationStack {
            List {
                if model.current, learning.question == question, let a = model.resolve(question.a), let b = model.resolve(question.b) {
                    Section("Which trade-off suits this team?") {
                        if textSize.isAccessibilitySize {
                            choice("A", a)
                            choice("B", b)
                        } else {
                            HStack(alignment: .top, spacing: 12) {
                                choice("A", a)
                                Divider()
                                choice("B", b)
                            }
                        }
                    }
                    Section {
                        if let highlighted = model.highlighted {
                            Text("Selected " + (highlighted == a.id ? "A" : "B") + " · Confirm your preference below.")
                        }
                        Button("Prefer A") { model.respond(question, prefer: question.a) }.accessibilityIdentifier("prefer-a")
                        Button("Prefer B") { model.respond(question, prefer: question.b) }.accessibilityIdentifier("prefer-b")
                        Button("No preference") { model.respond(question, prefer: nil) }
                        Button("Skip") { model.respond(question, prefer: nil) }
                        PreferenceMessage(model: model)
                    } footer: { Text("Only Prefer A or Prefer B changes your ranking. Your roster stays untouched.") }
                    AskPlanner(model: model, title: "Discuss this comparison")
                    PlanDifferences(model: model, a: a, b: b)
                    DisclosureGroup("Full evidence") {
                        PlanCard(model: model, row: a, detailed: true, selectable: false)
                        PlanCard(model: model, row: b, detailed: true, selectable: false)
                    }
                } else { Text("This question is no longer active.") }
            }
            .navigationTitle("Help me choose")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { learning.done(); model.sheet = nil } }
            .onDisappear { if learning.question == question { learning.done() } }
            .onChange(of: learning.question) {
                if learning.question == nil {
                    if learning.lastChange != nil { model.order = .personal }
                    model.sheet = nil
                }
            }
        }
    }

    private func choice(_ label: String, _ row: PlanRow) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(label + " · " + model.title(row)).font(.headline)
            ForEach(row.incoming) { item in
                Text(model.catalog.finishDetail(item)).font(.subheadline.bold())
                Text(item.set.moves.map { model.catalog.moves[$0]?.name ?? $0 }.joined(separator: " · ")).font(.footnote)
            }
            ForEach(model.axes, id: \.self) { axis in
                if let number = row.evidence[axis] { Text(axis.label + " " + axis.formatted(number)).font(.footnote) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
