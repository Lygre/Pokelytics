import Observation
import PokelyticsCore
import SwiftUI

private struct BaselineInput: Hashable {
    let team: Team
    let context: AnalysisContext
}

struct SearchSettings: Equatable {
    var context: AnalysisContext
    var metric: AnalysisIntent
    var desired: Int?
    var memberID: UUID?
    var requirements: [EditGoal] = []
    var requiredMatchupTests: Set<UUID> = []
    var protected: [UUID: Set<EditField>] = [:]
    var allowed = Set(EditKind.allCases)
    var movePool: [UUID: Set<String>] = [:]

    @MainActor init(workspace: Workspace) {
        let team = workspace.team
        let intent = workspace.fixIntent.flatMap { $0.teamID == team.id ? $0 : nil }
        context = intent?.context ?? workspace.analysis.context(for: team.id)
        metric = intent?.metric ?? context.targets.first.map(AnalysisIntent.attackers) ?? .role(.hazardRemoval)
        desired = intent?.desired
        requirements = intent?.requirements ?? []
        requiredMatchupTests = intent?.requiredMatchupTests ?? []
        for id in intent?.protecting ?? [] { protected[id] = EditField.all }
        #if DEBUG
        // The UI suite supplies a deterministic two-move pool. Production uses the full catalog.
        if ProcessInfo.processInfo.environment["POKELYTICS_PAIRED_POOL"] == "1",
           ProcessInfo.processInfo.environment["POKELYTICS_UI_STORE"] != nil,
           team.members.map(\.set.species) == ["kingambit", "irontreads", "dragonite", "primarina", "dragapult", "clefable"] {
            metric = .attackers(.species("corviknight"))
            desired = 3
            requirements = [.init(metric: .role(.hazards), desired: 1), .init(metric: .role(.hazardRemoval), desired: 1)]
            allowed = [.move]
            for (i, member) in team.members.enumerated() {
                protected[member.id] = EditField.all.subtracting(i == 5 ? [.move(2)] : (i == 2 ? [.move(3)] : []))
            }
            movePool = [team.members[2].id: ["firepunch"], team.members[5].id: ["thunderbolt"]]
        }
        if ProcessInfo.processInfo.environment["POKELYTICS_DRAGON_POOL"] == "1",
           ProcessInfo.processInfo.environment["POKELYTICS_UI_STORE"] != nil,
           let dragon = team.members.first(where: { $0.set.species == "dragonite" }) {
            metric = .speed(270)
            desired = 1
            memberID = dragon.id
            allowed = [.evs, .nature]
            for member in team.members where member.id != dragon.id { protected[member.id] = EditField.all }
        }
        #endif
        if let anchor = workspace.anchor { protected[anchor.memberID] = EditField.all }
    }

    func request(team: Team, desired: Int) -> EditRequest {
        EditRequest(team: team, goal: EditGoal(metric: metric, desired: desired, memberID: memberID),
                    context: context, constraints: requirements, protected: protected, allowed: allowed, movePool: movePool,
                    requiredMatchupTests: requiredMatchupTests)
    }
}

@MainActor @Observable
final class EditSession {
    private let workspace: Workspace
    // SwiftUI can coalesce two changes into one render. Invalidate at mutation
    // time so changing a setting back can never resurrect an earlier plan.
    var settings: SearchSettings {
        didSet {
            if oldValue != settings { stop(in: workspace, clear: true) }
        }
    }

    init(workspace: Workspace) {
        self.workspace = workspace
        settings = SearchSettings(workspace: workspace)
    }

    var quick: EditReport?
    var deep: EditReport?
    var progress: SearchProgress?
    var request: EditRequest?
    var error: String?
    private var task: Task<Void, Never>?
    private var generation = UUID()

    func stop(in workspace: Workspace, clear: Bool) {
        task?.cancel()
        task = nil
        generation = UUID()
        progress = nil
        error = nil
        if clear {
            if workspace.activeEditID == request?.id { workspace.activeEditID = nil }
            request = nil
            quick = nil
            deep = nil
        }
    }

