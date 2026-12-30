import PokelyticsCore
import SwiftUI

/// Expand only the two plans being discussed. A vector alone cannot identify
/// which attack, status move or typing accounts for a difference.
struct QuestionFacts {
    let aOnlyCoverage, bOnlyCoverage: [PokeType]
    let aCovered, bCovered: Int
    let addedRoles: [UtilityRole]
    let aHighlights, bHighlights: [String]
}

extension AdaptivePlanner {
    func facts(_ a: PlanRow, _ b: PlanRow) throws -> QuestionFacts {
        let left = TeamAnalyzer.analyze(try checked(a), catalog: catalog)
        let right = TeamAnalyzer.analyze(try checked(b), catalog: catalog)
        func coverage(_ report: TeamSnapshot) -> Set<PokeType> {
            Set(PokeType.allCases.filter { (report.offense[$0]?.count ?? 0) > 0 })
        }
        func extraRoles(_ one: TeamSnapshot, _ other: TeamSnapshot) -> [UtilityRole] {
            UtilityRole.allCases.filter { !(one.roles[$0] ?? [:]).isEmpty && (other.roles[$0] ?? [:]).isEmpty }
        }
        let x = coverage(left), y = coverage(right)
        let onlyA = PokeType.allCases.filter { x.contains($0) && !y.contains($0) }
        let onlyB = PokeType.allCases.filter { y.contains($0) && !x.contains($0) }
        func highlights(_ row: PlanRow, over other: PlanRow, report: TeamSnapshot,
                        types: [PokeType], total: Int, roles: [UtilityRole]) -> [String] {
            var lines = [String]()
            if axes.contains(.coverage), !types.isEmpty {
                let names = types.map { $0.rawValue.capitalized }.formatted()
                lines.append("Covers \(total) single types. Only this plan covers \(names).")
            }
            if axes.contains(.roles), let role = roles.first, let providers = report.roles[role] {
                let moves = Set(providers.values.flatMap { $0 }).sorted().map { catalog.moves[catalog.resolve($0)]?.name ?? $0 }
                lines.append("Adds " + role.label.lowercased() + " with " + moves.formatted() + ".")
            }
            if axes.contains(.defense) {
                let reduction = { (type: PokeType) in other.evidence.weaknesses(to: type) - row.evidence.weaknesses(to: type) }
                if let type = PokeType.allCases.max(by: { reduction($0) < reduction($1) }), reduction(type) > 0 {
                    lines.append(type.rawValue.capitalized + " weaknesses · \(row.evidence.weaknesses(to: type)) vs \(other.evidence.weaknesses(to: type))")
                }
            }
            if lines.isEmpty {
                for axis in axes {
                    if let first = row.evidence[axis], let second = other.evidence[axis], first > second {
                        lines.append(axis.label + " · " + axis.formatted(first) + " vs " + axis.formatted(second))
                    }
                }
            }
            return Array(lines.prefix(2))
        }
        let added = extraRoles(right, left)
        return QuestionFacts(aOnlyCoverage: onlyA, bOnlyCoverage: onlyB, aCovered: x.count, bCovered: y.count,
                             addedRoles: added,
                             aHighlights: highlights(a, over: b, report: left, types: onlyA, total: x.count, roles: extraRoles(left, right)),
                             bHighlights: highlights(b, over: a, report: right, types: onlyB, total: y.count, roles: added))
    }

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

    var tiedLeaders: [PlanRow] {
        guard let front else { return [] }
        return learning.leaders.flatMap { front.groups[$0.vector, default: []] }
    }

    /// Resolve the original builds, not whichever member of a tied group
    /// happens to be visible now. Never replace the two manual selections.
    var learningReviewRows: [PlanRow] {
        guard current, !pending, learning.question == nil, let question = learning.lastDisplayed,
              let a = resolve(question.a), let b = resolve(question.b),
              isMember(a), isMember(b), a.id != b.id else { return [] }
        guard let change = learning.lastChange, question.id == change.question.id,
              change.newLeader != question.a, change.newLeader != question.b else { return [a, b] }
        guard let leader = resolve(change.newLeader), isMember(leader) else { return [] }
        return [a, b, leader]
    }

    func dismissQuestion(_ question: PreferenceQuestion) {
        guard learning.question == question else { return }
        clearDiscussion()
        learning.done()
        if case .question(let presented) = sheet, presented.id == question.id { sheet = nil }
    }

    func ask(next: Bool = false) {
        guard current, !pending else { return }
        clearDiscussion()
        if next { learning.next() } else { learning.ask() }
        if let question = learning.question { sheet = .question(question) }
    }

