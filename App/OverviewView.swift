import PokelyticsCore
import SwiftUI

struct OverviewSummary: View {
    let workspace: Workspace
    @State private var reviewing = false

    var body: some View {
        let input = AnalysisInput(workspace)
        Section {
            Button { reviewing = true } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Label("Overview", systemImage: "list.bullet.rectangle").font(.headline)
                        Spacer()
                        Text("Review all").font(.subheadline)
                        Image(systemName: "chevron.forward").font(.caption)
                    }
                    if let report = input.current(workspace.analysis) {
                        let first = overviewFindings(report, catalog: workspace.catalog).first
                        if let first {
                            FindingTitle(item: first, catalog: workspace.catalog).font(.subheadline.bold()).foregroundStyle(Color.primary)
                            Text(first.evidence).font(.subheadline).foregroundStyle(.secondary)
                        } else {
                            Text(input.team.members.isEmpty ? "Start with a set or import a team." : "No current concerns.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    } else { Text("Checking team…").font(.subheadline) }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .accessibilityIdentifier("overview-review")
            .plannerSheet(isPresented: $reviewing) {
                NavigationStack { OverviewView(workspace: workspace) }
            }
        }
        .refreshingAnalysis(workspace, input: input)
    }
}

private func overviewFindings(_ report: TeamReport, catalog: Catalog) -> [Finding] {
    OverviewFindings.make(report: report, issues: TeamValidator.issues(report.team, catalog: catalog))
}

private struct FindingTitle: View {
    let item: Finding
    let catalog: Catalog

    var body: some View {
        HStack(spacing: 6) {
            switch item.route {
            case .defense(let type):
                TypeIcon(type).accessibilityHidden(true)
            case .threat(let target):
                if let species = target.form(in: catalog) {
                    PokemonSprite(species, set: target.knownSet(catalog: catalog), size: 30)
                } else if case .types(let types) = target {
                    ForEach(types, id: \.self) { TypeIcon($0).accessibilityHidden(true) }
                }
            default: EmptyView()
            }
            Text(item.title)
        }
    }
}

struct OverviewView: View {
    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let input = AnalysisInput(workspace)
        List {
            if let report = input.current(workspace.analysis) {
                Section(input.team.name) {
                    LabeledContent("Gen 9 OU singles", value: "\(input.team.members.count) of 6")
                    LabeledContent("Pinned opponents", value: "\(input.context.targets.count)")
                    if input.team.members.count < 6 {
                        Text("Add a set or import Showdown text from Builder. Findings cover the current roster.")
                            .font(.footnote)
                    }
                }
                if !input.team.members.isEmpty {
                    let findings = overviewFindings(report, catalog: workspace.catalog)
                    if findings.isEmpty {
                        Text("No concerns flagged in local set checks, pinned matchups, roles, shared weaknesses or Speed ties.")
                    }
                    ForEach(findings) { item in
                        Section {
                            Text(item.evidence)
                            inspect(item.route)
                            if let intent = item.intent {
                                Button(actionTitle(intent)) {
                                    dismiss()
                                    workspace.requestFix(intent, context: input.context, protecting: item.protecting)
                                }
                                .disabled(!report.canSearch)
                                .accessibilityIdentifier("overview-fix-" + item.id)
                            }
                        } header: { FindingTitle(item: item, catalog: workspace.catalog) }
                    }
                    Section("Explore") {
                        Button("Threats") { open(.threats) }
                        Button("Dependencies") { open(.dependencies(nil)) }
                        Button("Speed") { open(.speed) }
                        Button("Preview Tera") { open(.tera(nil)) }
                    }
                    Section("Scope") {
                        Text(MatchupResolver.assumptions)
                        Text("Add and Swap scores use base typing.")
                        Text("Analysis \(report.analysisVersion) · Catalog \(report.catalogRevision)")
                            .textSelection(.enabled)
                    }.font(.footnote)
                }
            } else { ProgressView("Checking team") }
        }
        .navigationTitle("Overview")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .refreshingAnalysis(workspace, input: input)
    }

    @ViewBuilder private func inspect(_ route: FindingRoute) -> some View {
        switch route {
        case .edit(let member):
            if let member {
                NavigationLink("Review set") { SetEditor(workspace: workspace, memberID: member) }
            } else { Button("Review in Builder") { dismiss() } }
        case .threat(let target): Button("See moves") { open(.threat(target)) }
        case .defense(let type): Button("See incoming attacks") { open(.defense(type)) }
        case .dependencies(let member): Button("Check dependencies") { open(.dependencies(member)) }
        case .speed: Button("Compare Speed") { open(.speed) }
        }
    }

    private func open(_ route: AnalysisRoute) {
        dismiss()
        workspace.showAnalysis(route)
    }

    private func actionTitle(_ intent: AnalysisIntent) -> String {
        switch intent {
        case .attackers: "Find another attacker"
        case .role(.hazardRemoval): "Add backup removal"
        case .role: "Find another provider"
        case .weakness: "Reduce this weakness"
        case .resistance: "Add an answer"
        case .speed: "Try a benchmark"
        }
    }
}
