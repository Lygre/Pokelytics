import Foundation
import PokelyticsCore
import SwiftData

/// Isolated, local-only SwiftData store. Each invocation opens a new container.
/// Never use the application container, a user library URL or a cloud account.
@main
struct DiskReplay {
    @MainActor static func main() throws {
        let args = CommandLine.arguments
        let kit = URL(fileURLWithPath: args[1], isDirectory: true)
        let output = URL(fileURLWithPath: args[2], isDirectory: true)
        let dir = output.appendingPathComponent("swiftdata")
        let db = dir.appendingPathComponent("benchmark.store")
        let lab = try Lab(kit: kit, output: output)
        let schema = Schema([LocalTeamRecord.self])
        var records = [String: Team]()
        for r in lab.fixtures {
            records[r.id + " kit"] = try lab.root(r)
            records[r.id + " local"] = try lab.root(r, local: true)
            let production = output.appendingPathComponent(r.id+".production.json")
            if FileManager.default.fileExists(atPath: production.path) {
                let data = try JSONSerialization.jsonObject(with: Data(contentsOf: production)) as! JSON
                if let journey = data["journey"] as? JSON, let text = journey["export"] as? String {
                    records[r.id + " six"] = try lab.parse(text)
                }
            }
        }
        let write = args[3] == "save"
        if write {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        } else {
            try check(args[3] == "reopen" && FileManager.default.fileExists(atPath: db.path), "missing saved store")
        }
        let config = ModelConfiguration("BenchmarkLibrary", schema:schema, url:db, cloudKitDatabase:.none)
        let container = try ModelContainer(for:schema, configurations:[config])
        let store = try TeamLibraryStore(context:container.mainContext)
        let snapshot = dir.appendingPathComponent("identities.json")
        if write {
            try check(store.state.savedTeams.isEmpty, "unexpected non-empty test store")
            try store.migrate([:])
            for name in records.keys.sorted() { records[name]!.name = name }
            try store.transaction { state in
                for name in records.keys.sorted() { try state.append(TeamVersion(team: records[name]!)) }
                // Protect against silently reading the active draft instead of the named save.
                let decoy = Team(name:"Unrelated active draft", catalogRevision:lab.catalog.revision)
                state.active = ActiveDraft(team:decoy, selection:nil, dirty:false, base:nil)
            }
            try JSONEncoder().encode(records).write(to:snapshot, options:.atomic)
            print("Saved \(records.count) named teams")
        } else {
            let saved = try read([String:Team].self, snapshot)
            try check(store.state.active?.team.name == "Unrelated active draft", "decoy not retained")
            try check(!store.state.sync.enabled && store.state.outbox.isEmpty && store.recoveryCount == 0,
                      "unexpected sync or recovery data")
            try check(store.state.savedTeams.count == records.count && saved.count == records.count, "lost save")
            var names = [String]()
            for value in store.state.savedTeams {
                guard let original = records[value.name], let expected = saved[value.name] else {
                    throw Failure("unexpected save " + value.name)
                }
                try check(value == expected && original.members.map(\.set) == value.members.map(\.set) &&
                          ShowdownCodec.export(value,catalog:lab.catalog) == ShowdownCodec.export(original,catalog:lab.catalog),
                          "disk restore " + value.name)
                names.append(value.name)
            }
            try encode(["namedSaves":names.sorted(), "separateProcess":true, "cloud":false],
                       to:output.appendingPathComponent("library.json"))
            print("Verified \(names.count) saves after reopening in a separate process")
        }
    }
}