    func run(_ next: EditRequest, deepSearch: Bool, in workspace: Workspace) {
        let continuing = deepSearch && quick != nil && request?.team == next.team
            && request?.id == workspace.activeEditID && request?.goal == next.goal
            && request?.constraints == next.constraints && request?.context == next.context
            && request?.protected == next.protected && request?.allowed == next.allowed
            && request?.movePool == next.movePool && request?.profile == next.profile
            && request?.requiredMatchupTests == next.requiredMatchupTests
        stop(in: workspace, clear: !continuing)
        let current = request ?? next
        let token = generation, catalog = workspace.catalog
        request = current
        workspace.activeEditID = current.id
        progress = .init()
        if deepSearch { deep = nil }
        task = Task { [weak self] in
            do {
                let report: EditReport
                if deepSearch {
                    if !continuing {
                        let first = try await EditSearch.quick(current, catalog: catalog)
                        guard !Task.isCancelled, self?.generation == token,
                              workspace.activeEditID == current.id else { return }
                        self?.quick = first
                    }
                    report = try await DeepEditSearch.run(current, catalog: catalog) { [weak self] update in
                        Task { @MainActor in
                            guard self?.generation == token, self?.progress != nil else { return }
                            self?.progress = update
                        }
                    }
                } else {
                    report = try await EditSearch.quick(current, catalog: catalog)
                }
                guard !Task.isCancelled, let self, generation == token else { return }
                progress = nil
                guard workspace.activeEditID == current.id, workspace.team == current.team else {
                    stop(in: workspace, clear: true)
                    return
                }
                if deepSearch { deep = report } else { quick = report }
            } catch {
                guard !Task.isCancelled, let self, generation == token else { return }
                progress = nil
                self.error = error.localizedDescription
            }
        }
    }
}

struct KeepRosterView: View {
    let workspace: Workspace
    @Binding var action: InsightAction
    @State private var session: EditSession
    @State private var preview: EditPlan?
    @State private var addingRequirement = false
    @State private var baseline: TeamReport?

    init(workspace: Workspace, action: Binding<InsightAction>) {
        _action = action
        self.workspace = workspace
        _session = State(initialValue: EditSession(workspace: workspace))
    }

    private var settings: SearchSettings {
        get { session.settings }
        nonmutating set { session.settings = newValue }
    }

    private var team: Team { workspace.team }
    private var limit: Int { settings.memberID == nil ? team.members.count : 1 }
    private var goal: EditGoal { EditGoal(metric: settings.metric, desired: 0, memberID: settings.memberID) }
    private var current: Int { baseline.map { goal.count(in: $0) } ?? 0 }
    private var desired: Int {
        settings.desired ?? (goal.decreasing ? max(0, current - 1) : min(limit, current + 1))
    }

    var body: some View {
        // The list owns the modal and the task. A recycled row cannot cancel the search.
        List {
            Section { InsightPicker(count: team.members.count, action: $action) }
            if let issue = TeamValidator.issues(team, catalog: workspace.catalog).first(where: { $0.severity != .warning }) {
                Section("Review \(issue.field)") {
                    Text(issue.message)
                    Button("Open Builder") {
                        if let id = issue.memberID { workspace.select(id) }
                        workspace.destination = .builder
                    }
                }
            } else if workspace.needsCatalogReview {
                Button("Review the current catalog in Builder") { workspace.destination = .builder }
            } else {
                controls
                results
                protections
            }
        }
        .task(id: BaselineInput(team: team, context: settings.request(team: team, desired: 0).context)) {
            let input = settings.request(team: team, desired: 0)
            let catalog = workspace.catalog
            baseline = nil
            let report = await Task.detached { TeamReport.make(team: input.team, context: input.context, catalog: catalog) }.value
            if !Task.isCancelled { baseline = report }
        }
        .onChange(of: workspace.activeEditID) {
            if let id = session.request?.id, workspace.activeEditID != id {
                preview = nil
                session.stop(in: workspace, clear: true)
            }
        }
        .onDisappear { session.stop(in: workspace, clear: true) }
        .plannerSheet(item: $preview) { plan in
            if let request = session.request { EditPlanPreview(workspace: workspace, request: request, plan: plan) }
        }
        .plannerSheet(isPresented: $addingRequirement) {
            RequirementSheet(workspace: workspace, context: settings.context) { condition in
                if !settings.requirements.contains(condition) { settings.requirements.append(condition) }
            }
        }
    }

