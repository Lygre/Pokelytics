import PokelyticsCore
import SwiftUI

/// A saved row's ID survives edits, deletions and restorations. Keep the
/// version that supplied the visible build in the navigation value.
struct LibraryBuildSelection: Hashable {
    let record: CatalogSet
    private let sourceVersion: UUID?

    @MainActor
    init(_ record: CatalogSet, in workspace: Workspace) {
        self.record = record
        // A detached index may still show a previous build during a refresh.
        // Never attach that row to a newer version with different content.
        let parts = record.id.split(separator: "/")
        guard !record.validated, parts.count == 3, parts[0] == "saved",
              let teamID = UUID(uuidString: String(parts[1])),
              let memberID = UUID(uuidString: String(parts[2])),
              let version = workspace.store.state.graph.current(teamID),
              let team = version.team, team.name == record.purpose,
              team.members.contains(where: { $0.id == memberID && $0.set == record.set }) else {
            sourceVersion = nil
            return
        }
        sourceVersion = version.id
    }

    @MainActor
    func validate(in workspace: Workspace) throws {
        guard !workspace.needsCatalogReview else { throw EditError.review }
        guard !record.validated else { return }
        let graph = workspace.store.state.graph
        guard let sourceVersion, let source = graph.versions[sourceVersion],
              graph.current(source.teamID)?.id == sourceVersion else { throw LibraryError.stale }
    }

    @MainActor
    func add(to workspace: Workspace) throws {
        try validate(in: workspace)
        // The rest of a draft can be incomplete. Block errors such as Species Clause.
        var next = workspace.team
        let member = Member(set: record.set)
        next.members.append(member)
        let errors = TeamValidator.issues(next, catalog: workspace.catalog).filter { $0.severity == .error }
        guard errors.isEmpty else { throw EditError.invalid(errors.map(\.message).joined(separator: "\n")) }
        try workspace.commitAtomically(next, selecting: member.id)
    }
}

/// Shared sheet for the starter, member picker and Insights. Saved builds stay
/// in their own collection even when a local copy matches a catalog build.
struct SetLibraryView: View {
    let workspace: Workspace
    var onApplied: () -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var local = false
    @State private var query = ""
    @State private var species: String?
    @State private var role: String?
    @State private var index: SetLibraryIndex?

    private var teams: [Team]? { local ? workspace.savedTeams : nil }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Collection", selection: $local) {
                        Text("Verified sets").tag(false)
                        Text("Saved sets").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: local) {
                        index = nil
                        species = nil
                        role = nil
                    }
                    if let index {
                        Picker("Species", selection: $species) {
                            Text("All species").tag(nil as String?)
                            ForEach(index.speciesIDs, id: \.self) { id in
                                Text(workspace.catalog.species[id]?.name ?? id).tag(Optional(id))
                            }
                        }
                        Picker("Role", selection: $role) {
                            Text("All roles").tag(nil as String?)
                            ForEach(index.roles, id: \.self) { Text($0).tag(Optional($0)) }
                        }
                    }
                } footer: {
                    Text(local ? "Reusable builds from your saved teams. Their legality has not been verified."
                               : "Each build passed individual Gen 9 OU validation. Check the full roster separately.")
                }
                if let index { results(index) }
                else { ProgressView("Grouping builds") }
            }
            .navigationTitle("Set library")
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Species, role, build or move")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
            .navigationDestination(for: LibraryBuildSelection.self) { selection in
                LibraryBuildDetail(workspace: workspace, selection: selection) {
                    dismiss()
                    onApplied()
                }
            }
            .task(id: teams) {
                let source = teams, catalog = workspace.catalog
                let built = await Task.detached { SetLibraryIndex(catalog: catalog, localTeams: source) }.value
                if !Task.isCancelled { index = built }
            }
        }
    }

    @ViewBuilder private func results(_ index: SetLibraryIndex) -> some View {
        let groups = index.groups(matching: query, species: species, role: role)
        if groups.isEmpty {
            if local && workspace.savedTeams.isEmpty {
                ContentUnavailableView("No saved teams", systemImage: "tray",
                                       description: Text("Save a team to reuse its builds here."))
            } else {
                ContentUnavailableView.search(text: query)
                Button("Clear filters") { query = ""; species = nil; role = nil }
            }
        }
        ForEach(groups) { group in
            Section {
                ForEach(group.records) { record in
                    NavigationLink(value: LibraryBuildSelection(record, in: workspace)) {
                        LibraryBuildRow(record: record, catalog: workspace.catalog)
                    }
                    .accessibilityIdentifier("library-set-\(record.id)")
                }
            } header: {
                Text("\(group.name) · \(group.variantCount) \(group.variantCount == 1 ? "build" : "builds")")
            }
        }
    }
}

