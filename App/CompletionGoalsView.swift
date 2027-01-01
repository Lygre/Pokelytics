import PokelyticsCore
import SwiftUI

extension Catalog {
    func finishName(_ build: CatalogSet) -> String {
        effectiveSpecies(for: build.set)?.name ?? build.set.species
    }

    func finishDetail(_ build: CatalogSet) -> String {
        let item = heldItem(build.set.item)?.name ?? "No item"
        let identity = build.id.hasPrefix("saved/") ? build.purpose : build.strategyID.replacingOccurrences(of: "-", with: " ").capitalized
        return [identity, item].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

extension CompletionConstraints {
    static let hazardMoves = ["stealthrock", "rapidspin"]

    mutating func useHazards() {
        moves = Self.hazardMoves
    }
}

/// This editor works on a copy. Dismissing it cannot accidentally change the
/// current report or mutate the player's independent Insights preferences.
struct CompletionGoalsView: View {
    let workspace: Workspace
    @State var goals: CompletionConstraints
    let save: (CompletionConstraints) -> Void
    var includeSlots = true
    @Environment(\.dismiss) private var dismiss
    private var catalog: Catalog { workspace.catalog }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button("Stealth Rock + Rapid Spin") { goals.useHazards() }
                        .accessibilityIdentifier("preset-hazards")
                    ForEach(goals.moves, id: \.self) { id in
                        Button(role: .destructive) {
                            goals.moves.removeAll { $0 == id }
                            goals.differentProviders = false
                        } label: {
                            Label("Remove " + (catalog.moves[id]?.name ?? id), systemImage: "minus.circle")
                        }
                    }
                    if goals.moves.count < 2 {
                        NavigationLink("Require a move") {
                            GoalMovePicker(catalog: catalog, selected: $goals.moves)
                        }.accessibilityIdentifier("require-move")
                    }
                    if goals.moves.count == 2 {
                        Toggle("Use different teammates for these moves", isOn: $goals.differentProviders)
                    }
                } header: {
                    Text("Moves on the final team")
                } footer: {
                    Text("Only equipped moves count. Rapid Spin needs to hit to clear hazards. Defog can supply removal but cannot meet a Rapid Spin goal.")
                }
                Section("Whole team") {
                    roleControls("Required team roles", $goals.requiredRoles)
                    typeControls("Keep attacking coverage", $goals.keepCoverage)
                }
                MatchupRequirementPicker(team: workspace.team, required: $goals.requiredMatchupTests)
                if includeSlots {
                Section {
                    if workspace.team.members.count <= 4 { slot("Fifth", $goals.fifth) }
                    slot("Sixth", $goals.sixth)
                } header: {
                    Text("Individual requirements")
                } footer: {
                    Text("Pin a build from the results screen. Use Swap to replace a member or reduce the number already weak to a type.")
                }
                }
                Section {
                    Picker("Search in", selection: $goals.scope) {
                        Text("Catalog").tag(CandidateScope.catalog)
                        Text("Saved teams").tag(CandidateScope.saved)
                        Text("Both").tag(CandidateScope.all)
                    }
                    NavigationLink("Exclude builds and forms") {
                        CompletionExclusions(workspace: workspace, goals: $goals)
                    }
                } header: {
                    Text("Set collection")
                } footer: {
                    Text("Saved builds need matching validation evidence. Copies of a proven build count once.")
                }
                ScoringPreferences(profile: $goals.profile)
                Button("Clear goals, pins and preferences") { goals = CompletionConstraints() }
                    .accessibilityIdentifier("clear-finish-goals")
            }
            .navigationTitle("Goals for six")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { save(goals); dismiss() }.accessibilityIdentifier("finish-goals-done")
                }
            }
        }
    }

    @ViewBuilder private func slot(_ name: String, _ slot: Binding<CompletionSlot>) -> some View {
        roleControls(name + " must supply", slot.roles)
        typeControls(name + " must resist", slot.resist, id: name.lowercased() + "-resist")
    }

    private func typeControls(_ title: String, _ values: Binding<Set<PokeType>>, id: String = "keep-coverage") -> some View {
        DisclosureGroup(title + count(values.wrappedValue.count)) {
            ForEach(PokeType.allCases, id: \.self) { type in
                Toggle(isOn: values.includes(type)) { TypeBadge(type) }
                    .accessibilityIdentifier(id + "-" + type.rawValue)
            }
        }
        .accessibilityIdentifier(id)
    }

    private func roleControls(_ title: String, _ values: Binding<Set<UtilityRole>>) -> some View {
        DisclosureGroup(title + count(values.wrappedValue.count)) {
            ForEach(UtilityRole.allCases, id: \.self) { role in
                Toggle(role.label, isOn: values.includes(role))
            }
        }
    }

    private func count(_ count: Int) -> String { count == 0 ? "" : " (\(count))" }
}

private extension Binding {
    func includes<Element: Hashable & Sendable>(_ element: Element) -> Binding<Bool> where Value == Set<Element> {
        Binding<Bool>(get: { wrappedValue.contains(element) }, set: { on in
            if on { wrappedValue.insert(element) } else { wrappedValue.remove(element) }
        })
    }
}

private struct GoalMovePicker: View {
    let catalog: Catalog
    @Binding var selected: [String]
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let matches = catalog.moves.values.filter {
            $0.eligible && !selected.contains($0.id) && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query))
        }.sorted { $0.name < $1.name }
        List(matches) { move in
            Button(move.name) {
                if selected.count < 2 && !selected.contains(move.id) { selected.append(move.id) }
                dismiss()
            }
            .accessibilityIdentifier("require-" + move.id)
        }
        .catalogFilter(text: $query, prompt: "Find an eligible move", drawer: true)
        .navigationTitle("Require a move")
    }
}

private struct CompletionExclusions: View {
    let workspace: Workspace
    @Binding var goals: CompletionConstraints
    @State private var query = ""

    var body: some View {
        let catalog = workspace.catalog
        let sets = workspace.searchSources(in: goals.scope)
        let matches = sets.filter {
            query.isEmpty || catalog.finishName($0).localizedCaseInsensitiveContains(query)
                || $0.id.localizedCaseInsensitiveContains(query) || $0.purpose.localizedCaseInsensitiveContains(query)
        }
        List {
            Section("Exclude forms from both slots") {
                ForEach(Set(matches.compactMap { catalog.effectiveSpecies(for: $0.set)?.id }).sorted(), id: \.self) { id in
                    Toggle(catalog.species[id]?.name ?? id, isOn: $goals.excludedSpecies.includes(id))
                }
            }
            Section("Exclude individual sources") {
                ForEach(matches) { build in
                    Toggle(isOn: $goals.excludedSets.includes(build.id)) {
                        Text(catalog.finishName(build) + " · " + catalog.finishDetail(build))
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "Find a species or build")
        .navigationTitle("Exclusions")
    }
}
