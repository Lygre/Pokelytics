import SwiftUI

struct SyncSettingsView: View {
    let sync: LibrarySyncCoordinator
    @State private var confirming = false

    private var action: String {
        if sync.zoneLost { return "Rebuild private library" }
        if sync.requiresChoice { return "Associate with current account" }
        return sync.store.state.sync.account == nil ? "Enable iCloud" : "Resume iCloud"
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Status", value: sync.status)
                if sync.available, let config = LibraryCloudConfiguration(info: Bundle.main.infoDictionary ?? [:]) {
                    LabeledContent("iCloud environment", value: config.environment.capitalized)
                }
                LabeledContent("Pending", value: "\(sync.pending)")
                LabeledContent("Last completed exchange", value: sync.lastExchange?.formatted() ?? "None")
                if let issue = sync.issue {
                    Label(issue, systemImage: "exclamationmark.triangle")
                }
                if !sync.store.state.sync.quarantine.isEmpty {
                    Text("Unrecognized iCloud records are retained on this device. Check for an app update before retrying.")
                }
                if !sync.available {
                    Text("iCloud is unavailable in this build. You can still edit, save and restore every local team.")
                } else if sync.zoneLost {
                    Text("The iCloud library was removed. Keep working locally or rebuild it from this device’s team and suite history and unfinished teams.")
                } else if sync.requiresChoice {
                    Text("Your iCloud account changed. Stay paused to keep this library local, or explicitly associate all its saved versions, matchup suites and unfinished teams with the current account.")
                }
            }
            Section("What syncs") {
                Text("Saved teams, unfinished teams and reusable matchup suites go to your private iCloud database. This includes saved tests, opponent sets, notes, incomplete sets and preserved lines from confirmed imports. Your saved history remains in iCloud after deletion.")
                Text("Update Pokélytics on each device before syncing matchup tests. Older versions pause sync when they encounter these records.")
                Text("Saving or discarding a draft retires it. A marker stays in iCloud so older offline changes cannot bring it back.")
                Text("Selection, undo, opponent pins, analysis settings, computed results and unconfirmed paste text stay on this device.")
            }
            Section {
                if sync.enabled && !sync.zoneLost {
                    Button("Sync now") { Task { await sync.syncNow() } }
                        .disabled(sync.exchanging || !sync.available)
                    Button("Pause sync") { Task { await sync.pause() } }
                } else {
                    Button(action) { confirming = true }.disabled(!sync.available || sync.exchanging)
                    if sync.requiresChoice {
                        Button("Keep paused") { Task { await sync.pause() } }
                    }
                }
            } footer: {
                Text("Pausing keeps local data and existing iCloud records. You can resume later.")
            }
        }
        .navigationTitle("iCloud sync")
        .confirmationDialog(action + "?", isPresented: $confirming, titleVisibility: .visible) {
            Button(action) {
                Task {
                    await sync.enable(associateNewAccount: sync.requiresChoice, recreateZone: sync.zoneLost)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This sends your full team and matchup suite history, test notes and this device’s unfinished teams to the current iCloud account.")
        }
    }
}