private struct LibraryBuildRow: View {
    let record: CatalogSet
    let catalog: Catalog

    var body: some View {
        let set = record.set
        let species = catalog.effectiveSpecies(for: set)
        VStack(alignment: .leading, spacing: 5) {
            BuildHeading(species: species, name: set.nickname ?? species?.name ?? set.species, set: set)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { roleAndItem }
                VStack(alignment: .leading, spacing: 3) { roleAndItem }
            }
            .font(.subheadline.weight(.medium))
            Text(record.purpose).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var roleAndItem: some View {
        Text(record.validated ? record.role : "Saved")
        HeldItemLabel(value: record.set.item, catalog: catalog)
    }
}

private struct LibraryBuildDetail: View {
    let workspace: Workspace
    let selection: LibraryBuildSelection
    let applied: () -> Void
    @State private var problem: String?
    private var record: CatalogSet { selection.record }
    private var catalog: Catalog { workspace.catalog }
    private var species: SpeciesRecord? { catalog.effectiveSpecies(for: record.set) }

    var body: some View {
        List {
            Section {
                LibraryBuildRow(record: record, catalog: catalog)
                if record.validated {
                    Label(record.partners, systemImage: "person.2")
                    Label(record.drawback, systemImage: "exclamationmark.triangle")
                }
                if let species {
                    NavigationLink("Species details") {
                        List { SpeciesDetails(species: species, catalog: catalog, set: record.set) }.navigationTitle(species.name)
                    }
                }
            }
            Section("Build") {
                Text(ShowdownCodec.export(Team(members: [Member(set: record.set)]), catalog: catalog))
                    .font(.system(.subheadline, design: .monospaced))
                    .textSelection(.enabled)
            }
            stats
            roles
            Section("Source and limits") {
                Text(record.source)
                if record.validated {
                    Text("Individual build validated for Gen 9 OU by Pokémon Showdown at \(catalog.sourceRevision).")
                        .textSelection(.enabled)
                } else {
                    Text("Saved locally. Swaps require a matching verified build.")
                }
                Text("Local checks cannot confirm full team legality.")
            }.font(.footnote)
            if workspace.needsCatalogReview {
                Text("Review the updated catalog in Builder before applying a build.")
            } else {
                if workspace.team.members.count < 6 {
                    Button("Add to slot \(workspace.team.members.count + 1)", systemImage: "plus", action: add)
                        .accessibilityIdentifier("library-apply")
                }
                if !workspace.team.members.isEmpty { replacements }
            }
        }
        .navigationTitle(species?.name ?? "Build")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Cannot add this build", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: { Text(problem ?? "") }
    }

