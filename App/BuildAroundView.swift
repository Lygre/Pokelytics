import PokelyticsCore
import SwiftUI

/// Browse from the active roster or choose a new favorite. A player can back
/// out of a core, compare another one and still have the exact original draft.
struct BuildAroundView: View {
    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var plan: BuildAroundPlan?
    @State private var error: String?

    private var showingPlan: Binding<Bool> {
        Binding(get: { plan != nil }, set: { if !$0 { plan = nil } })
    }

    private var catalog: Catalog { workspace.catalog }

    private var species: [SpeciesRecord] {
        let term = catalog.resolve(query)
        return catalog.species.values.filter {
            $0.eligible && (term.isEmpty || $0.id.contains(term) || $0.name.localizedCaseInsensitiveContains(query))
        }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    var body: some View {
        NavigationStack {
            List {
                if query.isEmpty {
                    if !workspace.team.members.isEmpty {
                        Section("On this team") {
                            ForEach(workspace.team.members) { member in
                                if let species = catalog.effectiveSpecies(for: member.set) {
                                    favoriteLink(species, member: member)
                                }
                            }
                        }
                    }
                    Section {
                        ForEach(DragoniteStrategy.allCases) { strategy in
                            Button { preview(.strategy(strategy)) } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(strategy.title).font(.headline)
                                    HStack(spacing: 6) {
                                        ForEach(strategy.buildIDs, id: \.self) { id in
                                            if let build = catalog.sets.first(where: { $0.id == id }) {
                                                let species = catalog.effectiveSpecies(for: build.set)
                                                PokemonSprite(species, set: build.set, size: 42)
                                                    .accessibilityLabel(species?.name ?? build.set.species)
                                            }
                                        }
                                    }
                                    Text(strategy.plan).font(.subheadline).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("strategy-\(strategy.rawValue)")
                        }
                    } header: {
                        Text("Dragonite · Try a four-member core")
                    } footer: {
                        Text("Each plan locks Dragonite for recommendations. Preview the core or explore the remaining slots before applying.")
                    }
                }
                Section("Choose a favorite") {
                    ForEach(species) { entry in
                        let current = workspace.team.members.first { catalog.effectiveSpecies(for: $0.set)?.id == entry.id }
                        favoriteLink(entry, member: current)
                    }
                }
            }
            .navigationTitle("Build Around")
            .searchable(text: $query, prompt: "Favorite Pokémon or form")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .navigationDestination(isPresented: showingPlan) {
                if let plan { CorePreview(workspace: workspace, plan: plan) { dismiss() } }
            }
            .alert("Can’t use this plan", isPresented: Binding(get: { error != nil },
                        set: { if !$0 { error = nil } })) { Button("OK") { error = nil } }
            message: { Text(error ?? "") }
        }
    }

    private func favoriteLink(_ species: SpeciesRecord, member: Member?) -> some View {
        NavigationLink {
            FavoriteChoices(species: species, member: member, catalog: catalog, preview: preview)
        } label: {
            BuildHeading(species: species, name: species.name, set: member?.set)
        }
        .accessibilityIdentifier("favorite-\(species.id)")
    }

    private func preview(_ choice: BuildAroundChoice) {
        do { plan = try BuildAroundPlan(team: workspace.team, choice: choice, catalog: catalog) }
        catch { self.error = error.localizedDescription }
    }
}

private struct FavoriteChoices: View {
    let species: SpeciesRecord
    let member: Member?
    let catalog: Catalog
    let preview: (BuildAroundChoice) -> Void

