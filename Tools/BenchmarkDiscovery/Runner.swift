import Foundation
import PokelyticsCore

@main
struct Runner {
    static func main() async {
        do {
            let args = CommandLine.arguments
            try check(args.count >= 4, "usage: pilot KIT OUTPUT MODE [ID ...]")
            let dir = URL(fileURLWithPath: args[2], isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let lab = try Lab(kit: URL(fileURLWithPath: args[1], isDirectory: true), output: dir)
            let ids = Set(args.dropFirst(4))
            switch args[3] {
            case "controls": try lab.controls(ids)
            case "production": try await lab.production(ids)
            case "probes": try await lab.probes()
            case "shrink": try await lab.shrink()
            case "reduced": try await lab.reduced()
            case "timing": try await lab.timings()
            case "adversarial", "holdout": try await lab.scenarios(args[3], ids)
            default: throw Failure("unknown phase \(args[3])")
            }
        } catch {
            note("FAILED \(error)")
            exit(1)
        }
    }
}
