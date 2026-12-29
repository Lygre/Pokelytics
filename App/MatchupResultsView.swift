import PokelyticsCore
import SwiftUI

/// Holds value snapshots only. An A → B → A edit may have the same roster but
/// a different version, and the original report cannot finish over the new one.
struct MatchupInput: Hashable, Sendable {
    let team: Team
    let tests: [MatchupTest]
    let revision: String

    init(_ team: Team, _ tests: [MatchupTest], _ catalog: Catalog) {
        self.team = team
        self.tests = tests
        revision = catalog.revision
    }

    func results(_ catalog: Catalog) async -> [MatchupResult] {
        guard !tests.isEmpty else { return [] }
        let worker = Task.detached(priority: .userInitiated) {
            let evaluator = MatchupEvaluator(catalog: catalog)
            var values = [MatchupResult]()
            for test in tests {
                if Task.isCancelled { return [MatchupResult]() }
                values.append(evaluator.evaluate(test, in: team))
            }
            return values
        }
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }
}

struct MatchupOutcomeView: View {
    let result: MatchupResult
    private var icon: String {
        switch result.status {
        case .pass: "checkmark.circle.fill"
        case .fail: "xmark.circle.fill"
        case .review: "questionmark.circle.fill"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label {
                Text(result.name).font(.headline)
            } icon: {
                Image(systemName: icon)
                    .foregroundStyle(result.status == .pass ? Color.green : result.status == .fail ? Color.red : Color.orange)
            }
            Text(result.status.label).font(.subheadline.weight(.semibold))
            if let first = result.details.first { Text(first).font(.subheadline) }
            if result.details.count > 1 {
                DisclosureGroup("Evidence") {
                    ForEach(result.details.indices.dropFirst(), id: \.self) { i in
                        Text(result.details[i]).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("matchup-result-" + result.id.uuidString)
    }
}

struct MatchupResultsView: View {
    let team: Team
    let tests: [MatchupTest]
    let catalog: Catalog
    @State private var completed: MatchupInput?
    @State private var results = [MatchupResult]()

    var body: some View {
        let input = MatchupInput(team, tests, catalog)
        Group {
            if completed == input {
                ForEach(results) { result in MatchupOutcomeView(result: result) }
            } else if !tests.isEmpty {
                ProgressView("Checking matchup tests")
            }
        }
        .task(id: input) {
            let values = await input.results(catalog)
            guard !Task.isCancelled else { return }
            results = values
            completed = input
        }
    }
}
