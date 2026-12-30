import PokelyticsCore
import SwiftUI

extension AdaptivePlanner {
    /// Only the exact cards visible when a turn starts get short aliases.
    /// A handle never outlives this frozen view of the draft and ranking.
    var discussion: [PlanRow] {
        if let question = learning.question {
            return [question.a, question.b].compactMap(resolve)
        }
        return selected.count == 2 ? selected : visible
    }

    func submit(_ text: String) {
        guard !pending else { return }
        let frozen = live, token = generation, revision = learning.revision
        let question = learning.question?.id, destination = sheet?.id
        let rows = current ? discussion : []
        let handles = rows.map(\.id)
        let selection = selected.map(\.id)
        let aliases = rows.map { row in
            let pairs = axes.compactMap { axis in row.evidence[axis].map { (axis, $0) } }
            return CopilotCard(id: UUID().uuidString, builds: row.incoming,
                               metrics: Dictionary(uniqueKeysWithValues: pairs))
        }
        let lookup = Dictionary(uniqueKeysWithValues: zip(aliases.map(\.id), rows))
        let protected = Set([workspace.anchor?.memberID].compactMap { $0 })
        // Only the full exact result can disambiguate a set. The displayed
        // cards may change with preference weights or ordering.
        var eligibleBuildIDs: Set<String>?
        if current, mode == .finish, let pool, CopilotInput(text).has("keep") {
            var ids = Set<String>()
            for row in pool.rows {
                for build in row.incoming { ids.insert(build.id) }
            }
            eligibleBuildIDs = ids
        }
        let context = CopilotContext(catalog: catalog, team: frozen.team, goals: draft,
                                     protectedIDs: protected, evidence: pool?.readiness.evidence,
                                     cards: aliases, question: question != nil, eligibleCount: pool?.rows.count,
                                     eligibleBuildIDs: eligibleBuildIDs)
        response = nil
        highlighted = nil
        favorites = []
        copilot.submit(text, in: context) { [weak self] proposal in
            guard let self, self.generation == token, self.live == frozen,
                  self.learning.revision == revision, self.learning.question?.id == question,
                  self.sheet?.id == destination, self.selected.map(\.id) == selection,
                  (self.current ? self.discussion.map(\.id) : []) == handles else { return }
            self.favorites = proposal.favoriteChoices
            self.response = proposal.message
            if let command = proposal.command {
                self.perform(command, lookup: lookup)
                if self.response == nil { self.response = proposal.message }
            }
        }
    }

    /// Commands can suggest or present, never write, change the favorite's
    /// policy, or record an answer. The same controls confirm every change.
    func perform(_ command: PlannerCommand, lookup: [String: PlanRow] = [:]) {
        switch command {
        case .propose(let goals):
            guard !mode.single || (goals.completion.fifth == .init() && goals.completion.sixth == .init()) else {
                response = "Use Finish the Six or Plan the remaining slots to require a particular fifth or sixth build."
                return
            }
            learning.done()
            sheet = nil
            draft = goals
        case .search:
            // A spoken search on changed goals still needs the Search button.
            response = current ? "These results already use the reviewed goals." : "Review the requirements, then choose Search or Refresh."
        case .favorite(let id):
            guard workspace.team.members.isEmpty, let build = catalog.sets.first(where: { $0.id == id && $0.validated }) else { return }
            sheet = .favorite(build, live)
        case .keepSix(let goals):
            guard workspace.team.members.count == 6 else { return }
            draft = goals
            keepSix()
            openKeep = true
        case .askPreference:
            if learning.canAsk { ask(next: learning.canNext) }
            else { response = "Choose two or more comparable measures, complete the original sets and resume learning to ask a question." }
        case .compare(let a, let b), .proposeCopies(let a, let b):
            guard let left = lookup[a], let right = lookup[b], left.id != right.id,
                  current, isMember(left), isMember(right) else { return }
            if learning.question != nil { learning.done() }
            select([left, right])
            if case .proposeCopies = command {
                do { sheet = .copies(try prepareCopies([left, right])) }
                catch { response = "Choose two complete, current teams before saving copies." }
            } else { sheet = .compare }
        case .preview(let key):
            guard let row = lookup[key], current, isMember(row) else { return }
            learning.done()
            sheet = .preview(row)
        case .explain(let key):
            guard let row = lookup[key], current, isMember(row) else { return }
            let others = discussion.filter { $0.id != row.id }
            if let other = others.first, let a = row.vector(axes: axes), let b = other.vector(axes: axes) {
                let terms = learning.contributions(a, over: b)
                let facts = axes.indices.map { i in
                    let axis = axes[i]
                    let contribution = terms.indices.contains(i) ? String(format: " (%+.3f)", terms[i]) : ""
                    return axis.label + " " + axis.formatted(b.values[i]) + " → " + axis.formatted(a.values[i]) + contribution
                }
                response = title(row) + " compared with " + title(other) + "\n" + facts.joined(separator: "\n")
                if !terms.isEmpty {
                    response? += String(format: "\nFor you · total advantage %+.3f. Positive terms favor this plan.", terms.reduce(0, +))
                }
            } else { sheet = .preview(row) }
        case .highlight(let id):
            guard let row = lookup[id], learning.question != nil, current, isMember(row) else { return }
            highlighted = row.id
        }
    }
}

struct AskPlanner: View {
    let model: AdaptivePlanner
    var title = "Ask Pokélytics"
    @State private var text = ""
    @FocusState private var focused: Bool
    var body: some View {
        Section {
            HStack {
                TextField("Describe a goal or ask about a plan", text: $text)
                    .focused($focused)
                    .autocorrectionDisabled()
                    .submitLabel(.send)
                    .onSubmit(send)
                    .accessibilityIdentifier("adaptive-prompt")
                if model.copilot.busy {
                    ProgressView()
                    Button("Cancel") { model.copilot.cancel() }.buttonStyle(.borderless)
                } else {
                    Button(action: send) { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                        .buttonStyle(.borderless)
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.pending)
                        .accessibilityLabel("Review request")
                        .accessibilityIdentifier("adaptive-send")
                }
            }
            if case .compare = model.sheet, model.current, model.learning.question == nil, model.selected.count == 2 {
                Button { model.openReview(rows: model.selected, baseline: nil) } label: {
                    Label("Strategy Review", systemImage: "text.magnifyingglass")
                }.accessibilityIdentifier("review-comparison")
            }
            if let answer = model.response { Text(answer).font(.callout).accessibilityIdentifier("adaptive-response") }
            ForEach(model.favorites) { build in
                Button(model.catalog.finishName(build) + " · " + model.catalog.finishDetail(build)) {
                    model.perform(.favorite(build.id))
                }
            }
        } header: { Text(title).textCase(nil) }
        footer: { Text(model.copilot.status) }
    }

    private func send() {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !model.pending else { return }
        focused = false
        text = ""
        model.submit(prompt)
    }
}