    @ViewBuilder private var controls: some View {
        Section("Goal") {
            GoalPicker(workspace: workspace, context: settings.context, metric: $session.settings.metric, memberID: $session.settings.memberID)
                .onChange(of: settings.metric) { settings.desired = nil }
                .onChange(of: settings.memberID) { settings.desired = nil }
            Stepper("Target · \(desired)", value: Binding(get: { desired }, set: { settings.desired = $0 }),
                    in: (goal.decreasing ? 0 : 1)...max(1, limit))
            if let baseline {
                LabeledContent("Keep unchanged", value: "\(current) of \(limit)")
                if !baseline.canSearch { Text(baseline.limitations.joined(separator: " ")).foregroundStyle(.secondary) }
            }
            if settings.context.scenario != .base {
                let scenario = settings.context.scenario
                Text(scenario.withAbilities ? "With known abilities" : "Base typing")
                if let tera = scenario.tera {
                    LabeledContent("Tera · \(baseline?.base.names[tera.memberID] ?? "Member")") {
                        TypeBadge(tera: tera.type)
                    }
                }
                if let tera = scenario.opposingTera {
                    LabeledContent("Opponent Tera") { TypeBadge(tera: tera) }
                }
                if scenario.trickRoom { Text("Trick Room · earlier at equal priority") }
                ForEach(team.members) { member in
                    if let line = baseline?.speeds[member.id], !line.factors.isEmpty {
                        Text(member.set.species + " · " + line.factors.joined(separator: ", "))
                    }
                }
                Button("Return to base conditions") { settings.context = AnalysisContext(targets: settings.context.targets) }
            }
        }
        MatchupRequirementPicker(team: team, required: $session.settings.requiredMatchupTests)
        Section {
            if let update = session.progress {
                ProgressView(update.phase)
                Text("\(update.generated) generated · \(update.evaluated) checked").font(.caption.monospacedDigit())
                Button("Cancel search", role: .cancel) { session.stop(in: workspace, clear: false) }
            } else {
                Button(session.error == nil ? "Quick search" : "Retry quick search") {
                    run(false)
                }.accessibilityIdentifier("run-quick").disabled(baseline?.canSearch != true)
                Button("Deep Search") { run(true) }.disabled(baseline?.canSearch != true)
                    .accessibilityIdentifier("run-deep")
                if let error = session.error { Text(error) }
            }
        } footer: {
            Text("Quick checks single edits, bundles and pairs. Deep combines fields and can change up to six members. Review changes before applying.")
        }
    }

    private func run(_ deep: Bool) {
        session.run(settings.request(team: team, desired: desired), deepSearch: deep, in: workspace)
    }

    @ViewBuilder private var results: some View {
        if let quick = session.quick { section(quick, title: "Quick", prefix: "quick") }
        if let deep = session.deep { section(deep, title: "Deep alternatives", prefix: "deep") }
    }

    private func natureChanges(_ plan: EditPlan) -> String {
        plan.edits.compactMap { edit -> String? in
            guard edit.fields.contains(.nature), let nature = edit.proposed.nature,
                  let name = workspace.catalog.natures[nature]?.name else { return nil }
            return "\(name) Nature"
        }.joined(separator: ", ")
    }

