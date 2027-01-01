import PokelyticsCore
import SwiftUI

struct MatchupEndgameEditor: View {
    let workspace: Workspace
    @Binding var rule: MatchupRule
    @State private var editing: FinishDraft?

    private var catalog: Catalog { workspace.catalog }
    private var closer: PokemonSet? {
        workspace.team.members.first { catalog.effectiveSpecies(for: $0.set)?.id == rule.subject }?.set
    }

    var body: some View {
        Section {
            let equipped = (closer?.moves ?? []).map(catalog.resolve)
            let choices = Set(equipped + rule.requiredMoves).sorted()
            if !choices.isEmpty {
                DisclosureGroup("Required moves · \(rule.requiredMoves.count)") {
                    ForEach(choices, id: \.self) { id in
                        let suffix = equipped.contains(id) ? "" : " · Missing"
                        Toggle((catalog.moves[id]?.name ?? id) + suffix,
                               isOn: membership(id, in: $rule.requiredMoves))
                    }
                }
            }
            DisclosureGroup("Required team roles · \(rule.support.count)") {
                ForEach(TeamRole.allCases, id: \.self) { role in
                    Toggle(role.label, isOn: membership(role, in: $rule.support))
                }
            }
        } header: {
            Text("What the plan needs")
        } footer: {
            Text("Require setup moves and support here. Set any boosts already earned in each finishing turn.")
        }
        Section {
            ForEach(Array(rule.finishes.enumerated()), id: \.offset) { index, finish in
                VStack(alignment: .leading, spacing: 5) {
                    Text(finish.target.testLabel(in: catalog)).font(.headline)
                    Text(moveName(finish.move) + " against " + moveName(finish.incomingMove))
                        .font(.subheadline)
                    HStack {
                        Button("Edit turn") { editing = FinishDraft(index: index, finish: finish) }
                        Button("Remove turn", role: .destructive) { rule.finishes.remove(at: index) }
                    }.buttonStyle(.borderless)
                }
            }
            Button("Add finishing turn") { editing = FinishDraft() }
                .disabled(rule.subject.isEmpty)
                .accessibilityIdentifier("matchup-finish-add")
        } header: {
            Text("Finishing turns without Tera")
        } footer: {
            Text("The closer must go first and knock out each opponent on the lowest damage roll. Each turn starts from its own conditions. This checks the finish only, assuming you can reach it.")
        }
        .plannerSheet(item: $editing) { item in
            MatchupFinishEditor(workspace: workspace, subject: rule.subject, closer: closer, draft: item) { finish in
                if let index = item.index { rule.finishes[index] = finish }
                else { rule.finishes.append(finish) }
            }
        }
    }

    private func moveName(_ id: String) -> String { catalog.moves[id]?.name ?? id }

    private func membership<T: Equatable>(_ item: T, in array: Binding<[T]>) -> Binding<Bool> {
        Binding(get: { array.wrappedValue.contains(item) }, set: { selected in
            if selected {
                if !array.wrappedValue.contains(item) { array.wrappedValue.append(item) }
            } else { array.wrappedValue.removeAll { $0 == item } }
        })
    }
}

private struct FinishDraft: Identifiable {
    let id = UUID()
    var index: Int?
    var finish: MatchupFinish?
}

private struct MatchupFinishEditor: View {
    let workspace: Workspace
    let subject: String
    let closer: PokemonSet?
    let save: (MatchupFinish) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var target: ThreatTarget?
    @State private var incoming: String
    @State private var move: String
    @State private var conditions: MatchupConditions

    init(workspace: Workspace, subject: String, closer: PokemonSet?, draft: FinishDraft,
         save: @escaping (MatchupFinish) -> Void) {
        self.workspace = workspace
        self.subject = subject
        self.closer = closer
        self.save = save
        _target = State(initialValue: draft.finish?.target)
        _incoming = State(initialValue: draft.finish?.incomingMove ?? "")
        _move = State(initialValue: draft.finish?.move ?? attackOptions(closer, workspace.catalog).first ?? "")
        _conditions = State(initialValue: draft.finish?.conditions ?? MatchupConditions())
    }

    var body: some View {
        let catalog = workspace.catalog
        NavigationStack {
            Form {
                Section("One finishing turn") {
                    MatchupMovePicker(label: "Finishing move", choice: $move, set: closer, catalog: catalog,
                                      learnableBy: subject)
                    MatchupTargetButton(workspace: workspace, target: target) { selected in
                        target = selected
                        incoming = attackOptions(selected.knownSet(catalog: catalog), catalog).first ?? ""
                    }
                    if let set = target?.knownSet(catalog: catalog) {
                        MatchupMovePicker(label: "Opposing attack", choice: $incoming, set: set, catalog: catalog)
                    }
                    if let issue = conditions.inputIssue { Text(issue) }
                }
                MatchupConditionsEditor(conditions: $conditions, mode: .endgame)
            }
            .navigationTitle("Finishing turn")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        guard let target else { return }
                        save(MatchupFinish(target: target, move: move, incomingMove: incoming, conditions: conditions))
                        dismiss()
                    }.disabled(target == nil || incoming.isEmpty || move.isEmpty || conditions.inputIssue != nil)
                }
            }
        }
    }
}
