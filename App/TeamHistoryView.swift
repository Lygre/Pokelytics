import PokelyticsCore
import SwiftUI

struct TeamHistoryView: View {
    let workspace: Workspace
    let done: () -> Void
    @State private var issue: String?

    var body: some View {
        let graph = workspace.store.state.graph
        let ids = graph.teamIDs.sorted { $0.uuidString < $1.uuidString }
        List {
            Section {
                Text("Every saved version stays available, including versions from before deletion. Restoring adds a version. Saving a copy starts a separate history.")
            }
            if let issue { Label(issue, systemImage: "exclamationmark.triangle") }
            ForEach(ids, id: \.self) { id in
                let versions = graph.versions.values.filter { $0.teamID == id && !graph.pending.contains($0.id) }
                    .sorted { $0.date > $1.date }
                let heads = graph.heads(for: id)
                Section(versions.compactMap(\.team).first?.name ?? "Deleted team") {
                    if heads.count > 1 {
                        Label("Conflicting versions", systemImage: "arrow.triangle.branch")
                        ForEach(versions.filter { heads.contains($0.id) }) { version in
                            conflict(version, heads: heads)
                        }
                    }
                    ForEach(versions) { version in
                        if let team = version.team {
                            NavigationLink {
                                VersionPreview(workspace: workspace, version: version, team: team, done: done)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(team.name)
                                    Text(version.label).font(.footnote).foregroundStyle(.secondary)
                                    TeamSpriteStrip(sets: team.members.map(\.set), catalog: workspace.catalog)
                                    if heads.contains(version.id) { Text("Current").font(.caption.bold()) }
                                }
                            }
                            .accessibilityIdentifier(version.parents.isEmpty ? "history-root" : "history-\(version.id)")
                        } else {
                            Label(version.label, systemImage: "trash")
                        }
                    }
                }
            }
        }
        .navigationTitle("Version history")
    }

    @ViewBuilder private func conflict(_ version: TeamVersion, heads: Set<UUID>) -> some View {
        VStack(alignment: .leading) {
            Text(version.team?.name ?? "Deletion").bold()
            Text(version.label).font(.footnote)
            if let other = heads.first(where: { id in
                version.id != id && workspace.store.state.graph.versions[id]?.team != nil
            }), version.team != nil {
                NavigationLink("Compare", destination: TeamComparisonView(
                    workspace: workspace, leftID: version.id.uuidString, rightID: other.uuidString))
            }
            if let team = version.team {
                TeamSpriteStrip(sets: team.members.map(\.set), catalog: workspace.catalog)
                Text(ShowdownCodec.export(team, catalog: workspace.catalog))
                    .font(.system(.caption, design: .monospaced))
            }
            Menu("Resolve conflict") {
                Button("Use this version") { resolve(version, heads, .use(version.id)) }
                Button("Keep both") { resolve(version, heads, .keepBoth(version.id)) }
            }.buttonStyle(.borderless)
            Text("Keep both saves each other team as an independent copy. A deletion stays in history.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func resolve(_ version: TeamVersion, _ heads: Set<UUID>, _ choice: Resolution) {
        do { try workspace.resolve(teamID: version.teamID, heads: heads, choice: choice) }
        catch { issue = error.localizedDescription }
    }
}

private struct VersionPreview: View {
    let workspace: Workspace
    let version: TeamVersion
    let team: Team
    let done: () -> Void
    @State private var confirm = false
    @State private var asCopy = false
    @State private var testChoice: RestoreMatchupTests?
    @State private var reviewedDraft: Team?
    @State private var reviewedHeads: Set<UUID>?
    @State private var issue: String?

    var body: some View {
        List {
            Section(version.label) {
                NavigationLink("Compare", destination: TeamComparisonView(workspace: workspace, rightID: version.id.uuidString))
                TeamSpriteStrip(sets: team.members.map(\.set), catalog: workspace.catalog)
                Text(ShowdownCodec.export(team, catalog: workspace.catalog))
                    .font(.system(.subheadline, design: .monospaced)).textSelection(.enabled)
            }
            if !team.allMatchupTests.isEmpty {
                Section("Matchup tests in this version") {
                    MatchupResultsView(team: team, tests: team.allMatchupTests, catalog: workspace.catalog)
                }
            }
            Section {
                if workspace.store.state.graph.heads(for: team.id).count == 1 {
                    if let current = workspace.differingTestsForRestore(team) {
                        Menu("Restore as new version") {
                            Section("Which matchup tests should this team use?") {
                                Button("Keep current tests (\(current.allMatchupTests.count))") {
                                    prepare(choice: .current)
                                }
                                Button("Restore this version’s tests (\(team.allMatchupTests.count))") {
                                    prepare(choice: .historical)
                                }
                            }
                        }
                        .accessibilityIdentifier("history-restore-tests")
                    } else {
                        Button("Restore as new version") { prepare() }
                    }
                }
                Button("Restore as copy") { prepare(copy: true) }
                if let issue { Label(issue, systemImage: "exclamationmark.triangle") }
            }
        }
        .navigationTitle(team.name)
        .onAppear {
            if reviewedHeads == nil { reviewedHeads = workspace.store.state.graph.heads(for: team.id) }
        }
        .confirmationDialog(confirmationTitle, isPresented: $confirm, titleVisibility: .visible) {
            if workspace.dirty {
                Button("Save a copy and restore") { restore(saveCopy: true) }
                if workspace.canKeepDraft { Button("Keep as draft and restore") { restore() } }
                Button("Discard edits and restore", role: .destructive) { restore(discard: true) }
            } else {
                Button("Restore") { restore() }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var confirmationTitle: String {
        switch testChoice {
        case .current: "Restore this roster and keep the current matchup tests?"
        case .historical: "Restore this roster and its saved matchup tests?"
        case nil: "Restore this version?"
        }
    }

    private func prepare(copy: Bool = false, choice: RestoreMatchupTests? = nil) {
        asCopy = copy
        testChoice = choice
        reviewedDraft = workspace.team
        confirm = true
    }

    private func restore(discard: Bool = false, saveCopy: Bool = false) {
        do {
            guard let reviewedHeads, reviewedDraft == workspace.team else { throw LibraryError.stale }
            try workspace.restore(versionID: version.id, asCopy: asCopy, discardCurrent: discard,
                                  expectedHeads: reviewedHeads, saveCurrentAsCopy: saveCopy, matchupTests: testChoice)
            done()
        } catch { issue = error.localizedDescription }
    }
}
