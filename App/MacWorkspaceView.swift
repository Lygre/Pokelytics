#if os(macOS)
import PokelyticsCore
import SwiftUI
import UniformTypeIdentifiers

private enum MacSheet: String, Identifiable {
    case teams, drafts, history, compare, copy, exchange, export
    var id: Self { self }
}

// SwiftUI compares paths across detail stacks when the sidebar changes.
// Keep the same element type as AnalysisView even in sections that only
// push view destinations, or switching away from a threat can trap on macOS.
struct MacDetailStack<Content: View>: View {
    @State private var path: [AnalysisRoute] = []
    @ViewBuilder let content: () -> Content

    var body: some View {
        NavigationStack(path: $path) { content() }
    }
}

struct MacWorkspaceView: View {
    @Bindable var workspace: Workspace
    @State private var sheet: MacSheet?
    @State private var confirmNew = false
    @State private var importing = false
    @State private var importText = ""
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        NavigationSplitView {
            List(selection: $workspace.destination) {
                Section("Team") {
                    ForEach(MacSection.all) { item in
                        Label(item.title, systemImage: item.icon).tag(item.id)
                            .accessibilityIdentifier("section-" + item.title)
                    }
                }
                Section("Library") {
                    libraryLink("Saved teams", "folder", .teams)
                    libraryLink("Drafts", "doc.badge.clock", .drafts)
                    libraryLink("History", "clock.arrow.circlepath", .history)
                    libraryLink("Compare teams", "rectangle.split.2x1", .compare)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 160, ideal: 192, max: 280)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Button { openSettings() } label: {
                    Label(workspace.sync.status, systemImage: workspace.sync.enabled ? "icloud" : "internaldrive")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).padding()
                .help("Library and iCloud settings")
            }
        } detail: {
            Group {
                switch workspace.destination {
                case .builder: BuilderView(workspace: workspace)
                case .coverage: AnalysisView(workspace: workspace, weakness: false)
                case .weakness: AnalysisView(workspace: workspace, weakness: true)
                case .insights: MacDetailStack { InsightsView(workspace: workspace) }
                }
            }
            .navigationTitle(workspace.team.name)
            .navigationSubtitle("Gen 9 OU · \(workspace.team.members.count) / 6" + (workspace.dirty ? " · Edited" : ""))
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { perform(.new) } label: { Label("New team", systemImage: "plus.square") }
                    Button { importText = ""; sheet = .exchange } label: {
                        Label("Showdown exchange", systemImage: "arrow.left.arrow.right")
                    }.accessibilityIdentifier("exchange")
                    Button { perform(.save) } label: { Label("Save team", systemImage: "square.and.arrow.down") }
                        .accessibilityIdentifier("save-team")
                }
            }
        }
        .focusedSceneValue(\.teamActions, MacTeamActions(workspace: workspace, perform: perform))
        .onChange(of: workspace.team.id) { workspace.destination = .builder }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText]) { result in
            do {
                let url = try result.get()
                importText = try MacShowdownFile.read(url)
                sheet = .exchange
            } catch { workspace.message = error.localizedDescription }
        }
        .confirmationDialog("Create a team with unsaved edits?", isPresented: $confirmNew) {
            Button("Save and create team") { if workspace.save() { createTeam() } }
            if workspace.canKeepDraft {
                Button("Keep as draft") { createTeam(keep: true) }
            }
            Button("Discard edits and create team", role: .destructive) { createTeam() }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Choose what to do with your edits to \(workspace.team.name).") }
        .plannerSheet(item: $sheet) { route in
            switch route {
            case .teams: LibraryView(workspace: workspace)
            case .drafts: libraryPage { DraftLibraryView(workspace: workspace, done: done) }
            case .history: libraryPage { TeamHistoryView(workspace: workspace, done: done) }
            case .compare: libraryPage { TeamComparisonView(workspace: workspace) }
            case .exchange: ExchangeView(workspace: workspace, initialText: importText)
            case .export: ExchangeView(workspace: workspace, exporting: true)
            case .copy: MacTeamCopyForm(workspace: workspace, done: done)
            }
        }
    }

    private func libraryLink(_ title: String, _ icon: String, _ route: MacSheet) -> some View {
        Button { sheet = route } label: {
            Label(title, systemImage: icon).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("library-" + route.rawValue)
    }

    private func libraryPage<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        NavigationStack {
            content().toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { sheet = nil } }
            }
        }
    }

    private func perform(_ action: MacTeamAction) {
        guard sheet == nil, !importing, !confirmNew, NSApp.keyWindow?.sheetParent == nil else { return }
        switch action {
        case .new:
            if workspace.dirty { confirmNew = true } else { createTeam() }
        case .save: workspace.save()
        case .copy: sheet = .copy
        case .open: importing = true
        case .export: sheet = .export
        case .destination(let tab): workspace.destination = tab
        }
    }

    private func createTeam(keep: Bool = false) {
        if workspace.open(Team(catalogRevision: workspace.catalog.revision), keepAsDraft: keep) { done() }
    }

    private func done() {
        sheet = nil
        workspace.destination = .builder
    }
}

/// The field and its validation must read the same initial value on first presentation.
private struct MacTeamCopyForm: View {
    let workspace: Workspace
    let done: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var proposedName: String

    init(workspace: Workspace, done: @escaping () -> Void) {
        self.workspace = workspace
        self.done = done
        _proposedName = State(initialValue: workspace.team.name + " copy")
    }

    var body: some View {
        Form {
            TextField("Team name", text: $proposedName)
            if let issue = workspace.message { Text(issue).foregroundStyle(.secondary) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save a copy") {
                    if workspace.save(asCopy: true, name: proposedName) { done() }
                }
                .disabled(proposedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
    }
}

struct MacSettings: View {
    let workspace: Workspace
    @AppStorage("showTeamOverview") private var showOverview = true
    @AppStorage("compactRoster") private var compactRoster = false

    var body: some View {
        TabView {
            SyncSettingsView(sync: workspace.sync)
                .tabItem { Label("iCloud", systemImage: "icloud") }
            Form {
                Section("Builder") {
                    Toggle("Show team overview in the roster", isOn: $showOverview)
                    Toggle("Use compact roster rows", isOn: $compactRoster)
                }
                Section("Local data") {
                    LabeledContent("Offline catalog", value: String(workspace.catalog.revision.prefix(12)))
                    Text("Manage learned priorities in the planner. Your answers stay on this Mac.")
                }
            }.tabItem { Label("General", systemImage: "gearshape") }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 520)
    }
}
#endif
