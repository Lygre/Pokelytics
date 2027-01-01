import PokelyticsCore
import SwiftUI

struct MatchupLibrary: View {
    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var editing: SuiteDraft?
    @State private var applying: SuiteDraft?
    @State private var removing: SuiteDraft?
    @State private var resolution: SuiteResolution?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        editing = SuiteDraft(team: workspace.team, suite: MatchupSuite(name: ""))
                    } label: { Label("New suite", systemImage: "plus") }
                    .accessibilityIdentifier("matchup-suite-new")
                } footer: {
                    Text("Group tests you use often and copy them to other teams. Changes here leave existing team copies untouched.")
                }
                ForEach(workspace.conflictingSuiteIDs, id: \.self) { id in
                    conflict(id)
                }
                ForEach(workspace.savedMatchupSuites) { suite in
                    if let head = workspace.suiteHeads(for: suite.id).first {
                        saved(suite, head: head.id)
                    }
                }
            }
            .navigationTitle("Suite library")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("matchup-library-done")
                }
            }
            .plannerSheet(item: $editing) { item in MatchupSuiteEditor(workspace: workspace, draft: item) }
            .plannerSheet(item: $applying) { item in
                SuiteCopyPreview(workspace: workspace, draft: item)
            }
            .confirmationDialog("Delete this library suite?", isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }
            ), titleVisibility: .visible, presenting: removing) { item in
                Button("Delete \(item.suite.name)", role: .destructive) {
                    guard let head = item.head else { return }
                    do { try workspace.deleteSuite(item.id, expectedHead: head) }
                    catch { failure = error.localizedDescription }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in Text("This deletes the reusable suite. Team copies stay intact.") }
            .confirmationDialog("Resolve this conflict?", isPresented: Binding(
                get: { resolution != nil }, set: { if !$0 { resolution = nil } }
            ), titleVisibility: .visible, presenting: resolution) { item in
                Button("Use this version") { resolve(item, keepOthers: false) }
                Button("Keep all copies") { resolve(item, keepOthers: true) }
                Button("Cancel", role: .cancel) {}
            } message: { item in
                Text("You selected \(item.version.suite?.name ?? "a deletion"). Keeping all copies also saves each other available suite separately.")
            }
            .matchupFailure($failure)
        }
    }

    private func saved(_ suite: MatchupSuite, head: UUID) -> some View {
        let draft = SuiteDraft(team: workspace.team, suite: suite, head: head)
        return Section(suite.name) {
            testList(suite)
            Button("Copy to \(workspace.team.name)") { applying = draft }
                .accessibilityIdentifier("matchup-suite-copy")
            Menu("Manage suite") {
                Button("Edit") { editing = draft }
                Button("Duplicate") {
                    var copy = suite.independentCopy()
                    copy.name += " copy"
                    editing = SuiteDraft(team: workspace.team, suite: copy)
                }
                Button("Delete", role: .destructive) { removing = draft }
            }
        }
    }

    private func testList(_ suite: MatchupSuite) -> some View {
        DisclosureGroup("Tests · \(suite.tests.count)") {
            ForEach(suite.tests) { test in
                VStack(alignment: .leading) {
                    Text(test.name).bold()
                    if test.name != test.rule.suggestedName(workspace.catalog) {
                        Text(test.rule.suggestedName(workspace.catalog)).font(.subheadline)
                    }
                    let details = test.rule.libraryDetails(workspace.catalog)
                    if !details.isEmpty {
                        DisclosureGroup("Requirements") { Text(details).font(.footnote) }
                    }
                    if !test.note.isEmpty { Text(test.note).font(.footnote).foregroundStyle(.secondary) }
                }
            }
        }
    }

    private func conflict(_ id: UUID) -> some View {
        let versions = workspace.suiteHeads(for: id)
        return Section("Conflicting versions") {
            ForEach(versions) { version in
                Label(version.suite?.name ?? "Deletion", systemImage: version.suite == nil ? "trash" : "folder")
                    .font(.headline)
                Text(version.date.formatted(date: .abbreviated, time: .standard)).font(.footnote)
                if let suite = version.suite { testList(suite) }
                Button("Choose this version") {
                    resolution = SuiteResolution(version: version, heads: Set(versions.map(\.id)))
                }
            }
        }
    }

    private func resolve(_ item: SuiteResolution, keepOthers: Bool) {
        do {
            let version = item.version
            try workspace.resolveSuite(version.suiteID, heads: item.heads,
                                       choice: keepOthers ? .keepBoth(version.id) : .use(version.id))
        } catch { failure = error.localizedDescription }
    }
}

