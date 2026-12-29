import PokelyticsCore
import SwiftUI

/// Search filters are session state. Selecting a test never changes the saved rule.
struct MatchupRequirementPicker: View {
    let team: Team
    @Binding var required: Set<UUID>

    var body: some View {
        if !team.allMatchupTests.isEmpty || !required.isEmpty {
            Section {
                DisclosureGroup {
                    Text("Only confirmed passes qualify. Each test uses its saved conditions on the resulting team.")
                        .font(.footnote).foregroundStyle(.secondary)
                    ForEach(team.matchupTests) { test in option(test) }
                    ForEach(team.matchupSuites) { suite in
                        if !suite.tests.isEmpty {
                            Text(suite.name).font(.subheadline.bold())
                            ForEach(suite.tests) { test in option(test) }
                        }
                    }
                    let missing = required.subtracting(team.allMatchupTests.map(\.id))
                    if !missing.isEmpty {
                        Button("Remove unavailable tests (\(missing.count))") { required.subtract(missing) }
                    }
                    if !required.isEmpty {
                        Button("Clear test requirements") { required.removeAll() }
                    }
                } label: {
                    LabeledContent("Require matchup tests", value: required.isEmpty ? "None" : "\(required.count)")
                }
                .accessibilityIdentifier("require-matchup-tests")
            }
        }
    }

    private func option(_ test: MatchupTest) -> some View {
        Toggle(isOn: Binding(get: { required.contains(test.id) }, set: { selected in
            if selected { required.insert(test.id) } else { required.remove(test.id) }
        })) {
            VStack(alignment: .leading) {
                Text(test.name)
                Text(test.rule.kind.label).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityIdentifier("require-matchup-" + test.id.uuidString)
    }
}
