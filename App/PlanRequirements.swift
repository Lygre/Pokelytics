import PokelyticsCore
import SwiftUI

/// Keep edits isolated until Done. Search is a second, explicit action on
/// the reviewed requirements, whether they came from controls or a prompt.
struct AdaptiveRequirements: View {
    let model: AdaptivePlanner
    @State private var goals: AdaptiveGoals
    @State private var type = PokeType.ground
    @State private var maximum = 2
    @State private var fast: FastSpecialGoal
    @State private var editing = false
    @Environment(\.dismiss) private var dismiss

    init(model: AdaptivePlanner) {
        self.model = model
        _goals = State(initialValue: model.draft)
        _fast = State(initialValue: model.draft.fastSpecial ?? .init(threshold: 350, inclusive: false))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button("Moves, roles, coverage and collection") { editing = true }
                    ForEach(goals.labels(model.catalog), id: \.self) { Text($0).font(.footnote) }
                }
                MatchupRequirementPicker(team: model.workspace.team, required: $goals.completion.requiredMatchupTests)
                Section("Weakness caps · base typing") {
                    Picker("Type", selection: $type) {
                        ForEach(PokeType.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                    Stepper("At most \(maximum) weak", value: $maximum, in: 0...6)
                    Button("Set \(type.rawValue.capitalized) cap") { goals.weaknessCaps[type] = maximum }
                    ForEach(PokeType.allCases, id: \.self) { value in
                        if let cap = goals.weaknessCaps[value] {
                            Button("Remove \(value.rawValue.capitalized) cap of \(cap)", role: .destructive) {
                                goals.weaknessCaps[value] = nil
                            }
                        }
                    }
                }
                Section("Required anywhere") {
                    NavigationLink("Choose species or exact build") { RequiredBuilds(work: model.workspace, goals: $goals) }
                    ForEach(goals.requiredSpecies.sorted(), id: \.self) { id in
                        Button("Remove " + (model.catalog.species[id]?.name ?? id), role: .destructive) { goals.requiredSpecies.remove(id) }
                    }
                    ForEach(goals.requiredBuilds.sorted(), id: \.self) { id in
                        Button("Remove " + id, role: .destructive) { goals.requiredBuilds.remove(id) }
                    }
                }
                if !model.mode.single {
                    Section("Pin a position") {
                        if model.workspace.team.members.count <= 4 {
                            slot("Fifth", $goals.completion.fifth.pinnedSet)
                        }
                        slot("Sixth", $goals.completion.sixth.pinnedSet)
                    }
                }
                Section {
                    Toggle("Require fast special attackers", isOn: Binding(get: { goals.fastSpecial != nil },
                        set: { goals.fastSpecial = $0 ? fast : nil }))
                    if goals.fastSpecial != nil {
                        Stepper("At least \(fast.count)", value: $fast.count, in: 1...6)
                        Picker("Default Speed", selection: $fast.inclusive) {
                            Text("Above").tag(false)
                            Text("At least").tag(true)
                        }
                        TextField("Speed threshold", value: $fast.threshold, format: .number.grouping(.never)).numberPadInput()
                    }
                } footer: {
                    Text("Requires the specified Speed and an equipped ordinary special damaging move. Uncertain moves cannot meet this condition.")
                }
                Button("Clear additional requirements") { goals = .init(completion: goals.completion) }
                Button("Clear all requirements") { goals = .init() }
            }
            .navigationTitle("Review goals")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if goals.fastSpecial != nil { goals.fastSpecial = fast }
                        model.draft = goals
                        dismiss()
                    }.disabled(goals.fastSpecial != nil && !(0...9999).contains(fast.threshold))
                }
            }
            .plannerSheet(isPresented: $editing) {
                CompletionGoalsView(workspace: model.workspace, goals: goals.completion,
                                    save: { goals.completion = $0 }, includeSlots: !model.mode.single)
            }
        }
    }

    @ViewBuilder private func slot(_ label: String, _ value: Binding<String?>) -> some View {
        NavigationLink("Choose \(label.lowercased()) build") {
            RequiredBuilds(work: model.workspace, goals: $goals, choose: { value.wrappedValue = $0 })
        }
        if value.wrappedValue != nil { Button("Unpin " + label.lowercased()) { value.wrappedValue = nil } }
    }
}

private struct RequiredBuilds: View {
    let work: Workspace
    @Binding var goals: AdaptiveGoals
    var choose: ((String) -> Void)?
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let catalog = work.catalog
        let builds = work.searchSources(in: goals.completion.scope).filter {
            query.isEmpty || catalog.finishName($0).localizedCaseInsensitiveContains(query) ||
                $0.id.localizedCaseInsensitiveContains(query)
        }
        List {
            if choose == nil {
                Section("Any set of this form") {
                    let existing = work.team.members.compactMap { catalog.effectiveSpecies(for: $0.set) }
                        .filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
                    let forms = Set(builds.compactMap { catalog.effectiveSpecies(for: $0.set)?.id } + existing.map(\.id))
                    ForEach(forms.sorted(), id: \.self) { id in
                        Button(catalog.species[id]?.name ?? id) { goals.requiredSpecies.insert(id); dismiss() }
                    }
                }
            }
            Section("Exact builds · validation required") {
                ForEach(builds) { build in
                    Button {
                        if let choose { choose(build.id) }
                        else { goals.requiredBuilds.insert(build.id) }
                        dismiss()
                    } label: {
                        VStack(alignment: .leading) {
                            Text(catalog.finishName(build) + " · " + catalog.finishDetail(build))
                            Text(build.set.moves.compactMap { catalog.moves[catalog.resolve($0)]?.name }.formatted()).font(.footnote)
                        }
                    }
                }
            }
        }.searchable(text: $query, prompt: "Name, form or build")
    }
}