    private func section(_ report: EditReport, title: String, prefix: String) -> some View {
        Section(title) {
            if report.results.isEmpty {
                Text(report.partials.isEmpty ? "No additional plans found within this search." : "Partial improvements only")
                    .accessibilityIdentifier(prefix + "-no-results")
                Text("Review the requested count, allowed fields and requirements. Protected fields stay fixed.")
                    .font(.subheadline).foregroundStyle(.secondary)
                ForEach(report.rejected.keys.filter { $0.hasPrefix("Matchup test · ") }.sorted(), id: \.self) { key in
                    LabeledContent(key, value: "\(report.rejected[key, default: 0]) excluded")
                }
            }
            let plans = report.results + report.partials
            ForEach(Array(plans.enumerated()), id: \.element.id) { index, plan in
                Button { preview = plan } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        TeamSpriteStrip(sets: plan.edits.map(\.original), catalog: workspace.catalog)
                            .accessibilityHidden(true)
                        Text(plan.edits.compactMap { plan.before.base.names[$0.memberID] }.joined(separator: " + ")).bold()
                        Text("\(plan.beforeCount) → \(plan.afterCount) · \(plan.fieldCount) field changes")
                        if let cost = plan.warnings.first {
                            Text(cost).font(.footnote)
                        } else if let note = plan.score.warningNotes.first {
                            ScoreNoteLabel(note: note).font(.footnote)
                        }
                    }
                }.accessibilityIdentifier("\(prefix)-plan-\(index)")
                    .accessibilityValue(natureChanges(plan))
            }
            let p = report.progress
            DisclosureGroup("\(p.evaluated) checked · \(report.limited ? "Limited search" : "Search details")") {
                Text(report.limits)
                Text("\(p.members) available members · \(p.generated) generated · \(p.shortlisted) shortlisted · \(p.composed) combinations · \(p.pruned) cutoffs · up to \(p.depth) members")
                ForEach(report.rejected.keys.sorted(), id: \.self) { key in
                    LabeledContent(key, value: "\(report.rejected[key] ?? 0)")
                }
            }.font(.subheadline)
        }
    }

    @ViewBuilder private var protections: some View {
        Section("Requirements") {
            ForEach(settings.requirements, id: \.self) { requirement in
                Button(role: .destructive) { settings.requirements.removeAll { $0 == requirement } } label: {
                    let name = requirement.memberID.flatMap { baseline?.base.names[$0] } ?? "Team"
                    let label = requirement.label(catalog: workspace.catalog, trickRoom: settings.context.scenario.trickRoom)
                    Label("\(name) · \(label) \(requirement.decreasing ? "≤" : "≥") \(requirement.desired)", systemImage: "minus.circle")
                }
            }
            Button("Add requirement") { addingRequirement = true }
        }
        Section("Allowed changes") {
            ForEach(EditKind.allCases, id: \.self) { kind in
                Toggle(kind == .evs ? "EV spread" : kind.rawValue.capitalized, isOn: Binding(
                    get: { settings.allowed.contains(kind) },
                    set: { if $0 { settings.allowed.insert(kind) } else { settings.allowed.remove(kind) } }))
            }
        }
        Section("Protect members and fields") {
            ForEach(team.members) { member in
                let species = workspace.catalog.effectiveSpecies(for: member.set)
                let name = species?.name ?? member.set.species
                if member.locked || member.id == workspace.anchor?.memberID {
                    HStack {
                        PokemonSprite(species, set: member.set, size: 36)
                        Text(name + (member.locked ? " · Locked in Builder" : " · Build Around favorite"))
                        Image(systemName: "lock.fill").accessibilityHidden(true)
                    }
                } else {
                    DisclosureGroup {
                        Toggle("Protect all", isOn: Binding(get: { settings.protected[member.id] == EditField.all },
                            set: { settings.protected[member.id] = $0 ? EditField.all : [] }))
                        ForEach(EditField.all.sorted { $0.index < $1.index }, id: \.self) { field in
                            fieldToggle(field, member: member)
                        }
                    } label: {
                        HStack {
                            PokemonSprite(species, set: member.set, size: 36)
                            Text(name)
                        }
                    }
                }
            }
        }
    }

    private func fieldToggle(_ field: EditField, member: Member) -> some View {
        let protected = Binding(
            get: { settings.protected[member.id]?.contains(field) == true },
            set: { on in
                if on { settings.protected[member.id, default: []].insert(field) }
                else { settings.protected[member.id]?.remove(field) }
            })
        return Toggle(isOn: protected) {
            HStack(spacing: 6) {
                if let type = field.moveType(in: member.set, catalog: workspace.catalog) { TypeIcon(type) }
                if field == .item, let item = workspace.catalog.heldItem(member.set.item) {
                    HeldItemIcon(id: item.id)
                }
                Text(field.title + " · " + field.value(in: member.set, catalog: workspace.catalog))
            }
        }
    }
}