    @ViewBuilder private var stats: some View {
        let set = record.set
        if let species, let values = StatCalculator.calculate(set: set, species: species,
            nature: set.nature.flatMap { catalog.natures[catalog.resolve($0)] }) {
            Section("Stats at level \(set.level) · before modifiers") {
                ForEach(Stat.allCases, id: \.self) { stat in
                    LabeledContent(stat.rawValue.uppercased()) {
                        VStack(alignment: .trailing) {
                            Text(values[stat].formatted()).font(.body.monospacedDigit().bold())
                            Text("\(set.evs[stat]) EV · \(set.ivs[stat]) IV").font(.caption.monospacedDigit())
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var roles: some View {
        let evidence = RoleEvidence.collect(set: record.set, catalog: catalog)
        if !evidence.isEmpty {
            Section("Role evidence") {
                ForEach(TeamRole.allCases, id: \.self) { role in
                    if let sources = evidence[role] {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(role.label).font(.subheadline.bold())
                            ForEach(sources, id: \.self) { source in
                                let name = source.isAbility ? catalog.abilities[source.source]?.name : catalog.moves[source.source]?.name
                                Text([name ?? source.source, source.condition].compactMap { $0 }.joined(separator: " · "))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    private var replacements: some View {
        Section("Preview a swap") {
            ForEach(workspace.team.members) { member in
                let form = catalog.effectiveSpecies(for: member.set)
                let id = form?.id ?? member.set.species
                let name = member.set.nickname ?? form?.name ?? id
                NavigationLink {
                    LibrarySwapPreview(workspace: workspace, selection: selection, outgoing: member, applied: applied)
                } label: {
                    HStack {
                        PokemonSprite(form, set: member.set, size: 36)
                        Text(member.locked ? "\(name) · Locked" : "Replace \(name)")
                        if member.locked { Image(systemName: "lock").accessibilityHidden(true) }
                    }
                }
                .disabled(member.locked)
                .accessibilityIdentifier("library-swap-\(id)")
            }
        }
    }

    private func add() {
        do {
            try selection.add(to: workspace)
            applied()
        } catch { problem = error.localizedDescription }
    }
}

/// Only the recommendation engine can approve a replacement. Keep the exact
/// request alongside the preview so a roster or saved-set change invalidates it.
private struct LibrarySwapPreview: View {
    let workspace: Workspace
    let selection: LibraryBuildSelection
    let outgoing: Member
    let applied: () -> Void
    @State private var preview: (RecommendationRequest, Recommendation)?
    @State private var problem: String?
    private var record: CatalogSet { selection.record }

    var body: some View {
        List {
            if let problem { Text(problem) }
            else if let (request, choice) = preview {
                Section("Remove") {
                    BuildHeading(species: workspace.catalog.effectiveSpecies(for: outgoing.set),
                                 name: choice.before.names[outgoing.id] ?? outgoing.set.species, set: outgoing.set,
                                 heldItem: workspace.catalog.heldItem(outgoing.set.item))
                }
                Section("Add") { LibraryBuildRow(record: record, catalog: workspace.catalog) }
                Section("Team change") {
                    Text(choice.validation.rawValue)
                    TypingScoreSummary(score: choice.score)
                    if let gain = choice.score.strongestGain { ScoreExplanation(change: gain) }
                    if let loss = choice.score.strongestLoss { ScoreExplanation(change: loss) }
                    ForEach(choice.score.warningNotes, id: \.text) { ScoreNoteLabel(note: $0) }
                    Text("Full roster legality requires a separate Showdown check.").font(.footnote)
                }
                Button("Confirm swap") { apply(request, choice) }
                    .accessibilityIdentifier("library-confirm-swap")
            } else { ProgressView("Checking the swap") }
        }
        .navigationTitle("Preview swap")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            var options = SearchOptions(mode: .swap)
            options.pinnedSet = record.id
            options.pinnedOutgoing = outgoing.id
            options.scope = record.validated ? .catalog : .saved
            let request = RecommendationRequest(team: workspace.team, options: options, savedTeams: workspace.savedTeams)
            do {
                try selection.validate(in: workspace)
                let report = try await RecommendationEngine.search(request, catalog: workspace.catalog)
                try Task.checkCancellation()
                try selection.validate(in: workspace)
                guard let choice = report.ranked.first, choice.incoming.set == record.set else {
                    problem = report.message ?? "This build cannot replace the selected member."
                    return
                }
                preview = (request, choice)
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }

    private func apply(_ request: RecommendationRequest, _ choice: Recommendation) {
        var team = workspace.team
        do {
            try selection.validate(in: workspace)
            guard workspace.savedTeams == request.savedTeams else { throw RecommendationFailure.stale }
            let change = try RecommendationEngine.apply(choice, currentRequest: request, team: &team,
                                                        catalog: workspace.catalog)
            try workspace.commitAtomically(team, selecting: change.incomingID)
            applied()
        } catch { problem = error.localizedDescription }
    }
}
