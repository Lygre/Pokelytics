import PokelyticsCore
import SwiftUI

enum PlanningMode: String, Hashable {
    case starter = "Start with a favorite"
    case add = "Next teammate"
    case swap = "Compare swaps"
    case bounded = "Plan the remaining slots"
    case finish = "Finish the Six"

    static func options(_ count: Int) -> [Self] {
        switch count {
        case 0: [.starter]
        case 1...3: [.add, .bounded]
        case 4...5: [.finish, .add]
        default: [.swap]
        }
    }

    var single: Bool { self == .add || self == .swap }
}

extension AdaptivePlanner {
    /// Switching modes does not allow a fifth-slot condition to leak into
    /// an ordinary Add, or the Insights query to prune a bounded beam.
    func changeMode(_ next: PlanningMode) {
        guard next != mode, PlanningMode.options(workspace.team.members.count).contains(next) else { return }
        invalidate()
        if mode.single { singleDraft = draft } else { finishDraft = draft }
        mode = next
        draft = next.single ? singleDraft : finishDraft
        reviewed = nil
        order = .explore
    }

    var effectiveSingleOptions: SearchOptions {
        let goals = draft
        var options = singleOptions
        options.mode = mode == .swap ? .swap : .add
        if options.mode == .add { options.pinnedOutgoing = nil }
        options.scope = goals.completion.scope
        options.profile = goals.completion.profile
        options.excludedSets = goals.completion.excludedSets
        options.excludedSpecies = goals.completion.excludedSpecies
        options.requiredMatchupTests = goals.completion.requiredMatchupTests
        return options
    }

    var singleLabels: [String] {
        let active = effectiveSingleOptions
        var labels = [String]()
        if !active.query.isEmpty { labels.append("Search · " + active.query) }
        if let species = active.species { labels.append(catalog.species[species]?.name ?? species) }
        if let id = active.pinnedSet { labels.append("Incoming · " + id) }
        if let id = active.pinnedOutgoing, let member = workspace.team.members.first(where: { $0.id == id }) {
            labels.append("Replace " + (catalog.effectiveSpecies(for: member.set)?.name ?? member.set.species))
        }
        for role in UtilityRole.allCases {
            if active.candidateRoles.contains(role) { labels.append("Incoming · " + role.label) }
            if active.requiredRoles.contains(role) { labels.append("Team · " + role.label) }
        }
        for type in PokeType.allCases {
            let label = type.rawValue.capitalized
            if active.keepCoverage.contains(type) { labels.append("Cover " + label) }
            if active.resist.contains(type) { labels.append("Resist " + label) }
            if active.reduceWeaknesses.contains(type) { labels.append("Reduce " + label + " weaknesses") }
        }
        return labels
    }

    func solveSingle(_ snapshot: PlannerInput, _ goals: AdaptiveGoals) async throws -> AdaptivePool {
        let work = workspace
        let options = effectiveSingleOptions
        // Normalize the default mode without discarding request-specific
        // filters. A non-matching request always gets its own search model.
        let matching = [sourceSearch, work.builderSearch, singles].compactMap { $0 }.first { model in
            guard model.currentReport(in: work) != nil, let request = model.request else { return false }
            var active = request.options
            active.mode = request.mode
            return active == options
        }
        let model = matching ?? InsightsModel()
        singles = model
        if matching == nil {
            model.options = options
            await model.refresh(team: work.protectedTeam, catalog: catalog, savedTeams: work.savedTeams,
                                index: work.recommendationIndex, anchorToken: work.anchorToken)
        }
        try Task.checkCancellation()
        guard let report = model.currentReport(in: work), let request = model.request else {
            throw RecommendationFailure.stale
        }
        return try await background { [catalog] in
            try AdaptiveEngine.singles(report, request: request, goals: goals, pins: snapshot.pins, catalog: catalog)
        }
    }

    func solveBounded(_ snapshot: PlannerInput, _ goals: AdaptiveGoals) async throws -> AdaptivePool {
        let request = CompletionRequest(team: snapshot.team, constraints: goals.completion,
                                        savedTeams: snapshot.saved == nil ? [] : workspace.savedTeams,
                                        anchor: workspace.anchor)
        let index = workspace.recommendationIndex, width = beamWidth
        return try await background { [catalog] in
            try await AdaptiveEngine.bounded(request, goals: goals, pins: snapshot.pins, catalog: catalog,
                                             index: index.value(), width: width)
        }
    }

