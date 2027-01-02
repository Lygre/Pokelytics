import Foundation
import PokelyticsCore

private struct Witness: Decodable { let id, file: String; let addedIDs: [String] }

extension Lab {
    /// Compare after solving. The search never takes a predicted score or winner as an input.
    func verifyControl(_ row: Fixture, _ team: Team, _ result: Exact) throws -> JSON {
        let c = catalog, id = row.id
        let file = output.appendingPathComponent("roundtrip.tmp")
        defer { try? FileManager.default.removeItem(at: file) }
        let text = try restore(team, label: id, file: file)
        let local = try root(row, local: true)
        _ = try restore(local, label: id + " local", file: file)
        let same = team.members.map(\.set) == local.members.map(\.set)
        let originalMoves = local.members[0].set.moves
        if !same {
            var normalized = local
            normalized.members[0].set.moves = team.members[0].set.moves
            try check(id == "core-hazard-stack-b" &&
                      originalMoves == ["earthquake","ruination","spikes","stealthrock"] &&
                      normalized.members.map(\.set) == team.members.map(\.set), "\(id) unreviewed input difference")
        }
        if id == "core-hazard-stack-b" {
            try check(team.members[0].set.moves == ["earthquake","ruination","whirlwind","spikes"], id)
        }
        if id == "core-core-utility-b" {
            try check(team.members[0].set.moves == ["spikes","earthquake","toxic","protect"], id)
        }
        if row.slug == "standard-sun" { try check(team.members.first?.set.species == "ninetales", id) }
        if id == "core-webs-ho-b" { try check(team.members[1].set.teraType == .fairy, id) }
        var actual = result.detailed
        actual["id"] = id
        actual["scope"] = "structural-v1"
        actual["archived"] = row.archived
        let expected = try JSONSerialization.jsonObject(with: Data(contentsOf: kit.appendingPathComponent("controls.json"))) as! [JSON]
        let wanted = expected.first { $0["id"] as? String == id }!
        func bytes(_ obj: Any) throws -> Data {
            try JSONSerialization.data(withJSONObject: [obj], options: [.sortedKeys])
        }
        if try bytes(actual) != bytes(wanted) {
            try encode(actual, to: output.appendingPathComponent(id + ".mismatch.json"))
            for k in Set(actual.keys).union(wanted.keys).sorted() {
                if try bytes(actual[k] ?? NSNull()) != bytes(wanted[k] ?? NSNull()) {
                    throw Failure("\(id) \(k) differs. See \(id).mismatch.json before continuing")
                }
            }
        }
        let base = TeamAnalyzer.analyze(team, catalog: c)
        func validateScore(_ ids: [String], _ want: Int) throws {
            let plus = appended(team, ids)
            if plus.members.count == 6 { try legal(plus, preserving: team) }
            let score = TeamScorer.compare(before: base, after: TeamAnalyzer.analyze(plus, catalog: c))
            try check(score.quarterPoints == want, "\(id) \(ids) compact \(want) expanded \(score.quarterPoints)")
        }
        for pick in result.ids {
            try validateScore([pick], result.immediate[pick]!)
            if let q = result.after[pick] {
                let tail = result.example[pick]!
                try check(tail.contains(pick), "\(id) missing committed pick \(pick)")
                try validateScore(tail, q)
            }
        }
        let witnesses = try read([Witness].self, kit.appendingPathComponent("witnesses.json")).filter { $0.id == id }
        try check(witnesses.map(\.addedIDs) == result.winners, "\(id) witness identities")
        var exports = [String]()
        for w in witnesses {
            try validateScore(w.addedIDs, result.best!)
            let parsed = try parse(String(contentsOf: kit.appendingPathComponent(w.file), encoding: .utf8))
            let built = appended(team, w.addedIDs)
            try check(ShowdownCodec.semanticallyEqual(parsed, built, catalog: c), "\(w.file) catalog mismatch")
            exports.append(try restore(built, label: w.file, file: file))
        }
        var values = actual
        values["kitExport"] = text
        values["winnerExports"] = exports
        values["repositoryFieldsEqual"] = same
        values["repositoryFirstMoves"] = originalMoves
        values["immediateMaximizers"] = result.maxima
        values["continuationExamples"] = result.example
        values["matchedCatalogForms"] = team.members.map { m in
            builds.filter { c.effectiveSpecies(for: $0.set)?.id == c.effectiveSpecies(for: m.set)?.id }.map(\.id)
        }
        values["exactCatalogSets"] = team.members.map { m in
            builds.filter { b in
                var s = b.set
                if m.set.gender == nil { s.gender = nil }
                return ShowdownCodec.semanticallyEqual(s, m.set, catalog: c)
            }.map(\.id)
        }
        return values
    }

    func controls(_ ids: Set<String>) throws {
        // Booster Energy can invert a pair's order in battle. The planner
        // projects the second-fastest unactivated member of the roster.
        let sample = appended(Team(), ["dragapult-specs", "irontreads-lead"])
        try check(projectionSpeeds(sample, catalog: catalog) == [421, 342],
                  "plan projection must rank Iron Treads without activating Booster Energy")
        let first = "core-core-utility-b"
        let rows = fixtures.filter { ids.isEmpty || ids.contains($0.id) }
        try check(!rows.isEmpty && (ids.isEmpty || rows.count == ids.count), "unknown control ID")
        for row in rows.filter({ $0.id == first }) + rows.filter({ $0.id != first }) {
            let t = try root(row)
            let start = now()
            let exact = exhaust(t, goal: Goal(row), catalog: catalog, choices: builds)
            let ms = elapsed(start)
            let verified = try verifyControl(row, t, exact)
            try encode(verified, to: output.appendingPathComponent("\(row.id).control.json"))
            note("control \(row.id) \(exact.feasible) gain \(exact.best!)Q ties \(exact.winners.count) oracle \(Int(ms))ms")
        }
    }
}
