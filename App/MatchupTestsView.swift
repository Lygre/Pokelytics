import PokelyticsCore
import SwiftUI

struct MatchupTestsView: View {
    let workspace: Workspace
    @State private var library = false
    @State private var suiteDraft: SuiteDraft?
    @State private var removal: MatchupSuite?
    @State private var failure: String?

    var body: some View {
        let team = workspace.team
        List {
            Section {
                NewMatchupTestButton(workspace: workspace, rule: MatchupRule(kind: .speed),
                                     title: "Add matchup test", identifier: "matchup-add")
                Button { library = true } label: {
                    Label("Suite library", systemImage: "folder")
                }
                .accessibilityIdentifier("matchup-library")
                if !workspace.conflictingSuiteIDs.isEmpty {
                    Label("Resolve conflicting suites in the library.", systemImage: "arrow.triangle.branch")
                        .font(.footnote)
                }
            } header: {
                Text(team.name)
            } footer: {
                Text("Tests run after each team change. You can keep editing and saving when a test fails. Saved versions keep their own tests.")
            }
            let monitor = workspace.matchupMonitor
            if workspace.base != nil, monitor.completed == MatchupComparison(workspace), !monitor.changes.isEmpty {
                DisclosureGroup("Changes since save") {
                    ForEach(monitor.changes.indices, id: \.self) { index in
                        Text(monitor.changes[index]).font(.footnote)
                    }
                }
            }
            if team.allMatchupTests.isEmpty {
                Section("What do you need to keep?") {
                    Text("Set a Speed benchmark, keep a role after losing a teammate, count answers to a threat, survive an attack or check a finish without Tera.")
                    Text("You can also save a test directly from Speed, Threats or Dependencies.")
                        .foregroundStyle(.secondary)
                }
            }
            if !team.matchupTests.isEmpty {
                Section("Team tests") {
                    EditableTests(workspace: workspace, tests: team.matchupTests) { tests in
                        guard team == workspace.team else { throw LibraryError.stale }
                        var next = team
                        next.matchupTests = tests
                        try workspace.commitAtomically(next)
                    }
                }
            }
            ForEach(team.matchupSuites) { suite in
                Section(suite.name) {
                    MatchupResultsView(team: team, tests: suite.tests, catalog: workspace.catalog)
                    Button("Edit team suite") { suiteDraft = SuiteDraft(team: team, suite: suite, local: true) }
                    Menu("Suite actions") {
                        Button("Duplicate on team") {
                            var copy = suite.independentCopy()
                            copy.name += " copy"
                            updateSuites(team.matchupSuites + [copy], in: team)
                        }
                        Button("Save a copy to library") {
                            suiteDraft = SuiteDraft(team: team, suite: suite.independentCopy())
                        }
                        Button("Remove from team", role: .destructive) { removal = suite }
                    }
                }
            }
        }
        .navigationTitle("Matchup tests")
        .inlineNavigationTitle()
        .plannerSheet(isPresented: $library) { MatchupLibrary(workspace: workspace) }
        .plannerSheet(item: $suiteDraft) { draft in MatchupSuiteEditor(workspace: workspace, draft: draft) }
        .confirmationDialog("Remove this suite from the team?", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible, presenting: removal) { suite in
            Button("Remove \(suite.name)", role: .destructive) {
                guard team.matchupSuites.contains(suite) else { failure = LibraryError.stale.localizedDescription; return }
                updateSuites(team.matchupSuites.filter { $0.id != suite.id }, in: team)
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Any copies in the suite library stay available.") }
        .matchupFailure($failure)
    }

    private func updateSuites(_ suites: [MatchupSuite], in team: Team) {
        do {
            guard team == workspace.team else { throw LibraryError.stale }
            var next = team
            next.matchupSuites = suites
            try workspace.commitAtomically(next)
        } catch { failure = error.localizedDescription }
    }
}

private struct EditableTests: View {
    let workspace: Workspace
    let tests: [MatchupTest]
    let save: ([MatchupTest]) throws -> Void
    @State private var editing: MatchupTestDraft?
    @State private var removal: MatchupTest?
    @State private var failure: String?

    var body: some View {
        ForEach(tests) { test in
            MatchupResultsView(team: workspace.team, tests: [test], catalog: workspace.catalog)
            if !test.note.isEmpty { Text(test.note).font(.footnote).foregroundStyle(.secondary) }
            HStack {
                Button("Edit") { editing = MatchupTestDraft(team: workspace.team, test: test) }
                    .accessibilityLabel("Edit " + test.name)
                Button("Duplicate") {
                    var copy = test.independentCopy()
                    copy.name += " copy"
                    editing = MatchupTestDraft(team: workspace.team, test: copy, creating: true)
                }
                .accessibilityLabel("Duplicate " + test.name)
                Button("Delete", role: .destructive) { removal = test }
                    .accessibilityLabel("Delete " + test.name)
            }
            .buttonStyle(.borderless)
        }
        .plannerSheet(item: $editing) { draft in
            MatchupTestEditor(workspace: workspace, draft: draft) { value in
                var next = tests
                if draft.creating { next.append(value) }
                else if let i = next.firstIndex(of: draft.test) { next[i] = value }
                else { throw LibraryError.stale }
                try save(next)
            }
        }
        .confirmationDialog("Delete this matchup test?", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible, presenting: removal) { test in
            Button("Delete \(test.name)", role: .destructive) {
                do {
                    guard tests.contains(test) else { throw LibraryError.stale }
                    try save(tests.filter { $0.id != test.id })
                } catch { failure = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        }
        .matchupFailure($failure)
    }
}

struct SuiteDraft: Identifiable {
    let team: Team
    let suite: MatchupSuite
    var local = false
    var head: UUID?
    var id: UUID { suite.id }
}

struct MatchupSuiteEditor: View {
    let workspace: Workspace
    let draft: SuiteDraft
    @Environment(\.dismiss) private var dismiss
    @State private var suite: MatchupSuite
    @State private var editing: MatchupTestDraft?
    @State private var failure: String?

    init(workspace: Workspace, draft: SuiteDraft) {
        self.workspace = workspace
        self.draft = draft
        _suite = State(initialValue: draft.suite)
    }

    private var name: String { suite.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var available: [MatchupTest] {
        draft.team.allMatchupTests.filter { test in
            !suite.tests.contains { $0.rule == test.rule && $0.name == test.name && $0.note == test.note }
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Suite name", text: $suite.name).accessibilityIdentifier("matchup-suite-name")
                    Button("Add a new test") {
                        editing = MatchupTestDraft(workspace: workspace, rule: MatchupRule(kind: .speed))
                    }
                    if !available.isEmpty {
                        Button("Copy all remaining team tests") { suite.tests += available.map { $0.independentCopy() } }
                            .accessibilityIdentifier("matchup-suite-all")
                        DisclosureGroup("Copy tests from \(draft.team.name)") {
                            ForEach(available) { test in
                                Button { suite.tests.append(test.independentCopy()) } label: {
                                    Label(test.name, systemImage: "plus.circle")
                                }
                            }
                        }
                        .accessibilityIdentifier("matchup-suite-from-team")
                    }
                } footer: {
                    Text(draft.local ? "Edits affect this team only." : "This suite stays in your library. Teams keep independent copies.")
                }
                Section("Tests · \(suite.tests.count)") {
                    if suite.tests.isEmpty { Text("Add at least one test.").foregroundStyle(.secondary) }
                    EditableTests(workspace: workspace, tests: suite.tests) { suite.tests = $0 }
                }
            }
            .navigationTitle(draft.local ? "Edit team suite" : draft.head == nil ? "New library suite" : "Edit library suite")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(name.isEmpty || suite.tests.isEmpty)
                        .accessibilityIdentifier("matchup-suite-save")
                }
            }
            .plannerSheet(item: $editing) { item in
                MatchupTestEditor(workspace: workspace, draft: item) { suite.tests.append($0) }
            }
            .matchupFailure($failure)
        }
    }

    private func save() {
        do {
            var reviewed = suite
            reviewed.name = name
            if draft.local {
                var next = draft.team
                guard workspace.team == next, let index = next.matchupSuites.firstIndex(of: draft.suite) else {
                    throw LibraryError.stale
                }
                next.matchupSuites[index] = reviewed
                try workspace.commitAtomically(next)
            } else {
                try workspace.saveSuite(reviewed, expectedHead: draft.head)
            }
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}