    var body: some View {
        List {
            Section {
                BuildHeading(species: species, name: species.name, set: member?.set, large: true)
                if let member {
                    Button("Keep my current set") { preview(.current(member.id)) }
                        .accessibilityIdentifier("favorite-current")
                } else {
                    let item = species.requiredItems?.first.flatMap { catalog.items[$0]?.name }
                    let move = species.requiredMove.flatMap { catalog.moves[$0]?.name }
                    let label = (item ?? move).map { "Start with \($0)" } ?? "Start with just \(species.name)"
                    Button(label) { preview(.species(species.id)) }
                        .accessibilityIdentifier("favorite-draft")
                }
            } footer: {
                Text("The favorite stays on the team with this set. You can still edit it or unlock it in Builder.")
            }
            if member?.locked == true {
                Label("Unlock this member in Builder to try a different set.", systemImage: "lock")
            } else {
                let builds = catalog.sets.filter {
                    $0.validated && catalog.effectiveSpecies(for: $0.set)?.id == species.id
                }.sorted { $0.id < $1.id }
                if !builds.isEmpty {
                    Section("Choose a strategy") {
                        ForEach(builds) { build in
                            Button { preview(.build(build.id)) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(build.role).font(.headline)
                                    Text(build.purpose).foregroundStyle(.primary)
                                    Text(build.partners).font(.subheadline).foregroundStyle(.secondary)
                                    Text(build.set.moves.map { catalog.moves[$0]?.name ?? $0 }.joined(separator: " · "))
                                        .font(.caption)
                                }
                            }.accessibilityIdentifier("favorite-set-\(build.id)")
                        }
                    }
                }
            }
            if species.id == "dragonite" {
                Section("Four-member cores") {
                    ForEach(DragoniteStrategy.allCases) { strategy in
                        Button(strategy.title) { preview(.strategy(strategy)) }
                    }
                }
            }
        }
        .navigationTitle(species.name)
    }
}

private struct CorePreview: View {
    let workspace: Workspace
    let plan: BuildAroundPlan
    let close: () -> Void
    @State private var error: String?

    var body: some View {
        List {
            if plan.original != workspace.team {
                ContentUnavailableView("Team changed", systemImage: "arrow.clockwise",
                                       description: Text("Go back and choose a fresh plan."))
            } else {
                Section {
                    if case .strategy(let strategy) = plan.choice {
                        Text(strategy.title).font(.title2.bold())
                        Text(strategy.plan)
                        Label(strategy.tradeOff, systemImage: "exclamationmark.triangle")
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else if let build = plan.builds.first {
                        Text(build.purpose).font(.headline)
                        Text(build.partners)
                        Text(build.drawback).foregroundStyle(.secondary)
                    }
                    if let existing = plan.original.members.first(where: { $0.id == plan.favoriteID }),
                       let next = plan.proposed.members.first(where: { $0.id == plan.favoriteID }),
                       existing.set != next.set {
                        DisclosureGroup("Replaces your favorite’s current set") {
                            SetExport(set: existing.set, catalog: workspace.catalog)
                        }
                    }
                    if (1...4).contains(plan.proposed.members.count) {
                        NavigationLink {
                            TwoPickView(workspace: workspace, session: PlanningSession(core: plan), close: close)
                        } label: {
                            Label("Explore two picks", systemImage: "person.2.badge.plus")
                        }.accessibilityIdentifier("core-lookahead")
                    }
                    if plan.proposed != plan.original {
                        Button(plan.builds.count > 1 ? "Apply core" : "Lock favorite") {
                            do { try workspace.apply(plan); close() }
                            catch { self.error = error.localizedDescription }
                        }.accessibilityIdentifier("core-apply")
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                } footer: {
                    Text("The lock protects the favorite from swaps and suggested set edits. Undo last edit restores the previous team.")
                }
                Section("\(plan.proposed.members.count) / 6 · \(plan.readiness.evidence.label)") {
                    ForEach(plan.proposed.members) { member in
                        let species = workspace.catalog.effectiveSpecies(for: member.set)
                        DisclosureGroup {
                            SetExport(set: member.set, catalog: workspace.catalog)
                            if let build = plan.builds.first(where: {
                                ShowdownCodec.semanticallyEqual($0.set, member.set, catalog: workspace.catalog)
                            }) { Text(build.purpose) }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                BuildHeading(species: species, name: species?.name ?? member.set.species,
                                             set: member.set, heldItem: workspace.catalog.heldItem(member.set.item))
                                if member.locked {
                                    Label(member.id == plan.favoriteID ? "Favorite · Locked" : "Locked", systemImage: "lock.fill")
                                        .font(.caption.bold())
                                }
                            }
                        }
                    }
                }
                Text(plan.readiness.evidence.explanation).font(.footnote)
            }
        }
        .navigationTitle("Preview team")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Cancel", action: close) } }
    }
}

struct SetExport: View {
    let set: PokemonSet
    let catalog: Catalog

    var body: some View {
        Text(ShowdownCodec.export(set, catalog: catalog))
            .font(.system(.subheadline, design: .monospaced)).textSelection(.enabled)
    }
}