private struct GoalPicker: View {
    let workspace: Workspace
    let context: AnalysisContext
    @Binding var metric: EditMetric
    @Binding var memberID: UUID?
    @State private var speed = 270

    var body: some View {
        let label = EditGoal(metric: metric, desired: 0).label(catalog: workspace.catalog, trickRoom: context.scenario.trickRoom)
        Menu {
            if !context.targets.isEmpty {
                Menu("Attackers against opponent") {
                    ForEach(context.targets, id: \.self) { opponent in
                        Button(opponent.name(catalog: workspace.catalog)) { metric = .attackers(opponent) }
                    }
                }
            }
            Menu("Attackers against type") {
                ForEach(PokeType.allCases, id: \.self) { type in
                    Button { metric = .attackers(.types([type])) } label: { TypeMenuLabel(type) }
                }
            }
            Menu("Add resistance or immunity") {
                ForEach(PokeType.allCases, id: \.self) { type in
                    Button { metric = .resistance(type) } label: { TypeMenuLabel(type) }
                }
            }
            Menu("Reduce weaknesses") {
                ForEach(PokeType.allCases, id: \.self) { type in
                    Button { metric = .weakness(type) } label: { TypeMenuLabel(type) }
                }
            }
            Menu("Add role") {
                ForEach(TeamRole.allCases, id: \.self) { role in Button(role.label) { metric = .role(role) } }
            }
            Button("Speed benchmark") { metric = .speed(context.benchmark ?? speed) }
        } label: {
            HStack {
                goalIcon.accessibilityHidden(true)
                Text(label)
            }
        }
        if case .speed(let number) = metric {
            LabeledContent("Speed benchmark") {
                TextField("Speed", value: Binding(get: { number }, set: { speed = $0; metric = .speed($0) }), format: .number)
                    .numberPadInput().multilineTextAlignment(.trailing)
            }
        }
        Picker("Applies to", selection: $memberID) {
            Text("Whole team").tag(UUID?.none)
            ForEach(workspace.team.members) { member in
                Text(member.set.nickname ?? workspace.catalog.effectiveSpecies(for: member.set)?.name ?? member.set.species)
                    .tag(Optional(member.id))
            }
        }
        if context.targets.isEmpty {
            Text("Pin an opponent in Coverage to request a specific matchup.").font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var goalIcon: some View {
        let catalog = workspace.catalog
        switch metric {
        case .resistance(let type), .weakness(let type):
            TypeIcon(type)
        case .attackers(let target):
            switch target {
            case .types:
                HStack(spacing: 3) {
                    ForEach(target.typing(catalog: catalog), id: \.self) { TypeIcon($0) }
                }
            case .species, .template, .set:
                PokemonSprite(target.form(in: catalog), set: target.knownSet(catalog: catalog), size: 36)
            }
        case .role, .speed:
            Image(systemName: "scope")
        }
    }
}

private struct RequirementSheet: View {
    let workspace: Workspace
    let context: AnalysisContext
    let add: (EditGoal) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var metric: EditMetric = .role(.hazards)
    @State private var desired = 1
    @State private var member: UUID?

    var body: some View {
        NavigationStack {
            Form {
                GoalPicker(workspace: workspace, context: context, metric: $metric, memberID: $member)
                    .onChange(of: member) { desired = 1 }
                    .onChange(of: metric) { desired = 1 }
                let decreasing = EditGoal(metric: metric, desired: desired).decreasing
                Stepper("\(decreasing ? "At most" : "At least") \(desired)", value: $desired,
                        in: (decreasing ? 0 : 1)...(member == nil ? max(1, workspace.team.members.count) : 1))
            }
            .navigationTitle("Requirement")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { add(EditGoal(metric: metric, desired: desired, memberID: member)); dismiss() }
                }
            }
        }
    }
}
