import PokelyticsCore
import SwiftUI

private enum BuilderSheet: String, Identifiable {
    case add, exchange, library, starters, name
    var id: Self { self }
}

struct BuilderView: View {
    let workspace: Workspace
    @Environment(\.horizontalSizeClass) private var width
    @State private var route: BuilderSheet?
    @State private var compactEditor = false
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var deletion: Member?
    @State private var proposedName = ""

    var body: some View {
        Group {
            if width == .regular {
                NavigationSplitView(columnVisibility: $columns) {
                    roster
                        .navigationSplitViewColumnWidth(min: 270, ideal: 340)
                } detail: {
                    NavigationStack { editor }
                }
                .navigationSplitViewStyle(.balanced)
            } else {
                NavigationStack {
                    roster
                        .navigationDestination(isPresented: $compactEditor) { editor }
                }
            }
        }
        .sheet(item: $route) { sheet in
            switch sheet {
            case .add:
                SpeciesBrowser(workspace: workspace) { species in
                    workspace.add(PokemonSet(species: species.id))
                    compactEditor = true
                    route = nil
                }
            case .exchange: ExchangeView(workspace: workspace)
            case .library: LibraryView(workspace: workspace)
            case .starters: SetLibraryView(workspace: workspace)
            case .name:
                NavigationStack {
                    Form { TextField("Team name", text: $proposedName) }
                        .navigationTitle("Name team")
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { route = nil } }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") {
                                    workspace.renameDraft(proposedName)
                                    route = nil
                                }.disabled(proposedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                }
                .presentationDetents([.medium])
            }
        }
        .confirmationDialog("Remove this member?", isPresented: Binding(
            get: { deletion != nil }, set: { if !$0 { deletion = nil } }
        ), titleVisibility: .visible, presenting: deletion) { member in
            Button("Remove \(label(member))", role: .destructive) { workspace.remove(member.id) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func label(_ member: Member) -> String {
        member.set.nickname ?? workspace.catalog.effectiveSpecies(for: member.set)?.name ?? member.set.species
    }

    private var roster: some View {
        List {
            Section {
                Button {
                    proposedName = workspace.team.name
                    route = .name
                } label: {
                    HStack { Text(workspace.team.name).font(.title2.bold()); Spacer(); Image(systemName: "pencil") }
                }
                LabeledContent("Gen 9 OU singles", value: "\(workspace.team.members.count) / 6")
                if workspace.needsCatalogReview {
                    VStack(alignment: .leading) {
                        Text("This team uses an earlier catalog. Review its sets and local validation.")
                        Button("Mark catalog reviewed") { workspace.reviewCatalog() }
                    }
                }
            }

            OverviewSummary(workspace: workspace)

            Section("Roster") {
                ForEach(workspace.team.members) { member in
                    Button {
                        workspace.select(member.id)
                        compactEditor = true
                    } label: {
                        HStack(spacing: 12) {
                            SpeciesMark(types: workspace.catalog.effectiveSpecies(for: member.set)?.types ?? [])
                            VStack(alignment: .leading) {
                                Text(label(member)).font(.headline)
                                Text(typeText(member.set)).font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if member.locked { Image(systemName: "lock.fill").accessibilityLabel("Locked") }
                            if width == .regular && member.id == workspace.selection {
                                Image(systemName: "checkmark").accessibilityLabel("Selected")
                            }
                        }
                        .frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("member-\(member.set.species)")
                    .swipeActions {
                        Button("Remove", role: .destructive) { deletion = member }
                    }
                }
                .onMove { from, to in
                    var next = workspace.team
                    next.members.move(fromOffsets: from, toOffset: to)
                    workspace.commit(next)
                }
                if workspace.team.members.count < 6 {
                    Button { route = .add } label: { Label("Add member", systemImage: "plus") }
                }
                Button { route = .starters } label: {
                    Label(workspace.team.members.isEmpty ? "Choose a starter set" : "Browse sets", systemImage: "list.star")
                }.accessibilityIdentifier("browse-sets")
            }

            if !workspace.team.members.isEmpty { BuilderPicks(workspace: workspace) }

            Section("Team") {
                Button { route = .exchange } label: { Label("Showdown exchange", systemImage: "arrow.left.arrow.right") }
                    .accessibilityIdentifier("exchange")
                Button { route = .library } label: { Label("Saved teams", systemImage: "folder") }
                    .accessibilityIdentifier("saved-teams")
                Button { workspace.save() } label: {
                    Label(workspace.dirty ? "Save changes" : "Save team", systemImage: "square.and.arrow.down")
                }
                if workspace.canUndo {
                    Button { workspace.undo() } label: { Label("Undo last edit", systemImage: "arrow.uturn.backward") }
                }
            }
        }
        .navigationTitle("Builder")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { EditButton() }
        }
    }

    @ViewBuilder private var editor: some View {
        if let member = workspace.selectedMember {
            SetEditor(workspace: workspace, memberID: member.id)
                .id(member.id)
        } else {
            ContentUnavailableView("Choose a member", systemImage: "person.crop.square",
                                   description: Text("Add a species, choose a starter set, or import a Showdown team."))
        }
    }

    private func typeText(_ set: PokemonSet) -> String {
        workspace.catalog.effectiveSpecies(for: set)?.types.map { $0.rawValue.capitalized }.joined(separator: " / ") ?? "Unknown typing"
    }


}

struct SpeciesMark: View {
    let types: [PokeType]

    private var symbol: String {
        switch types.first {
        case .fire: "flame.fill"
        case .water: "drop.fill"
        case .grass: "leaf.fill"
        case .electric: "bolt.fill"
        case .ice: "snowflake"
        case .flying: "wind"
        case .ground, .rock: "mountain.2.fill"
        case .steel: "shield.fill"
        case .bug: "ladybug.fill"
        case .dark, .ghost: "moon.fill"
        case .psychic, .fairy: "sparkles"
        case .fighting: "figure.boxing"
        case .poison: "drop.triangle.fill"
        case .dragon: "hurricane"
        default: "circle.hexagongrid.fill"
        }
    }

    var body: some View {
        Image(systemName: symbol).font(.title3).foregroundStyle(.tint)
            .frame(width: 42, height: 42)
            .background(.tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
            .accessibilityHidden(true)
    }
}