    func respond(_ question: PreferenceQuestion, prefer choice: PreferenceCandidate?) {
        guard current, !pending, learning.question == question else { return }
        clearDiscussion()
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


    var body: some View {
        if learning.eligible {
            Section {
                if learning.canAsk {
                    Button { model.ask(next: learning.canNext) } label: {
                        Label(learning.canNext ? "Next comparison" : "Help me choose", systemImage: "rectangle.split.2x1")
                    }.accessibilityIdentifier("adaptive-help")
                }
                if learning.canNext { Button("Done with this round") { learning.done() } }
                Text(learning.priorLabel).font(.subheadline.bold()).id("plan-prior")
                if model.order == .personal, let leader = model.personal.first {
                    Text(model.title(leader)).font(.headline).accessibilityIdentifier("adaptive-leader")
                    let tied = model.tiedLeaders
                    if tied.count > 1 {
                        NavigationLink("\(tied.count) tied for first") {
                            PlanRows(model: model, rows: tied, title: "Tied for first")
                        }
                    }
                    Button("Preview top choice") { model.sheet = .preview(leader) }
                        .accessibilityIdentifier("adaptive-top-preview")
                    if let change = learning.lastChange { changeSummary(change, leader: leader) }
                }
                if let id = learning.lastDisplayedID, !model.learningReviewRows.isEmpty {
                    let answer = learning.lastChange
                    let baseline = answer?.question.id == id ? answer?.baseline : nil
                    if baseline == nil {
                        Text("No choice recorded for the last comparison. You can still review both plans.").font(.footnote)
                    }
                    Button("Strategy Review") {
                        guard learning.lastDisplayedID == id else { return }
                        model.openReview(rows: model.learningReviewRows, baseline: baseline)
                    }
                    .accessibilityIdentifier("adaptive-strategy-review")
                    .accessibilityHint("Review the last comparison in its original order without recording another choice.")
                }
                if learning.canUndo { Button("Undo answer") { learning.undo() } }
                if model.order != .standard { Button("Use Standard") { model.order = .standard } }
                PreferencePrivacy(model: model)
            } header: { Text("For you") }
        }
    }

    @ViewBuilder private func changeSummary(_ change: PreferenceChange, leader: PlanRow) -> some View {
        if let winner = model.resolve(change.winner), let reference = model.resolve(change.reference) {
            let priorCount = change.previousLeaders.reduce(0) { $0 + (model.front?.groups[$1.vector]?.count ?? 0) }
            let shared = model.tiedLeaders.count > 1
            if change.alreadyFirst {
                Text(shared ? "This plan still ranks first, tied with other plans." :
                    (priorCount > 1 ? "This plan now leads on its own." : "Your top choice stayed the same.")).bold()
            } else {
                Text(model.title(leader) + (shared ? " moved into a tie for first." : " moved up to first.")).bold()
            }
            if leader.id != winner.id {
                PreferenceTradeoff(model: model, a: winner, b: leader)
                Button("Compare with " + model.title(winner)) {
                    model.select([winner, leader])
                    model.sheet = .compare
                }.accessibilityIdentifier("adaptive-compare-winner")
            }
            DisclosureGroup(change.alreadyFirst ? "Why this stayed first" : "Why this moved up") {
                Text("You chose \(change.baseline) · \(model.title(winner)). The same updated weights apply to every efficient plan. One answer can suggest several priorities.")
                if priorCount > 1, let previous = model.resolve(change.oldLeader) {
                    Text("\(model.title(previous)) shared first place with \(priorCount - 1) other \(priorCount == 2 ? "plan" : "plans") before your answer.")
                }
                ForEach(model.axes, id: \.self) { axis in
                    if let top = leader.evidence[axis], let alternative = reference.evidence[axis], top < alternative {
                        Text("Cost vs " + model.title(reference) + " · " + axis.label + " " +
                             axis.formatted(alternative) + " → " + axis.formatted(top))
                    }
                }
                PreferenceCalculation(change: change, axes: model.axes,
                                      leader: model.title(leader), reference: model.title(reference))
            }
        }
    }
}

/// Local arithmetic only. The model never gets the weights or contributions.
private struct PreferenceCalculation: View {
    let change: PreferenceChange
    let axes: [PlanAxis]
    let leader, reference: String

    /// Explain a sign change only when the numbers justify that conclusion.
    private var tippingPoint: String? {
        guard change.before.reduce(0, +) < 0, change.after.reduce(0, +) > 0 else { return nil }
        let gains: [String] = axes.indices.compactMap { i in
            guard change.after[i] > 0 else { return nil }
            switch axes[i] {
            case .defense: return "lower defensive risk"
            case .coverage: return "better coverage"
            case .roles: return "greater role depth"
            case .speed: return "higher second-fastest Speed"
            case .threats: return "greater depth against pinned threats"
            }
        }
        return "The gains from \(gains.formatted()) now outweigh the costs."
    }

