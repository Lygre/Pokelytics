import PokelyticsCore
import SwiftUI

/// The curated pilot can be turned off without disabling general favorites
/// or the independent completion solver. Enabled by default, including tests.
enum PlannerFeatures {
    static let dragoniteExamples = ProcessInfo.processInfo.environment["POKELYTICS_DRAGONITE_EXAMPLES"] != "0"
}

struct BuildAroundView: View {
    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var plan: BuildAroundPlan?
    @State private var error: String?

    private var catalog: Catalog { workspace.catalog }

    var body: some View {
        NavigationStack {
            List {
                if let anchor = workspace.anchor, let species = catalog.species[anchor.formID] {
                    Section {
                        BuildHeading(species: species, name: species.name, set: anchor.set,
                                     heldItem: catalog.heldItem(anchor.set.item))
                        if workspace.team.members.count > 1 {
                            Menu("Change favorite") {
                                ForEach(workspace.team.members) { member in
                                    if let form = catalog.effectiveSpecies(for: member.set), form.eligible {
                                        Button(member.set.nickname ?? form.name) { select(member.id) }
                                    }
                                }
                            }.accessibilityIdentifier("anchor-change")
                        }
                        if anchor.locked {
                            Label("Keep exact set · Locked in Builder", systemImage: "lock.fill")
                        } else {
                            Picker("Favorite protection", selection: Binding(get: { anchor.policy }, set: {
                                select(anchor.memberID, policy: $0)
                            })) {
                                ForEach(AnchorPolicy.allCases, id: \.self) { policy in
                                    Text(policy.rawValue).tag(policy)
                                }
                            }.pickerStyle(.segmented).accessibilityIdentifier("anchor-policy")
                        }
                        Button("Use my set") { preview(.current, anchor: anchor) }
                            .accessibilityIdentifier("favorite-current")
                    } footer: {
                        Text(anchor.policy == .species
                             ? "Keep the starting form. You can review a different build before applying it."
                             : "Keep every field, including unfinished details. You can still edit your favorite in Builder.")
                    }
                    if PlannerFeatures.dragoniteExamples && anchor.formID == "dragonite" {
                        Section("Curated starting points") {
                            ForEach(DragoniteStrategy.allCases) { strategy in
                                strategyRow(strategy, anchor: anchor)
                            }
                        }
                    }
                    let options = anchor.alternatives(in: catalog)
                    if !options.isEmpty {
                        Section("Try another set") {
                            ForEach(options) { record in
                                Button { preview(.build(record.id), anchor: anchor) } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(strategyName(record)).font(.headline)
                                        Text(record.purpose).foregroundStyle(.primary)
                                        Text(moveNames(record.set, catalog: catalog))
                                            .font(.footnote).foregroundStyle(.secondary)
                                    }
                                }.accessibilityIdentifier("favorite-set-\(record.id)")
                            }
                        }
                    }
                    Section {
                        Button("End Build Around") {
                            workspace.endPlan()
                            dismiss()
                        }.accessibilityIdentifier("anchor-end")
                    } footer: {
                        Text("Your favorite is protected from suggested edits and swaps for this session. Ending the plan keeps your team and manual locks.")
                    }
                } else {
                    ContentUnavailableView("Favorite changed", systemImage: "star.slash",
                                           description: Text("Return to Builder and choose a favorite."))
                }
            }
            .navigationTitle("Build Around")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("build-around-done")
                }
            }
            .navigationDestination(isPresented: Binding(get: { plan != nil }, set: { if !$0 { plan = nil } })) {
                if let plan { CorePreview(workspace: workspace, plan: plan) { dismiss() } }
            }
            .alert("Can’t use this plan", isPresented: Binding(get: { error != nil },
                        set: { if !$0 { error = nil } })) {
                if let id = workspace.builderSearch.currentReport(in: workspace)?.firstRepairID ?? workspace.anchor?.memberID {
                    Button("Edit in Builder") {
                        workspace.editMember(id)
                        dismiss()
                    }
                }
                Button("OK", role: .cancel) { error = nil }
            }
            message: { Text(error ?? "") }
        }
    }

    @ViewBuilder private func strategyRow(_ strategy: DragoniteStrategy, anchor: BuildAnchor) -> some View {
        let preview = Result {
            try BuildAroundPlan(team: workspace.team, anchor: anchor, choice: .strategy(strategy), catalog: catalog)
        }
        switch preview {
        case .success(let resolved):
            Button { plan = resolved } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(strategy.title).font(.headline)
                    HStack(spacing: 4) {
                        ForEach(resolved.builds.prefix(4)) { build in
                            let species = catalog.effectiveSpecies(for: build.set)
                            PokemonSprite(species, set: build.set, size: 40)
                                .accessibilityLabel(species?.name ?? build.set.species)
                        }
                        Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
                    }
                    Text(strategy.tradeOff).font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("strategy-\(strategy.rawValue)")
            .accessibilityHint("Preview all six sets before applying or saving a copy.")
        case .failure(let error):
            VStack(alignment: .leading, spacing: 4) {
                Text(strategy.title).font(.headline)
                Text(error.localizedDescription).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func select(_ id: UUID, policy: AnchorPolicy? = nil) {
        do { try workspace.beginPlan(memberID: id, policy: policy) }
        catch { self.error = error.localizedDescription }
    }

    private func preview(_ choice: BuildAroundChoice, anchor: BuildAnchor) {
        do { plan = try BuildAroundPlan(team: workspace.team, anchor: anchor, choice: choice, catalog: catalog) }
        catch { self.error = error.localizedDescription }
    }
}

private struct CorePreview: View {
    let workspace: Workspace
    let plan: BuildAroundPlan
    let close: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var savedName: String?
    @State private var supportPreview: TeammateIntent?

    private var catalog: Catalog { workspace.catalog }

    private var cancelPreview: some View {
        Button("Cancel") { dismiss() }.accessibilityIdentifier("core-cancel")
    }

    var body: some View {
        List {
            if plan.original != workspace.team || plan.anchor != workspace.anchor {
                ContentUnavailableView("Plan changed", systemImage: "arrow.clockwise",
                                       description: Text("Go back and choose a fresh plan."))
            } else {
                if case .strategy(let strategy) = plan.choice {
                    Section("Curated starting point") {
                        Text(strategy.title).font(.headline)
                        Text(strategy.plan)
                        Label(strategy.tradeOff, systemImage: "exclamationmark.triangle")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                } else if let build = plan.builds.first {
                    Section("Catalog · " + strategyName(build)) {
                        Text(build.purpose).font(.headline)
                        Text(build.partners)
                        Text(build.drawback).foregroundStyle(.secondary)
                    }
                }

                MatchupChanges(before: plan.original, after: plan.proposed, catalog: catalog)
                if let full = plan.fullTeam, !full.allMatchupTests.isEmpty {
                    Section("Full team copy") {
                        MatchupChanges(before: plan.original, after: full, catalog: catalog)
                    }
                }
                if plan.fullTeam != nil {
                    Section {
                        if let savedName {
                            Label("Saved \(savedName)", systemImage: "checkmark.circle")
                                .accessibilityIdentifier("core-saved")
                        } else {
                            Button("Save full plan as copy") {
                                do { savedName = try workspace.savePlanCopy(plan).name }
                                catch { self.error = error.localizedDescription }
                            }.accessibilityIdentifier("core-save-copy")
                        }
                    } footer: {
                        Text("Open the copy from Saved teams. Your current draft stays unchanged.")
                    }
                }
                if !plan.changes.isEmpty {
                    Section("Favorite changes") {
                        ForEach(plan.changes, id: \.name) { field in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(field.name).font(.subheadline.bold())
                                Text("\(value(field.left, for: field.name)) → \(value(field.right, for: field.name))")
                                    .font(.subheadline)
                            }.accessibilityElement(children: .combine)
                        }
                    }
                }
                if plan.choice == .current {
                    FavoriteSupport(workspace: workspace, anchor: plan.anchor, preview: $supportPreview)
                }
                if let full = plan.fullTeam {
                    roster("First four", members: plan.proposed.members)
                    roster("Proposed finish", members: Array(full.members.suffix(2)))
                } else {
                    roster("Your roster", members: plan.proposed.members)
                }
                Section {
                    Text(plan.readiness.displayEvidence.label).font(.subheadline.bold())
                    Text(plan.readiness.displayEvidence.explanation).font(.footnote)
                    if plan.fullTeam != nil {
                        Text("The builds passed individual validation. The full team passed local checks only.")
                            .font(.footnote)
                    }
                }
            }
        }
        .navigationTitle("Preview")
        .inlineNavigationTitle()
        .toolbar {
            #if os(macOS)
            ToolbarItem(placement: .cancellationAction) { cancelPreview }
            #else
            ToolbarItem(placement: .topBarTrailing) { cancelPreview }
            #endif
        }
        .safeAreaInset(edge: .bottom) {
            if plan.proposed != plan.original && plan.original == workspace.team && plan.anchor == workspace.anchor {
                VStack(spacing: 5) {
                    if !plan.changes.isEmpty {
                        Text("Applying replaces the favorite’s set. One Undo restores your draft.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Button {
                        do { try workspace.apply(plan); close() }
                        catch { self.error = error.localizedDescription }
                    } label: {
                        Text(plan.fullTeam == nil ? "Use this set" : "Use first four")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("core-apply")
                }.padding().background(.bar)
            }
        }
        .plannerSheet(item: $supportPreview) { intent in
            if let choice = intent.resolve(in: workspace) {
                ChangePreview(choice: choice, workspace: workspace) {
                    do { try workspace.apply(intent); close() }
                    catch { workspace.message = error.localizedDescription; supportPreview = nil }
                }
            } else {
                ContentUnavailableView {
                    Label("Comparison changed", systemImage: "arrow.clockwise")
                } actions: {
                    Button("Return to partner ideas") { supportPreview = nil }
                }
            }
        }
        .alert("Couldn’t save changes", isPresented: Binding(get: { error != nil },
                    set: { if !$0 { error = nil } })) { Button("OK") { error = nil } }
        message: { Text(error ?? "") }
    }

    private func value(_ raw: String, for field: String) -> String {
        guard !raw.isEmpty, raw != "—" else { return "None" }
        switch field {
        case "Species": return catalog.species[catalog.resolve(raw)]?.name ?? raw
        case "Ability": return catalog.abilities[catalog.resolve(raw)]?.name ?? raw
        case "Item": return catalog.heldItem(raw)?.name ?? raw
        case "Nature": return catalog.natures[catalog.resolve(raw)]?.name ?? raw
        case "Tera": return raw.capitalized
        case "Moves": return raw.components(separatedBy: " · ").map {
            catalog.moves[catalog.resolve($0)]?.name ?? $0
        }.joined(separator: " · ")
        default: return raw
        }
    }

    private func roster(_ title: String, members: [Member]) -> some View {
        Section(title) {
            ForEach(members) { member in
                let species = catalog.effectiveSpecies(for: member.set)
                DisclosureGroup {
                    SetExport(set: member.set, catalog: catalog)
                    if let build = plan.builds.first(where: { $0.set == member.set }) {
                        Text("Catalog · " + strategyName(build)).font(.footnote.bold())
                        Text(build.purpose).font(.footnote)
                        Text(build.partners).font(.footnote)
                        Text(build.drawback).font(.footnote).foregroundStyle(.secondary)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        BuildHeading(species: species, name: species?.name ?? member.set.species,
                                     set: member.set, heldItem: catalog.heldItem(member.set.item))
                        if member.id == plan.anchor.memberID { Label("Favorite", systemImage: "star.fill").font(.caption) }
                        if member.locked { Label("Locked", systemImage: "lock.fill").font(.caption) }
                        Text(moveNames(member.set, catalog: catalog)).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

private struct FavoriteSupport: View {
    let workspace: Workspace
    let anchor: BuildAnchor
    @Binding var preview: TeammateIntent?

    var body: some View {
        Section("Partner ideas") {
            if workspace.team.members.count == 6 {
                Text("Your team is full. Compare swaps or keep the current roster in Insights.")
            } else if let report = workspace.builderSearch.currentReport(in: workspace),
                      let request = workspace.builderSearch.request {
                let options = FavoritePartner.suggestions(in: report, for: anchor)
                VStack(alignment: .leading, spacing: 4) {
                    Text(report.readiness.displayEvidence.label).font(.subheadline.bold())
                    Text(report.readiness.displayEvidence.explanation).font(.footnote)
                }
                if options.isEmpty {
                    Text(report.message ?? "No new benefit stands out. Compare all eligible additions in Insights.")
                }
                ForEach(options) { option in
                    let build = option.choice.incoming
                    let form = workspace.catalog.effectiveSpecies(for: build.set)
                    Button { preview = TeammateIntent(option.choice, request: request) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            BuildHeading(species: form, name: form?.name ?? build.set.species, set: build.set,
                                         heldItem: workspace.catalog.heldItem(build.set.item))
                            Text(option.benefit).font(.headline)
                            Text(option.choice.reason(in: workspace.catalog)).font(.subheadline)
                            Text(moveNames(build.set, catalog: workspace.catalog)).font(.footnote)
                            Text("Catalog · " + strategyName(build)).font(.footnote.bold())
                            Text(build.purpose).font(.footnote).foregroundStyle(.secondary)
                            Text(build.drawback).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("favorite-partner-" + build.id)
                }
            } else if workspace.builderSearch.failure != nil || workspace.builderSearch.cancelled {
                Button("Try comparing again") { workspace.builderSearch.invalidate() }
            } else {
                ProgressView("Comparing teammates…")
            }
        }
    }
}

private func strategyName(_ build: CatalogSet) -> String {
    let name = build.strategyID.replacingOccurrences(of: "-", with: " ").capitalized
    return name.isEmpty ? build.role : build.role + " · " + name
}

private func moveNames(_ set: PokemonSet, catalog: Catalog) -> String {
    let moves = set.moves.map { catalog.moves[catalog.resolve($0)]?.name ?? $0 }
    return moves.isEmpty ? "Moves pending" : moves.joined(separator: " · ")
}

struct SetExport: View {
    let set: PokemonSet
    let catalog: Catalog

    var body: some View {
        Text(ShowdownCodec.export(set, catalog: catalog))
            .font(.system(.subheadline, design: .monospaced)).textSelection(.enabled)
    }
}