    func applySingle(_ row: PlanRow) throws {
        guard !row.isCurrent, let report = singles.currentReport(in: workspace), let request = singles.request,
              request.id == pool?.sourceRequestID, report.ranked.indices.contains(row.index),
              report.ranked[row.index].incoming == row.incoming.first,
              report.ranked[row.index].outgoingID == row.outgoingID else { throw RecommendationFailure.stale }
        try workspace.apply(report.ranked[row.index], currentRequest: request)
    }

    func keepSix() {
        let goals = PokeType.allCases.compactMap { type in
            draft.weaknessCaps[type].map { EditGoal(metric: .weakness(type), desired: $0) }
        } + UtilityRole.allCases.filter(draft.completion.requiredRoles.contains).compactMap { role in
            TeamRole(rawValue: role.rawValue).map { EditGoal(metric: .role($0), desired: 1) }
        }
        let first = goals.first ?? EditGoal(metric: .role(.hazardRemoval), desired: 1)
        workspace.requestFix(first.metric, context: AnalysisContext(targets: live.pins),
                             desired: first.desired, requirements: Array(goals.dropFirst()),
                             requiredMatchupTests: draft.completion.requiredMatchupTests)
    }

    /// Empty drafts can only start from a chosen, real set. Confirm it using
    /// the existing Add path before installing the temporary favorite policy.
    func startFavorite(_ build: CatalogSet, input: PlannerInput) async throws {
        guard input.team.members.isEmpty, input == live, build.validated else { throw RecommendationFailure.stale }
        let model = InsightsModel()
        model.options.pinnedSet = build.id
        await model.refresh(team: input.team, catalog: catalog, savedTeams: workspace.savedTeams,
                            index: workspace.recommendationIndex, anchorToken: input.anchor)
        guard input == live, !Task.isCancelled, let request = model.request,
              let choice = model.currentReport(in: workspace)?.ranked.first(where: { $0.incoming == build }) else {
            throw RecommendationFailure.noLongerEligible
        }
        try workspace.apply(choice, currentRequest: request)
        if let id = workspace.selection { try workspace.beginPlan(memberID: id, policy: .exact) }
        changeMode(.add)
    }
}

struct RosterPreview: View {
    let model: AdaptivePlanner
    let row: PlanRow
    let close: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    var body: some View {
        NavigationStack {
            List {
                if let team = try? model.checked(row) {
                    MatchupChanges(before: model.workspace.team, after: team, catalog: model.catalog)
                    Section { PlanCard(model: model, row: row, detailed: true, selectable: false) }
                    Section(model.pool?.readiness.evidence == .complete ? "Local team checks passed" : "Draft · details pending") {
                        ForEach(team.members) { member in
                            SetExport(set: member.set, catalog: model.catalog)
                        }
                    }
                    if team.members.count == 6 && model.pool?.readiness.evidence == .complete {
                        SavePlans(model: model, rows: [row])
                    }
                } else { Text("This preview expired. Close and refresh.") }
            }
            .navigationTitle(row.isCurrent ? "Current team" : "Preview changes")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                if !row.isCurrent && model.current {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Apply") {
                            do { try model.apply(row); close() }
                            catch { self.error = error.localizedDescription }
                        }.accessibilityIdentifier("adaptive-apply")
                    }
                }
            }
            .alert("Couldn’t apply plan", isPresented: .init(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("Review") {}
            } message: { Text(error ?? "") }
        }
    }
}

struct FavoritePicker: View {
    let model: AdaptivePlanner
    @State private var query = ""
    var body: some View {
        let available = model.catalog.sets.filter { build in
            build.validated && (query.isEmpty || model.catalog.finishName(build).localizedCaseInsensitiveContains(query))
        }
        Section("Choose an eligible set to preview") {
            TextField("Search by name or form", text: $query)
            ForEach(available) { build in
                Button(model.catalog.finishName(build) + " · " + model.catalog.finishDetail(build)) {
                    model.sheet = .favorite(build, model.live)
                }
            }
        }
    }
}

struct FavoritePreview: View {
    let model: AdaptivePlanner
    let build: CatalogSet
    let input: PlannerInput
    @State private var error: String?
    @State private var adding = false
    var body: some View {
        NavigationStack {
            List {
                SetExport(set: build.set, catalog: model.catalog)
                if let error { Text(error) }
                Button("Use this favorite") {
                    adding = true
                    Task {
                        defer { adding = false }
                        do {
                            try await model.startFavorite(build, input: input)
                            model.sheet = nil
                        } catch { self.error = error.localizedDescription }
                    }
                }
                .disabled(adding || input != model.live)
                .accessibilityIdentifier("adaptive-use-favorite")
            }
            .navigationTitle("Protect this set")
            .toolbar { Button("Cancel") { model.sheet = nil }.disabled(adding) }
            .interactiveDismissDisabled(adding)
        }
    }
}
