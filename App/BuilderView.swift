import PokelyticsCore
import SwiftUI

private enum BuilderSheet: String, Identifiable {
    case add, exchange, library, starters, name, favorite
    var id: Self { self }
}

struct BuilderView: View {
    let workspace: Workspace
    #if os(macOS)
    @AppStorage("showTeamOverview") private var showOverview = true
    @AppStorage("compactRoster") private var compactRoster = false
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
            #if os(macOS)
            // On macOS 15 an empty detail can reduce the entire split view to
            // the intrinsic size of its empty state. Keep both panes full height.
            GeometryReader { bounds in
                HSplitView {
                    macRoster
                        .frame(minWidth: 230, idealWidth: 290, maxWidth: 350, maxHeight: .infinity)
                    NavigationStack { editor }
                        .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(width: bounds.size.width, height: bounds.size.height)
            }
            #else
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
            #endif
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

    #if os(macOS)
    private var macRoster: some View {
        List(selection: Binding<UUID?>(
            get: { workspace.selection },
            set: { if let id = $0, workspace.selection != id { workspace.select(id) } }
        )) {
            Section {
                ForEach(workspace.team.members) { member in
                    macMember(member)
                        .tag(member.id)
                        .contextMenu { memberActions(member) }
                }
                .onMove { source, destination in
                    var team = workspace.team
                    team.members.move(fromOffsets: source, toOffset: destination)
                    workspace.commit(team)
                }
                if workspace.team.members.count < 6 {
                    Button { route = .add } label: { Label("Add member", systemImage: "plus") }
                        .accessibilityIdentifier("add-member")
                }
                Button { route = .starters } label: { Label("Browse sets", systemImage: "list.star") }
                    .accessibilityIdentifier("browse-sets")
            } header: {
                HStack {
                    Text(workspace.team.name).font(.headline).lineLimit(1)
                    Spacer()
                    Button {
                        proposedName = workspace.team.name
                        route = .name
                    } label: { Image(systemName: "pencil") }.accessibilityLabel("Rename team")
                }
            }
            if workspace.needsCatalogReview {
                Section("Catalog updated") {
                    Text("Review this team's sets and local validation.")
                    Button("Mark catalog reviewed") { workspace.reviewCatalog() }
                }
            }
            if !workspace.team.members.isEmpty {
                if showOverview { OverviewSummary(workspace: workspace).buttonStyle(.plain) }
                BuilderPicks(workspace: workspace, actions: actions)
            }
        }
        .listStyle(.inset)
        .buttonStyle(.borderless)
        .onDeleteCommand { deletion = workspace.selectedMember }
        .accessibilityIdentifier("team-roster")
    }

    private func macMember(_ member: Member) -> some View {
        let species = workspace.catalog.effectiveSpecies(for: member.set)
        return HStack(spacing: 8) {
            PokemonSprite(species, set: member.set, size: compactRoster ? 30 : 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(label(member)).font(.headline).lineLimit(1)
                if !compactRoster {
                    TypeBadges(species?.types ?? [])
                }
            }
            Spacer(minLength: 2)
            if let item = workspace.catalog.heldItem(member.set.item) {
                HeldItemIcon(id: item.id, size: 20).help(item.name)
            }
            if member.id == workspace.anchor?.memberID {
                Image(systemName: "star.fill").accessibilityLabel("Favorite")
            }
            if member.locked { Image(systemName: "lock.fill").accessibilityLabel("Locked") }
        }
        .padding(.vertical, compactRoster ? 0 : 3)
        .contentShape(Rectangle())
        .accessibilityIdentifier("member-\(member.set.species)")
    }

    @ViewBuilder private func memberActions(_ member: Member) -> some View {
        Button("Edit set") { workspace.editMember(member.id) }
        Button(member.locked ? "Unlock" : "Lock") { workspace.update(member.id) { $0.locked.toggle() } }
        Divider()
        Button("Move up") { move(member, by: -1) }.disabled(workspace.team.members.first?.id == member.id)
        Button("Move down") { move(member, by: 1) }.disabled(workspace.team.members.last?.id == member.id)
        Divider()
        Button("Remove member", role: .destructive) { deletion = member }
    }

    private func move(_ member: Member, by offset: Int) {
        var team = workspace.team
        guard let index = team.members.firstIndex(where: { $0.id == member.id }),
              team.members.indices.contains(index + offset) else { return }
        team.members.swapAt(index, index + offset)
        workspace.commit(team)
    }
    #else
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

    #endif

    @ViewBuilder private var editor: some View {
        if let member = workspace.selectedMember {
            SetEditor(workspace: workspace, memberID: member.id, actions: actions)
                .id(member.id)
        } else {
            #if os(macOS)
            ContentUnavailableView {
                Label("Build your team", systemImage: "person.3")
            } description: {
                Text("Choose a verified set, build around a favorite, or bring in a Showdown team.")
            } actions: {
                VStack(spacing: 10) {
                    Button("Choose a starter set") { route = .starters }
                        .buttonStyle(.borderedProminent)
                    Button("Start with a favorite", action: actions.showFinish)
                        .accessibilityIdentifier("builder-adaptive")
                    Button("Import Showdown text") { route = .exchange }
                        .accessibilityIdentifier("start-import")
                }
                .controlSize(.large)
            }
            #else
            ContentUnavailableView("Choose a member", systemImage: "person.crop.square",
                                   description: Text("Add a species, choose a starter set, or import a Showdown team."))
            #endif
        }
    }
}
