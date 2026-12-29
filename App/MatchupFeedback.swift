import Observation
import PokelyticsCore
import SwiftUI

struct MatchupComparison: Hashable, Sendable {
    let before: MatchupInput
    let after: MatchupInput

    init(before: Team, after: Team, catalog: Catalog) {
        self.before = MatchupInput(before, before.allMatchupTests, catalog)
        self.after = MatchupInput(after, after.allMatchupTests, catalog)
    }

    @MainActor init(_ workspace: Workspace) {
        let draft = workspace.team
        let saved = workspace.base.flatMap { workspace.store.state.graph.versions[$0]?.team }
        self.init(before: saved ?? draft, after: draft, catalog: workspace.catalog)
    }
}

@MainActor @Observable
final class MatchupMonitor {
    private(set) var completed: MatchupComparison?
    private(set) var results = [MatchupResult]()
    private(set) var changes = [String]()
    private(set) var regression: MatchupResult?
    private var token = UUID()

    func refresh(_ input: MatchupComparison, catalog: Catalog) async {
        token = UUID()
        let active = token
        guard completed != input else { return }
        let current = await input.after.results(catalog)
        guard active == token, !Task.isCancelled else { return }
        let old = input.before == input.after ? current : await input.before.results(catalog)
        guard active == token, !Task.isCancelled else { return }
        var lines = [String]()
        var firstRegression: MatchupResult?
        for (test, result) in zip(input.after.tests, current) {
            guard let i = input.before.tests.firstIndex(where: { $0.id == test.id }) else {
                lines.append("Added · \(test.name) · \(result.status.label)")
                continue
            }
            if input.before.tests[i].rule != test.rule {
                lines.append("Test changed · \(test.name) · \(result.status.label)")
            } else if old[i].status != result.status {
                if old[i].status == .pass, firstRegression == nil { firstRegression = result }
                let detail = result.details.first.map { "\n\($0)" } ?? ""
                lines.append("\(test.name) · \(old[i].status.label) → \(result.status.label)\(detail)")
            }
        }
        for test in input.before.tests where !input.after.tests.contains(where: { $0.id == test.id }) {
            lines.append("Removed · \(test.name)")
        }
        regression = firstRegression
        changes = lines
        results = current
        completed = input
    }

    var summary: String {
        let passed = results.filter { $0.status == .pass }.count
        let review = results.filter { $0.status == .review }.count
        return "\(passed) of \(results.count) passing" + (review == 0 ? "" : " · \(review) need review")
    }
}

struct MatchupSummary: View {
    let workspace: Workspace
    var body: some View {
        let input = MatchupComparison(workspace)
        let monitor = workspace.matchupMonitor
        Button {
            workspace.showAnalysis(.matchupTests)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Label("Matchup tests", systemImage: "checklist").font(.headline)
                if !input.after.tests.isEmpty {
                    if monitor.completed == input {
                        Text(monitor.summary).font(.subheadline)
                        if let issue = monitor.regression ?? monitor.results.first(where: { $0.status == .fail })
                            ?? monitor.results.first(where: { $0.status == .review }) {
                            Text("\(issue.status.label) · \(issue.name)").font(.footnote.bold())
                            if let first = issue.details.first { Text(first).font(.footnote) }
                        }
                    } else { Text("Checking…").font(.footnote) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityValue(monitor.completed == input && !input.after.tests.isEmpty ? monitor.summary : "")
        .accessibilityIdentifier("matchup-summary")
    }
}

struct MatchupChanges: View {
    let before: Team
    let after: Team
    let catalog: Catalog
    @State private var monitor = MatchupMonitor()

    var body: some View {
        let input = MatchupComparison(before: before, after: after, catalog: catalog)
        if !input.before.tests.isEmpty || !input.after.tests.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Label("Matchup tests", systemImage: "checklist").font(.headline)
                if monitor.completed == input {
                    Text(monitor.summary).font(.subheadline)
                    ForEach(monitor.changes.indices, id: \.self) { index in
                        Text(monitor.changes[index]).font(.footnote)
                    }
                    if !monitor.results.isEmpty {
                        DisclosureGroup("Review results") {
                            ForEach(monitor.results) { MatchupOutcomeView(result: $0) }
                        }
                    }
                } else { ProgressView("Checking matchup tests") }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("matchup-changes")
            .task(id: input) { await monitor.refresh(input, catalog: catalog) }
        }
    }
}

extension Team {
    /// Use identities from the same frozen preview the player sees. Synthetic
    /// UUIDs here would refresh the comparison on every SwiftUI render.
    func matchupRoster(adding set: PokemonSet, removing id: UUID? = nil, snapshot: TeamSnapshot) -> Team {
        var copy = self
        let existing = Set(members.map(\.id))
        guard let incoming = snapshot.names.keys.first(where: { !existing.contains($0) }) else { return copy }
        let member = Member(id: incoming, set: set)
        if let slot = members.firstIndex(where: { $0.id == id }) { copy.members[slot] = member }
        else { copy.members.append(member) }
        return copy
    }
}

struct RecommendedMatchupChanges: View {
    let workspace: Workspace
    let choice: Recommendation
    var body: some View {
        if !workspace.team.allMatchupTests.isEmpty {
            let after = workspace.team.matchupRoster(adding: choice.incoming.set, removing: choice.outgoingID, snapshot: choice.after)
            MatchupChanges(before: workspace.team, after: after, catalog: workspace.catalog)
        }
    }
}