    var body: some View {
        let difference = change.signedDifference
        let total = String(format: "%+.6f → %+.6f", change.before.reduce(0, +), change.after.reduce(0, +))
        Text("Weighted advantage of \(leader) over \(reference)").font(.subheadline.bold())
        Text(total).monospacedDigit().accessibilityIdentifier("adaptive-weighted-advantage")
        Text("Before → after. A positive total favors \(leader). Your requirements stayed the same.").font(.footnote)
        if let i = axes.firstIndex(of: .coverage), change.before[i] < change.after[i], change.after[i] < 0 {
            Text("The coverage penalty shrank because its estimated weight fell.")
        }
        if let tippingPoint { Text(tippingPoint) }
        Text("Divide each signed difference by its scale, multiply by its mean weight, then add the contributions. Lower risk counts as a gain. Coverage uses quarter-points.").font(.footnote)
        ForEach(Array(axes.enumerated()), id: \.element) { i, axis in
            let delta = difference[i]
            let unit = axis == .coverage ? " quarter-points" : ""
            let amount = (delta > 0 ? "+" : "") + String(delta) + unit
            let mean = String(format: "%.6f → %.6f", change.previousWeights[i], change.currentWeights[i])
            let contribution = String(format: "%+.6f → %+.6f", change.before[i], change.after[i])
            VStack(alignment: .leading, spacing: 4) {
                Text(axis.label).bold()
                if delta == 0 {
                    Text("Tied at " + axis.formatted(change.newLeader.vector.values[i]))
                }
                Text("\(amount) ÷ \(Int(change.scales[i]))")
                Text("Weight \(mean)")
                Text("Contribution \(contribution)")
            }.font(.footnote.monospacedDigit()).accessibilityElement(children: .combine)
        }
    }
}

struct PreferencePrivacy: View {
    let model: AdaptivePlanner
    private var learning: PreferenceSession { model.learning }
    @State private var include = false
    @State private var reset = false

    var body: some View {
        Group {
            PreferenceMessage(model: model)
            DisclosureGroup("Learned priorities and privacy") {
                ForEach(Array(learning.axes.enumerated()), id: \.element) { i, axis in
                    if learning.weights.indices.contains(i) {
                        LabeledContent(axis.label, value: learning.weights[i].formatted(.percent.precision(.fractionLength(1))))
                    }
                }
                Text("The weights estimate your priorities. They do not predict win chances. Only an explicit preference teaches the model. Answers stay in this session unless you opt in.").font(.footnote)
                Toggle("Pause learning", isOn: Binding(get: { learning.paused }, set: { learning.setPaused($0) }))
                Toggle("Remember my choices on this device", isOn: Binding(get: { learning.remembering }, set: { enabled in
                    if enabled && learning.hasSessionAnswers { include = true }
                    else { learning.setRemembering(enabled) }
                }))
                Text("Keeps up to 64 recent answers per set of measures, using only differences in their values. Turning this off stops new saves. Reset to delete earlier answers.").font(.footnote)
                Button("Reset learned preferences", role: .destructive) { reset = true }
            }
        }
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
                    let facts = try? model.facts(a, b)
                    Section("Which trade-off suits this team?") {
                        #if os(macOS)
                        MacPlanColumns {
                            choice("A", a, facts?.aHighlights ?? [])
                            choice("B", b, facts?.bHighlights ?? [])
                        }
                        #else
                        if textSize.isAccessibilitySize {
                            choice("A", a, facts?.aHighlights ?? [])
                            choice("B", b, facts?.bHighlights ?? [])
                        } else {
                            HStack(alignment: .top, spacing: 12) {
                                choice("A", a, facts?.aHighlights ?? [])
                                Divider()
                                choice("B", b, facts?.bHighlights ?? [])
                            }
                        }
                        #endif
                    }
                    Section {
                        if let highlighted = model.highlighted, highlighted == a.id || highlighted == b.id {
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
            .inlineNavigationTitle()
            .toolbar { Button("Done") { model.dismissQuestion(question) } }
            .onDisappear { model.dismissQuestion(question) }
            .onChange(of: learning.question) {
                if learning.question == nil, case .question(let presented) = model.sheet, presented.id == question.id {
                    if learning.lastChange?.question.id == presented.id { model.order = .personal }
                    model.sheet = nil
                }
            }
        }
    }

    private func choice(_ label: String, _ row: PlanRow, _ highlights: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(label + " · " + model.title(row)).font(.headline)
            ForEach(row.incoming) { item in
                Text(model.catalog.finishDetail(item)).font(.subheadline.bold())
                Text(item.set.moves.map { model.catalog.moves[$0]?.name ?? $0 }.joined(separator: " · ")).font(.footnote)
            }
            ForEach(highlights, id: \.self) { Text($0).font(.footnote.weight(.medium)) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
