import PokelyticsCore
import SwiftUI

private enum BuilderSheet: String, Identifiable {
    case add, exchange, library, starters, name, favorite
    var id: Self { self }
}

struct BuilderView: View {
    let workspace: Workspace
    #if os(macOS)
    private let regular = true
    #else
    @Environment(\.horizontalSizeClass) private var width
    private var regular: Bool { width == .regular }
    #endif
    @State private var route: BuilderSheet?
    @State private var compactEditor = false
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var deletion: Member?
    @State private var proposedName = ""
    @State private var comparison: TeammateIntent?
    @State private var planning: PlanningSession?

    private var actions: BuilderActions {
        BuilderActions(preview: { comparison = $0 }, showFavorite: { route = .favorite },
                       showFinish: { planning = PlanningSession(team: workspace.team) })
    }

    var body: some View {
        Group {
            if regular {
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
        .onChange(of: workspace.editorRequest, initial: true) {
            guard workspace.editorRequest != nil else { return }
            compactEditor = true
            workspace.editorRequest = nil
        }
        .onChange(of: workspace.selection) {
            if workspace.selection == nil { compactEditor = false }
        }
        .plannerSheet(item: $comparison) { intent in
            BuilderComparison(workspace: workspace, intent: intent)
        }
        .plannerCover(item: $planning) { session in
            NavigationStack {
                if (4...5).contains(session.original.members.count) &&
                    !(session.original.members.count == 5 && workspace.retainedAdaptive != nil) {
                    TwoPickView(workspace: workspace, session: session) { planning = nil }
                } else {
                    AdaptiveView(workspace: workspace, close: { planning = nil })
                }
            }
        }
        .plannerSheet(item: $route) { sheet in
            switch sheet {
            case .favorite: BuildAroundView(workspace: workspace)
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

            if !regular && !workspace.team.members.isEmpty {
                BuilderPicks(workspace: workspace, actions: actions)
            }

            if workspace.team.members.isEmpty {
                Button("Start with a favorite", action: actions.showFinish).accessibilityIdentifier("builder-adaptive")
            }
            OverviewSummary(workspace: workspace)

            Section("Roster") {
                ForEach(workspace.team.members) { member in
                    Button {
                        workspace.select(member.id)
                        compactEditor = true
                    } label: {
                        HStack(spacing: 12) {
                            BuildHeading(species: workspace.catalog.effectiveSpecies(for: member.set),
                                         name: label(member), set: member.set,
                                         heldItem: workspace.catalog.heldItem(member.set.item))
                                .foregroundStyle(.primary)
                            Spacer()
                            if member.id == workspace.anchor?.memberID {
                                Image(systemName: "star.fill").accessibilityLabel("Favorite")
                            }
                            if member.locked { Image(systemName: "lock.fill").accessibilityLabel("Locked") }
                            if regular && member.id == workspace.selection {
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
            #if os(iOS)
            ToolbarItem(placement: .topBarTrailing) { EditButton() }
            #endif
        }
    }

    @ViewBuilder private var editor: some View {
        if let member = workspace.selectedMember {
            SetEditor(workspace: workspace, memberID: member.id, actions: actions)
                .id(member.id)
        } else {
            ContentUnavailableView("Choose a member", systemImage: "person.crop.square",
                                   description: Text("Add a species, choose a starter set, or import a Showdown team."))
        }
    }
}
