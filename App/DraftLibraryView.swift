import PokelyticsCore
import SwiftUI

struct DraftLibraryView: View {
    let workspace: Workspace
    let done: () -> Void

    var body: some View {
        List {
            Section {
                ForEach(workspace.drafts) { draft in
                    NavigationLink {
                        DraftPreview(workspace: workspace, source: draft, done: done)
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(draft.team?.name ?? "Draft").font(.headline)
                            Text("\(draft.device) · \(draft.team?.members.count ?? 0) members")
                            Text(draft.date.formatted()).foregroundStyle(.secondary)
                            if draft.id.source == workspace.store.state.installation {
                                Label("On this device", systemImage: "internaldrive")
                            }
                        }
                    }
                }
                if workspace.drafts.isEmpty { Text("No unfinished teams to resume.") }
            } footer: {
                Text("Each draft belongs to the device that started it. Resuming makes an independent copy. Saving the original removes its listing and leaves your copy intact.")
            }
        }
        .navigationTitle("Unfinished teams")
    }
}

private struct DraftPreview: View {
    let workspace: Workspace
    let source: DraftSnapshot
    let done: () -> Void
    @State private var confirm = false
    @State private var error: String?

    var body: some View {
        List {
            if let team = source.team {
                Section(team.name) {
                    Text("\(source.device) · \(source.date.formatted())")
                    ForEach(team.members) { member in
                        if member.locked {
                            Label("\(member.set.species) locked", systemImage: "lock")
                        }
                    }
                    Text(ShowdownCodec.export(team, catalog: workspace.catalog))
                        .font(.system(.subheadline, design: .monospaced)).textSelection(.enabled)
                }
                Section {
                    Button("Resume as copy") {
                        if workspace.dirty { confirm = true } else { resume() }
                    }
                    if let error { Label(error, systemImage: "exclamationmark.triangle") }
                } footer: {
                    Text("The copy stays on this device until you edit or save it.")
                }
            }
        }
        .navigationTitle("Draft preview")
        .confirmationDialog("Protect your current edits", isPresented: $confirm, titleVisibility: .visible) {
            Button("Save a copy and resume") {
                if workspace.save(asCopy: true) { resume() } else { error = workspace.message }
            }
            if workspace.canKeepDraft { Button("Keep as draft and resume") { resume() } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func resume() {
        do {
            try workspace.resumeAsCopy(source)
            done()
        } catch { self.error = error.localizedDescription }
    }
}
