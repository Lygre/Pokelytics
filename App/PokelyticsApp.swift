import PokelyticsCore
import SwiftUI

@main
struct PokelyticsApp: App {
    #if os(macOS)
    @State private var workspace: Workspace?
    #endif

    var body: some Scene {
        #if os(macOS)
        Window("Pokélytics", id: "teams") {
            AppRoot(workspace: $workspace)
                .formStyle(.grouped)
                .frame(minWidth: 820, minHeight: 560)
        }
        .defaultSize(width: 1220, height: 800)
        .commands { MacCommands() }
        Settings {
            if let workspace { MacSettings(workspace: workspace) }
            else { Text("Open the team library first.").padding() }
        }
        #else
        WindowGroup { AppRoot() }
        #endif
    }
}

private struct AppRoot: View {
    @Environment(\.scenePhase) private var phase
    #if os(macOS)
    @Binding var workspace: Workspace?
    #else
    @State private var workspace: Workspace?
    #endif
    @State private var failure: String?
    @State private var attempt = 0

    private var storeName: String {
        #if DEBUG
        // Each UI journey owns a disk store, including its relaunches.
        if let name = ProcessInfo.processInfo.environment["POKELYTICS_UI_STORE"],
           let identifier = UUID(uuidString: name) {
            return "PokelyticsUITests-\(identifier.uuidString)"
        }
        #if os(macOS)
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return "PokelyticsUnitTests-\(ProcessInfo.processInfo.globallyUniqueString)"
        }
        #endif
        #endif
        return "PokelyticsTeamsV1"
    }

    var body: some View {
        Group {
            if let workspace {
                TeamTabs(workspace: workspace)
            } else if let failure {
                ContentUnavailableView {
                    Label("Couldn’t open Pokélytics", systemImage: "externaldrive.badge.exclamationmark")
                } description: {
                    Text("\(failure)\nCheck available storage and install a build with the matching catalog. Your local teams have been kept.")
                } actions: {
                    Button("Try again") { self.failure = nil; attempt += 1 }
                }
            } else {
                ProgressView("Opening offline catalog")
            }
        }
        .task(id: attempt) {
            guard workspace == nil else { return }
            do {
                let catalog = try await Task.detached(priority: .userInitiated) {
                    try Catalog.bundled()
                }.value
                let store = try LibraryBootstrap(legacyName: storeName).open()
                let editor = try Workspace(catalog: catalog, store: store, transport: CloudLibraryTransport.live())
                workspace = editor
                await editor.sync.resumeIfEnabled()
            } catch { failure = error.localizedDescription }
        }
        .onChange(of: phase) { _, value in
            guard let workspace else { return }
            if value != .active { workspace.persistDraft() }
            if value == .background || value == .active {
                Task { await workspace.sync.resumeIfEnabled() }
            }
        }
    }
}

struct TeamTabs: View {
    @Bindable var workspace: Workspace

    var body: some View {
        Group {
            #if os(macOS)
            MacWorkspaceView(workspace: workspace)
            #else
            mobileTabs
            #endif
        }
        // The request outlives list rows, sheets and changes in split-view width.
        .task(id: workspace.builderSearch.token) { await workspace.refreshBuilder() }
        .task(id: MatchupComparison(workspace)) {
            await workspace.matchupMonitor.refresh(MatchupComparison(workspace), catalog: workspace.catalog)
        }
        .alert("Pokélytics", isPresented: Binding(
            get: { workspace.message != nil },
            set: { if !$0 { workspace.message = nil } }
        )) {
            Button("OK") { workspace.message = nil }
        } message: { Text(workspace.message ?? "") }
    }

    #if os(iOS)
    private var mobileTabs: some View {
        TabView(selection: $workspace.destination) {
            BuilderView(workspace: workspace)
                .tabItem { Label("Builder", systemImage: "person.3") }
                .tag(Destination.builder)
            AnalysisView(workspace: workspace, weakness: false)
                .tabItem { Label("Coverage", systemImage: "scope") }
                .tag(Destination.coverage)
            AnalysisView(workspace: workspace, weakness: true)
                .tabItem { Label("Weakness", systemImage: "shield.lefthalf.filled") }
                .tag(Destination.weakness)
            NavigationStack { InsightsView(workspace: workspace) }
                .tabItem { Label("Insights", systemImage: "lightbulb") }
                .tag(Destination.insights)
        }
    }
    #endif
}
