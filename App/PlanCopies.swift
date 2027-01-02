import PokelyticsCore
import SwiftUI

struct CopyPreview: Identifiable {
    let id = UUID()
    let rows: [PlanRow]
    let teams: [Team]
    let selection: [PlanHandle]
}

extension AdaptivePlanner {
    /// Preflight every preview against the same frozen input before allocating
    /// independent identities. The write path repeats this check on confirmation.
    func prepareCopies(_ rows: [PlanRow]) throws -> CopyPreview {
        guard (1...2).contains(rows.count), Set(rows.map(\.id)).count == rows.count,
              rows.count == 1 || selected.map(\.id) == rows.map(\.id),
              pool?.readiness.evidence == .complete else { throw RecommendationFailure.stale }
        let proposals = try rows.map(checked)
        guard proposals.allSatisfy({ $0.members.count == 6 }) else { throw RecommendationFailure.noLongerEligible }
        let copies = zip(rows, proposals).enumerated().map { index, pair in
            let prefix = rows.count == 1 ? "Plan" : (index == 0 ? "Plan A" : "Plan B")
            let name = String((prefix + " · " + title(pair.0)).prefix(80))
            return pair.1.independentCopy(name: name)
        }
        let receipt = CopyPreview(rows: rows, teams: copies, selection: selected.map(\.id))
        confirmation = receipt.id
        return receipt
    }

    func save(_ receipt: CopyPreview) throws {
        guard confirmation == receipt.id, receipt.selection == selected.map(\.id),
              receipt.rows.count == receipt.teams.count, current else { throw RecommendationFailure.stale }
        for (row, copy) in zip(receipt.rows, receipt.teams) {
            let currentTeam = try checked(row)
            guard currentTeam.members.map(\.set) == copy.members.map(\.set),
                  currentTeam.members.map(\.locked) == copy.members.map(\.locked) else {
                throw RecommendationFailure.stale
            }
        }
        try workspace.store.transaction { next in
            for copy in receipt.teams {
                try next.append(TeamVersion(team: copy, operation: .copied))
            }
        }
        confirmation = nil
        if !current { invalidate() }
        notice = "Saved " + receipt.teams.map(\.name).formatted() + ". Your draft is unchanged." +
            (current ? "" : " Refresh to use the new saved collection.")
    }
}

struct SavePlans: View {
    let model: AdaptivePlanner
    let rows: [PlanRow]
    @State private var copies: CopyPreview?
    @State private var failure: String?
    var body: some View {
        Button(rows.count == 1 ? "Save as a copy" : "Save both as copies") {
            do { copies = try model.prepareCopies(rows) }
            catch { failure = error.localizedDescription }
        }
        .accessibilityIdentifier(rows.count == 2 ? "adaptive-copies" : "adaptive-single-copy")
        .plannerSheet(item: $copies) { receipt in
            ConfirmCopies(model: model, receipt: receipt)
        }
        .alert("Couldn’t prepare copies", isPresented: .init(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("Close") {}
        } message: { Text(failure ?? "") }
    }
}

struct ConfirmCopies: View {
    let model: AdaptivePlanner
    let receipt: CopyPreview
    @Environment(\.dismiss) private var dismiss
    @State private var failure: String?
    var body: some View {
        NavigationStack {
            List {
                if model.current && model.confirmation == receipt.id && receipt.selection == model.selected.map(\.id) {
                    Text("Save independent teams without changing this draft. Local checks passed. The usual team sync settings apply.")
                    ForEach(receipt.teams) { team in
                        Section(team.name) {
                            MatchupResultsView(team: team, tests: team.allMatchupTests, catalog: model.catalog)
                            ForEach(team.members) { member in
                                SetExport(set: member.set, catalog: model.catalog)
                            }
                        }
                    }
                } else { Text("This selection changed. Close and review the plans again.") }
            }
            .navigationTitle("Review copies")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do {
                            try model.save(receipt)
                            dismiss()
                            model.sheet = nil
                        } catch { failure = error.localizedDescription }
                    }
                    .accessibilityIdentifier("adaptive-confirm")
                    .disabled(!model.current || model.confirmation != receipt.id || receipt.selection != model.selected.map(\.id))
                }
            }
            .alert("No copies saved", isPresented: .init(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button("Review") {}
            } message: { Text(failure ?? "") }
        }
    }
}
