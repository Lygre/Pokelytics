import PokelyticsCore
import SwiftUI

extension MatchupKind {
    var needsMember: Bool { self == .speed || self == .survival || self == .endgame }
}

extension Team {
    func matchupForms(_ catalog: Catalog) -> [String] {
        var seen = Set<String>()
        return members.compactMap { member in
            guard let id = catalog.effectiveSpecies(for: member.set)?.id, seen.insert(id).inserted else { return nil }
            return id
        }
    }
}

extension MatchupRule {
    func suggestedName(_ catalog: Catalog) -> String {
        let member = catalog.species[subject]?.name ?? subject
        let opponent = target?.testLabel(in: catalog) ?? "opponent"
        switch kind {
        case .speed:
            let goal = benchmark.map { "Speed \($0)" } ?? opponent
            return "\(member) before \(goal)"
        case .resilience: return "Keep \(role.label.lowercased()) after any loss"
        case .answers:
            let label = standard == .coverage ? (count == 1 ? "attacker" : "attackers") : (count == 1 ? "answer" : "answers")
            return "\(count) \(label) against \(opponent)"
        case .survival:
            let move = catalog.moves[incomingMove]?.name ?? incomingMove
            return "\(member) survives \(opponent)’s \(move)"
        case .endgame: return "\(member) finish without Tera"
        }
    }

    func issue(_ catalog: Catalog) -> String? {
        if kind.needsMember && subject.isEmpty { return "Choose a teammate." }
        if kind == .resilience { return nil }
        if kind == .endgame {
            if finishes.isEmpty { return "Add an opposing set and the moves to check." }
            for finish in finishes {
                if finish.target.knownSet(catalog: catalog) == nil { return "Choose a known opponent for each finish." }
                if finish.move.isEmpty || finish.incomingMove.isEmpty { return "Specify both moves for each finish." }
                if let issue = finish.conditions.inputIssue { return issue }
            }
            return nil
        }
        if kind == .speed, let benchmark {
            if !(1...10000).contains(benchmark) { return "Enter a Speed from 1 to 10,000." }
        } else if kind == .answers && standard == .coverage {
            if target == nil { return "Choose an opponent." }
        } else {
            guard target?.knownSet(catalog: catalog) != nil else { return "Choose a known opposing set." }
            if kind != .speed && incomingMove.isEmpty { return "Choose an opposing attack." }
        }
        return conditions.inputIssue
    }
}

struct MatchupTestDraft: Identifiable {
    let team: Team
    let test: MatchupTest
    let creating: Bool
    var id: UUID { test.id }

    init(team: Team, test: MatchupTest, creating: Bool = false) {
        self.team = team
        self.test = test
        self.creating = creating
    }

    @MainActor init(workspace: Workspace, rule: MatchupRule) {
        var rule = rule
        if rule.kind.needsMember && rule.subject.isEmpty {
            rule.subject = workspace.team.matchupForms(workspace.catalog).first ?? ""
        }
        self.init(team: workspace.team, test: MatchupTest(name: "", rule: rule), creating: true)
    }
}

/// Each shortcut captures a draft only when tapped. Preview controls never become
/// live inputs to an already saved test.
struct NewMatchupTestButton: View {
    let workspace: Workspace
    let rule: MatchupRule
    var title = "Save as matchup test"
    var identifier = "save-matchup-test"
    @State private var draft: MatchupTestDraft?

    var body: some View {
        Button { draft = MatchupTestDraft(workspace: workspace, rule: rule) } label: {
            Label(title, systemImage: "plus.circle")
        }
        .accessibilityIdentifier(identifier)
        .plannerSheet(item: $draft) { item in
            MatchupTestEditor(workspace: workspace, draft: item) { test in
                var next = item.team
                next.matchupTests.append(test)
                try workspace.commitAtomically(next)
            }
        }
    }
}

struct MatchupTestEditor: View {
    let workspace: Workspace
    let draft: MatchupTestDraft
    let save: (MatchupTest) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var test: MatchupTest
    @State private var manualSpeed: Bool
    @State private var failure: String?

    init(workspace: Workspace, draft: MatchupTestDraft, save: @escaping (MatchupTest) throws -> Void) {
        self.workspace = workspace
        self.draft = draft
        self.save = save
        var initial = draft.test
        if initial.name == initial.rule.suggestedName(workspace.catalog) { initial.name = "" }
        _test = State(initialValue: initial)
        _manualSpeed = State(initialValue: draft.test.rule.benchmark != nil)
    }

    private var catalog: Catalog { workspace.catalog }
    private var rule: MatchupRule { test.rule }
    private var ready: MatchupTest {
        var result = test
        result.name = test.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.name.isEmpty { result.name = rule.suggestedName(catalog) }
        result.note = test.note.trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }

    private var issue: String? {
        guard draft.team == workspace.team else { return "The team changed. Reopen this test to review it." }
        if rule.kind == .speed && manualSpeed && rule.benchmark == nil {
            return "Enter a Speed from 1 to 10,000."
        }
        return rule.issue(catalog)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Test", selection: Binding(get: { rule.kind }, set: { changeKind($0) })) {
                        ForEach(MatchupKind.allCases, id: \.self) { Text($0.label).tag($0) }
                    }.accessibilityIdentifier("matchup-kind")
                    if rule.kind.needsMember { memberPicker }
                }
                ruleControls
                Section("Remember this matchup") {
                    TextField("Name", text: $test.name, prompt: Text(rule.suggestedName(catalog)))
                        .accessibilityIdentifier("matchup-name")
                    TextField("What went wrong? (optional)", text: $test.note, axis: .vertical)
                        .lineLimit(2...6)
                        .accessibilityIdentifier("matchup-note")
                }
                Section("On this team") {
                    if let issue {
                        Label(issue, systemImage: "info.circle")
                    } else {
                        MatchupResultsView(team: draft.team, tests: [ready], catalog: catalog)
                        Text("You can save an unmet test and fix the team later.").font(.footnote)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(draft.creating ? "New matchup test" : "Edit matchup test")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.accessibilityIdentifier("matchup-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        guard issue == nil else { return }
                        do { try save(ready); dismiss() }
                        catch { failure = error.localizedDescription }
                    }
                    .disabled(issue != nil)
                    .accessibilityIdentifier("matchup-save")
                }
            }
            .matchupFailure($failure)
        }
    }

    private func changeKind(_ kind: MatchupKind) {
        guard kind != rule.kind else { return }
        var next = MatchupRule(kind: kind)
        if kind.needsMember {
            next.subject = rule.subject.isEmpty ? (draft.team.matchupForms(catalog).first ?? "") : rule.subject
        }
        if kind == .speed || kind == .survival || kind == .answers {
            if let set = rule.target?.knownSet(catalog: catalog) {
                next.target = .set(set)
                next.incomingMove = attackOptions(set, catalog).first ?? ""
            }
        }
        test.rule = next
        manualSpeed = false
    }

    private var memberPicker: some View {
        let forms = draft.team.matchupForms(catalog)
        return Picker(rule.kind == .endgame ? "Closer" : "Teammate", selection: $test.rule.subject) {
            if rule.subject.isEmpty { Text("Choose a teammate").tag("") }
            if !rule.subject.isEmpty && !forms.contains(rule.subject) {
                Text((catalog.species[rule.subject]?.name ?? rule.subject) + " · Missing").tag(rule.subject)
            }
            ForEach(forms, id: \.self) { id in Text(catalog.species[id]?.name ?? id).tag(id) }
        }.accessibilityIdentifier("matchup-subject")
    }

    @ViewBuilder private var ruleControls: some View {
        switch rule.kind {
        case .speed:
            Section("Act first at equal priority") {
                Toggle("Use a manual Speed benchmark", isOn: $manualSpeed)
                    .accessibilityIdentifier("matchup-manual-speed")
                    .onChange(of: manualSpeed) {
                        if manualSpeed { test.rule.target = nil }
                        else { test.rule.benchmark = nil }
                    }
                if manualSpeed {
                    TextField("Speed", text: positiveNumber($test.rule.benchmark))
                        .numberPadInput()
                        .accessibilityIdentifier("matchup-benchmark")
                } else { targetPicker }
                Text("A tie does not pass. Trick Room reverses the order.").font(.footnote)
            }
            MatchupConditionsEditor(conditions: $test.rule.conditions, mode: .speed, manual: manualSpeed)
        case .resilience:
            Section("After losing any one teammate") {
                Picker("Keep this role", selection: $test.rule.role) {
                    ForEach(TeamRole.allCases, id: \.self) { Text($0.label).tag($0) }
                }.accessibilityIdentifier("matchup-role")
                Text("Each teammate is benched in turn. At least one other member must still provide the role.")
                    .font(.footnote)
            }
        case .answers:
            Section("Independent answers") {
                Picker("Requirement", selection: $test.rule.standard) {
                    ForEach(AnswerStandard.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .accessibilityIdentifier("matchup-standard")
                .onChange(of: rule.standard) {
                    if rule.standard == .coverage {
                        test.rule.conditions = MatchupConditions()
                    } else if rule.target?.knownSet(catalog: catalog) == nil {
                        test.rule.target = nil
                        test.rule.incomingMove = ""
                    }
                }
                Stepper(rule.count == 1 ? "At least one teammate" : "At least \(rule.count) distinct teammates",
                        value: $test.rule.count, in: 1...6)
                targetPicker
                if rule.standard == .coverage {
                    Text("Count teammates with super-effective coverage against the opponent’s starting typing and known ability. Temporary Tera previews are excluded. A type advantage alone cannot establish a knockout.")
                        .font(.footnote)
                } else {
                    incoming
                    Text("Each teammate must meet the requirement alone. Several moves on one member count once.")
                        .font(.footnote)
                }
            }
            if rule.standard != .coverage {
                MatchupConditionsEditor(conditions: $test.rule.conditions, mode: .answers)
            }
        case .survival:
            Section("Survive the highest damage roll") {
                targetPicker
                incoming
            }
            MatchupConditionsEditor(conditions: $test.rule.conditions, mode: .survival)
        case .endgame:
            MatchupEndgameEditor(workspace: workspace, rule: $test.rule)
        }
    }

    private var targetPicker: some View {
        MatchupTargetButton(workspace: workspace, target: rule.target,
                            allowTyping: rule.kind == .answers && rule.standard == .coverage) { target in
            test.rule.target = target
            test.rule.incomingMove = attackOptions(target.knownSet(catalog: catalog), catalog).first ?? ""
        }
    }

    @ViewBuilder private var incoming: some View {
        if let set = rule.target?.knownSet(catalog: catalog) {
            MatchupMovePicker(label: "Opposing attack", choice: $test.rule.incomingMove,
                              set: set, catalog: catalog)
        }
    }
}

extension View {
    func matchupFailure(_ failure: Binding<String?>) -> some View {
        alert("Couldn’t update matchup tests", isPresented: Binding(
            get: { failure.wrappedValue != nil },
            set: { if !$0 { failure.wrappedValue = nil } }
        )) { Button("OK", role: .cancel) {} } message: { Text(failure.wrappedValue ?? "") }
    }
}
