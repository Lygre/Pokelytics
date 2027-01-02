import PokelyticsCore
import SwiftUI

/// Drafts can contain duplicates. Keep one sprite per slot in roster order
/// and expose the same lineup to VoiceOver when the row has no member names.
struct TeamSpriteStrip: View {
    let sets: [PokemonSet]
    let catalog: Catalog

    var body: some View {
        if !sets.isEmpty {
            let forms = sets.map { catalog.effectiveSpecies(for: $0) }
            GeometryReader { bounds in
                let side = max(1, min(36, (bounds.size.width + 4) / CGFloat(sets.count) - 4))
                HStack(spacing: 4) {
                    ForEach(sets.indices, id: \.self) { index in
                        PokemonSprite(forms[index], set: sets[index], size: side)
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: 36)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(sets.indices.map { forms[$0]?.name ?? sets[$0].species }.joined(separator: ", "))
        }
    }
}

private enum NameAction: Identifiable {
    case save, copy, rename(UUID, UUID)
    var id: String {
        switch self {
        case .save: "save"
        case .copy: "copy"
        case .rename(_, let head): head.uuidString
        }
    }
    var title: String {
        switch self {
        case .save: "Save team"
        case .copy: "Save a copy"
        case .rename: "Rename team"
        }
    }
}

struct LibraryView: View {
    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var naming: NameAction?
    @State private var name = ""
    @State private var pending: Team?
    @State private var deleting: TeamVersion?
    @State private var writeError: String?

    var body: some View {
        NavigationStack {
            List {
                if workspace.baseAdvanced {
                    Section("Newer saved work") {
                        Text("Your open draft is unchanged. Saving it adds a separate branch to the version you opened.")
                        if let latest = workspace.store.state.graph.current(workspace.team.id), let value = latest.team {
                            NavigationLink("Compare with saved team") {
                                TeamComparisonView(workspace: workspace, rightID: latest.id.uuidString)
                            }
                            Button("Reload saved team") { switchTo(value) }
                        } else {
                            NavigationLink("Review history") {
                                TeamHistoryView(workspace: workspace, done: { dismiss() })
                            }
                        }
                        Button("Save separately") { name = "\(workspace.team.name) copy"; naming = .copy }
                    }
                }
                Section(workspace.team.name) {
                    Button("Save team") { name = workspace.team.name; naming = .save }
                    Button("Save a copy") { name = "\(workspace.team.name) copy"; naming = .copy }
                    Button("Create team") { switchTo(Team(catalogRevision: workspace.catalog.revision)) }
                }
                Section {
                    NavigationLink {
                        TeamHistoryView(workspace: workspace, done: { dismiss() })
                    } label: {
                        Label("Version history", systemImage: "clock.arrow.circlepath")
                    }
                    NavigationLink {
                        TeamComparisonView(workspace: workspace)
                    } label: {
                        Label("Compare teams", systemImage: "rectangle.split.2x1")
                    }
                    NavigationLink {
                        DraftLibraryView(workspace: workspace, done: { dismiss() })
                    } label: {
                        Label("Unfinished teams (\(workspace.drafts.count))", systemImage: "doc.badge.clock")
                    }
                }
                Section {
                    NavigationLink {
                        SyncSettingsView(sync: workspace.sync)
                    } label: {
                        LabeledContent("iCloud sync", value: workspace.sync.status)
                    }
                    if workspace.store.state.graph.teamIDs.contains(where: { workspace.store.state.graph.heads(for: $0).count > 1 }) {
                        NavigationLink("Compare conflicting saves") {
                            TeamHistoryView(workspace: workspace, done: { dismiss() })
                        }
                    }
                }
                if workspace.store.recoveryCount > 0 {
                    Section("Needs attention") {
                        Text("\(workspace.store.recoveryCount) unrecognized records retained for recovery. Keep this local library and check for an app update.")
                    }
                }
                Section("Saved on this device") {
                    if workspace.savedTeams.isEmpty { Text("Save your current team to add it here.") }
                    ForEach(workspace.savedTeams) { team in
                        HStack {
                            Button { switchTo(team) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(team.name).font(.headline)
                                    Text("\(team.members.count) members · \(team.formatID)")
                                        .font(.subheadline).foregroundStyle(.secondary)
                                    TeamSpriteStrip(sets: team.members.map(\.set), catalog: workspace.catalog)
                                    if team.catalogRevision != workspace.catalog.revision {
                                        Label("Review after catalog update", systemImage: "exclamationmark.circle")
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            }
                            .accessibilityIdentifier("saved-team-\(team.name)")
                            if let displayed = workspace.store.state.graph.current(team.id) {
                                Menu {
                                    Button("Rename") { name = team.name; naming = .rename(team.id, displayed.id) }
                                    Button("Delete", role: .destructive) { deleting = displayed }
                                } label: { Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44) }
                                .accessibilityLabel("Options for \(team.name)")
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                }
                if let issue = writeError ?? workspace.message {
                    Section("Storage") { Label(issue, systemImage: "exclamationmark.triangle") }
                }
            }
            .navigationTitle("Saved teams")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .plannerSheet(item: $naming) { action in
                NavigationStack {
                    Form { TextField("Team name", text: $name) }
                        .navigationTitle(action.title)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { naming = nil } }
                            ToolbarItem(placement: .confirmationAction) { Button("Save") {
                                switch action {
                                case .save: workspace.save(name: name)
                                case .copy: workspace.save(asCopy: true, name: name)
                                case .rename(let id, let head): workspace.renameSaved(id, to: name, expectedHead: head)
                                }
                                naming = nil
                            }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
                        }
                }
                .presentationDetents([.medium])
            }
            .confirmationDialog("Switch teams with unsaved edits?", isPresented: Binding(
                get: { pending != nil }, set: { if !$0 { pending = nil } }
            ), titleVisibility: .visible, presenting: pending) { next in
                Button("Save and switch") {
                    if workspace.save() {
                        let saved = workspace.savedTeams.first { $0.id == next.id }
                        open(saved ?? next)
                    } else { writeError = workspace.message }
                }
                if workspace.canKeepDraft {
                    Button("Keep as draft") {
                        if workspace.open(next, keepAsDraft: true) { dismiss() }
                        else { writeError = workspace.message }
                    }
                }
                Button("Discard edits and switch", role: .destructive) { open(next) }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Delete this saved team?", isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }
            ), titleVisibility: .visible, presenting: deleting) { displayed in
                Button("Delete \(displayed.team?.name ?? "team")", role: .destructive) {
                    workspace.deleteSaved(displayed.teamID, expectedHead: displayed.id)
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private func switchTo(_ next: Team) {
        if workspace.dirty { pending = next }
        else { open(next) }
    }

    private func open(_ next: Team) {
        if workspace.open(next) {
            #if os(macOS)
            workspace.destination = .builder
            #endif
            dismiss()
        }
        else { writeError = workspace.message }
    }
}