private struct SuiteResolution {
    let version: SuiteVersion
    let heads: Set<UUID>
}

private extension MatchupRule {
    func libraryDetails(_ catalog: Catalog) -> String {
        func move(_ id: String) -> String { catalog.moves[id]?.name ?? id }
        func opponent(_ target: ThreatTarget) -> String {
            guard let set = target.knownSet(catalog: catalog) else { return target.testLabel(in: catalog) }
            return ShowdownCodec.export(set, catalog: catalog)
        }
        var lines: [String] = []
        if kind == .answers {
            lines.append(standard.label)
            if standard != .coverage { lines.append("Opposing attack · " + move(incomingMove)) }
        }
        if let target { lines.append(opponent(target)) }
        if !conditions.summary.isEmpty { lines.append(conditions.summary) }
        if !requiredMoves.isEmpty { lines.append("Required moves · " + requiredMoves.map(move).joined(separator: ", ")) }
        if !support.isEmpty { lines.append("Team roles · " + support.map(\.label).joined(separator: ", ")) }
        for finish in finishes {
            lines.append(move(finish.move) + " against " + move(finish.incomingMove))
            lines.append(opponent(finish.target))
            if !finish.conditions.summary.isEmpty { lines.append(finish.conditions.summary) }
        }
        return lines.joined(separator: "\n")
    }
}

/// Missing forms remain explicit. An unrelated roster member is never selected by
/// position, display name, or an inferred role.
enum MatchupAssignment: Hashable {
    case keep, skip, use(String)
}

extension MatchupSuite {
    func remapped(for team: Team, assignments: [UUID: MatchupAssignment], catalog: Catalog) -> Self {
        let forms = team.matchupForms(catalog)
        var next = self
        next.tests = tests.compactMap { original in
            var test = original
            guard test.rule.kind.needsMember, !forms.contains(test.rule.subject) else { return test }
            switch assignments[test.id] ?? .keep {
            case .keep: break
            case .skip: return nil
            case .use(let form):
                if forms.contains(form) {
                    test.rule.subject = form
                    if test.name == original.rule.suggestedName(catalog) {
                        test.name = test.rule.suggestedName(catalog)
                    }
                }
            }
            return test
        }
        return next
    }
}

private struct SuiteCopyPreview: View {
    let workspace: Workspace
    let draft: SuiteDraft
    @Environment(\.dismiss) private var dismiss
    @State private var assignments: [UUID: MatchupAssignment] = [:]
    @State private var failure: String?

    private var forms: [String] { draft.team.matchupForms(workspace.catalog) }
    private var missing: [MatchupTest] {
        draft.suite.tests.filter { $0.rule.kind.needsMember && !forms.contains($0.rule.subject) }
    }
    private var reviewed: MatchupSuite {
        draft.suite.remapped(for: draft.team, assignments: assignments, catalog: workspace.catalog)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Copy \(draft.suite.name) to \(draft.team.name) as an independent group. One Undo removes the copy.")
                }
                if !missing.isEmpty {
                    Section("Missing teammates") {
                        ForEach(missing) { test in
                            let subject = workspace.catalog.species[test.rule.subject]?.name ?? test.rule.subject
                            Picker(test.name, selection: Binding(
                                get: { assignments[test.id] ?? .keep },
                                set: { assignments[test.id] = $0 }
                            )) {
                                Text("Keep \(subject) · Unmet").tag(MatchupAssignment.keep)
                                Text("Skip this test").tag(MatchupAssignment.skip)
                                ForEach(forms, id: \.self) { form in
                                    Text("Use " + (workspace.catalog.species[form]?.name ?? form))
                                        .tag(MatchupAssignment.use(form))
                                }
                            }
                        }
                    }
                }
                Section("Preview · \(reviewed.tests.count) tests") {
                    MatchupResultsView(team: draft.team, tests: reviewed.tests, catalog: workspace.catalog)
                }
            }
            .navigationTitle("Review suite copy")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add to team", action: apply)
                        .disabled(reviewed.tests.isEmpty)
                        .accessibilityIdentifier("matchup-suite-apply")
                }
            }
            .matchupFailure($failure)
        }
    }

    private func apply() {
        do {
            guard let head = draft.head, workspace.suiteHeads(for: draft.id).map(\.id) == [head],
                  workspace.team == draft.team, !reviewed.tests.isEmpty else { throw LibraryError.stale }
            var next = draft.team
            next.matchupSuites.append(reviewed.independentCopy())
            try workspace.commitAtomically(next)
            dismiss()
        } catch { failure = error.localizedDescription }
    }
}
