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
                            if let team = draft.team {
                                TeamSpriteStrip(sets: team.members.map(\.set), catalog: workspace.catalog)
                            }
                            Text("\(draft.device) · \(draft.team?.members.count ?? 0) members")
                            Text(draft.date.formatted()).foregroundStyle(.secondary)
                            if draft.id.source == workspace.store.state.installation {
                                Label("On this device", systemImage: "internaldrive")
                            }
                        }
                    }
                    .accessibilityIdentifier("draft-row")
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
    @State private var discard = false
    @State private var error: String?

    var body: some View {
        List {
            if let team = source.team {
                Section(team.name) {
                    Text("\(source.device) · \(source.date.formatted())")
                    TeamSpriteStrip(sets: team.members.map(\.set), catalog: workspace.catalog)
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
                    if source.id.source == workspace.store.state.installation {
                        Button("Discard this draft", role: .destructive) { discard = true }
                    }
                    if let error { Label(error, systemImage: "exclamationmark.triangle") }
                } footer: {
                    Text("The copy stays on this device until you edit or save it.")
                }
            }
        }
        .navigationTitle("Draft preview")
        .confirmationDialog("Protect your current edits", isPresented: $confirm, titleVisibility: .visible) {
            Button("Save a copy and resume") { resume(saveCopy: true) }
            if workspace.canKeepDraft { Button("Keep as draft and resume") { resume() } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Discard this unfinished team?", isPresented: $discard, titleVisibility: .visible) {
            Button("Discard draft", role: .destructive) {
                do {
                    try workspace.discard(source)
                    done()
                } catch { self.error = error.localizedDescription }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if source.id.session == workspace.store.state.active?.session {
                Text("This is your open draft. Its unsaved edits will be removed. Saved versions and independent copies stay available.")
            } else {
                Text("Your current editor and independent copies stay unchanged.")
            }
        }
    }

    private func resume(saveCopy: Bool = false) {
        do {
            try workspace.resumeAsCopy(source, saveCurrentAsCopy: saveCopy)
            done()
        } catch { self.error = error.localizedDescription }
    }
}
