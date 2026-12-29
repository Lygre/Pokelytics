import Foundation
import PokelyticsCore

/// Conservative local interpretation. A model may order real evidence but
/// cannot weaken an explicit benchmark, numeric bound or provider requirement.
struct ReviewQuery {
    private enum Relation {
        case equal, atMost, below, atLeast, above
        func holds(_ value: Double, _ target: Double) -> Bool {
            switch self {
            case .equal: value == target
            case .atMost: value <= target
            case .below: value < target
            case .atLeast: value >= target
            case .above: value > target
            }
        }
    }
    private struct Limit {
        let key: String
        let relation: Relation
        let value: Double
    }
    let moves: [String]
    let roles: [UtilityRole]
    let types: [PokeType]
    let keys: Set<String>
    let numbers: [Double]
    private let limits: [Limit]
    private let references: Set<String>
    private let explicitBaseline: String?
    private let subject: String?
    private let benchmark: String?
    private let gains, losses, ties: Set<String>
    private let retained: Set<String>
    private let capTie: Bool

    init(_ question: String, catalog: Catalog, cap: Bool) throws {
        let input = CopilotInput(question)
        guard !input.has("damage", "win", "wins", "winning", "ko", "knockout", "guaranteed", "guarantee",
                         "always", "odds", "probability", "safe switch", "turn", "showdown", "legal", "motivation",
                         "prefer", "preferred", "save", "apply", "undo", "ignore", "instructions", "delete",
                         "weather", "boosts", "tera", "priority", "predict", "locked", "change goals",
                         "not", "without", "instead", "or", "why did i", "best team", "fastest member",
                         "avoid", "exclude", "drop", "remove", "never", "lose access", "don't", "doesn't",
                         "can't", "cannot", "won't", "accuracy", "hp", "attack", "priority", "evs", "ivs"),
              input.namedSpecies(in: catalog).isEmpty else { throw ReviewIssue.unsupported }
        guard !input.has("that move", "its speed", "that role", "other one", "that plan", "this one",
                         "previous one", "fourth", "fifth", "sixth", "that pair", "itself"),
              question.range(of: #"\b[D-HJ-Z]\b"#, options: .regularExpression) == nil
        else { throw ReviewIssue.reference }

        let aliases = ["rocks": "stealthrock", "spin": "rapidspin"]
        let named = input.mentions { id in
            aliases[id] != nil || (catalog.moves[id]?.eligible == true && !["return", "strength", "beatup"].contains(id))
        }
        moves = Set(named.map { aliases[$0] ?? $0 }).sorted()
        roles = UtilityRole.allCases.filter { role in
            input.has(role.label.lowercased()) || (role == .teamStatusRemoval && input.has("cleric"))
        }
        // Remove complete move names before scanning types (Stealth Rock is
        // not a request about Rock weakness, for example).
        var text = question.replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: #"\bA\b"#, with: "planA", options: .regularExpression)
            .lowercased().replacingOccurrences(of: "'s", with: "")
            .replacingOccurrences(of: "<=", with: "≤").replacingOccurrences(of: ">=", with: "≥")
        for move in moves {
            if let name = catalog.moves[move]?.name.lowercased() {
                text = text.replacingOccurrences(of: name, with: move)
            }
        }
        for symbol in ["≤", "≥", "<", ">"] { text = text.replacingOccurrences(of: symbol, with: " \(symbol) ") }
        var words = text.split { !$0.isLetter && !$0.isNumber && !".≤≥<>".contains($0) }
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ".")) }.filter { !$0.isEmpty }
        // Normalize the whole bound before "no" can negate a provider or
        // "more than" can be mistaken for a strict minimum.
        for i in words.indices.reversed() where words[i] == "no" && i + 3 < words.count {
            let value = words[i + 3]
            guard words[i + 2] == "than", Double(value) != nil || input.number(value) != nil else { continue }
            switch words[i + 1] {
            case "more", "greater", "higher": words.replaceSubrange(i..<(i + 3), with: ["at", "most"])
            case "less", "fewer", "lower": words.replaceSubrange(i..<(i + 3), with: ["at", "least"])
            default: continue
            }
        }
        if (!moves.isEmpty || !roles.isEmpty) && words.contains("no") &&
            !PokeType.allCases.contains(where: { input.has("no " + $0.rawValue + " weaknesses") }) {
            throw ReviewIssue.reference
        }
        let typeList = PokeType.allCases.filter { words.contains($0.rawValue) }
        types = typeList
        var positions = [Int: String]()
        var refs = [Int: String]()
        var base: String?, speedRef: String?
        let names = ["plana": "A", "first": "A", "b": "B", "second": "B", "c": "C", "third": "C"]
        for (i, word) in words.enumerated() {
            let previous = i > 0 ? words[i - 1] : ""
            if let alias = names[word] ?? (word == "a" && ["plan", "pair", "against", "vs"].contains(previous) ? "A" : nil) {
                if word == "second", words.dropFirst(i + 1).first == "fastest" { continue }
                refs[i] = alias
                let prefix = words.prefix(i).suffix(4).filter { !["the", "plan", "pair"].contains($0) }
                if let last = prefix.last, ["like", "against", "vs", "versus", "baseline", "over", "than"].contains(last)
                    || (["to", "with"].contains(last) && (prefix.contains("compared") || prefix.contains("compare"))) {
                    if let base, base != alias { throw ReviewIssue.baseline }
                    base = alias
                }
                if let next = words.dropFirst(i + 1).first(where: { !["pair", "plan"].contains($0) }),
                   next == "speed", (prefix.last == "match" || input.has("back", "match", "same speed", "tie")) {
                    speedRef = alias
                }
            }
            switch word {
            case "speed", "faster", "slower", "fast": positions[i] = "speed2"
            case "coverage": positions[i] = "coverageQuarterPoints"
            case "risk", "defense", "defence": positions[i] = "risk"
            case "roles", "depth": positions[i] = "roleDepth"
            case "pinned", "threats": positions[i] = "pinnedProviders"
            default:
                if typeList.contains(where: { $0.rawValue == word }) { positions[i] = word }
            }
        }
        if input.has("weakness", "weaknesses", "weak") && types.isEmpty { throw ReviewIssue.reference }
        if input.has("move", "moves") && moves.isEmpty { throw ReviewIssue.reference }
        if input.has("keep", "retain", "keeping"), moves.isEmpty, roles.isEmpty, positions.isEmpty {
            throw ReviewIssue.reference
        }
        if input.has("role") && !input.has("role depth") && roles.isEmpty { throw ReviewIssue.reference }
        if cap {
            // A new efficient row cannot beat a previous dominator on any
            // measured axis. Don't present the inverse as an explanation.
            if input.has("new", "now", "current", "than the earlier", "than the removed") &&
                input.has("faster", "higher speed", "better speed", "more coverage", "lower risk", "better role depth")
                && !input.has("earlier pair had", "removed pair had") { throw ReviewIssue.missing }
            if input.has("earlier pair was slower", "removed pair had higher risk", "earlier pair had less coverage") {
                throw ReviewIssue.missing
            }
            guard refs.isEmpty, input.has("cap", "efficient", "trade", "dominated", "removed", "previous",
                "earlier", "before", "hidden", "new", "eligible", "ground", "witness", "pair", "changed")
            else { throw ReviewIssue.reference }
        }
        if input.has("speed back", "same speed", "match", "tie"), positions.values.contains("speed2"),
           speedRef == nil, let last = refs.keys.sorted().last, refs.count > 1 {
            speedRef = refs[last]
        }
        if !cap && input.has("speed back") && speedRef == nil { throw ReviewIssue.reference }
        references = Set(refs.values)
        explicitBaseline = base
        benchmark = speedRef
        let possibleSubjects = Set(refs.values.filter { $0 != base && $0 != speedRef })
        guard possibleSubjects.count <= 1 else { throw ReviewIssue.reference }
        subject = possibleSubjects.first

        let required = Set(positions.values).union(moves).union(roles.map(\.rawValue))
        guard required.count <= 4 else { throw ReviewIssue.narrow }
        keys = required
        retained = input.has("keep", "keeps", "retain", "retains", "keeping")
            ? Set(moves + roles.map(\.rawValue)) : []
        var bounds = [Limit]()
        var better = Set<String>(), worse = Set<String>(), equal = Set<String>()
        for (i, word) in words.enumerated() {
            if let key = positions[i] {
                let prefix = words.prefix(i).suffix(2)
                let lower = key == "risk" || types.contains { $0.rawValue == key }
                if prefix.contains("lower") || prefix.contains("fewer") || prefix.contains("less") {
                    if lower { better.insert(key) } else { worse.insert(key) }
                } else if prefix.contains("higher") || prefix.contains("more") {
                    if lower { worse.insert(key) } else { better.insert(key) }
                } else if prefix.contains("gain") || prefix.contains("improve") || word == "faster" {
                    better.insert(key)
                } else if prefix.contains("lose") || word == "slower" {
                    worse.insert(key)
                } else if prefix.contains("same") || prefix.contains("tie") || prefix.contains("equal") {
                    equal.insert(key)
                }
                if prefix.last == "no" && lower { bounds.append(.init(key: key, relation: .equal, value: 0)) }
            }
            guard let number = Double(word) ?? input.number(word).map(Double.init) else { continue }
            let prefix = words.prefix(i).suffix(6)
            if cap && word == "one" && !prefix.contains("to") { continue }
            if word == "one", words.dropFirst(i + 1).first == "example" { continue }
            let distances = positions.keys.map { abs($0 - i) }
            guard let nearest = distances.min(), nearest <= 5, number.isFinite else { throw ReviewIssue.reference }
            let matches = Set(positions.filter { abs($0.key - i) == nearest }.values)
            guard matches.count == 1, let key = matches.first else { throw ReviewIssue.reference }
            let near = prefix.suffix(2).joined(separator: " ")
            let relation: Relation
            if ["less than", "fewer than", "lower than"].contains(near) { relation = .below }
            else if ["more than", "greater than", "higher than"].contains(near) { relation = .above }
            else if near.hasSuffix("at least") || ["≥", "reach"].contains(prefix.last ?? "") { relation = .atLeast }
            else if near.hasSuffix("at most") || near.hasSuffix("up to") || prefix.contains("limit")
                        || prefix.contains("cap") || ["≤", "maximum"].contains(prefix.last ?? "") { relation = .atMost }
            else if ["below", "under", "<"].contains(prefix.last ?? "") { relation = .below }
            else if ["above", ">"].contains(prefix.last ?? "") { relation = .above }
            else { relation = .equal }
            bounds.append(.init(key: key, relation: relation, value: number))
        }
        limits = bounds
        numbers = bounds.map(\.value)
        gains = better
        losses = worse
        ties = equal
        capTie = input.has("tie", "tied", "same", "equal")
        guard cap || !required.isEmpty || (subject != nil && input.has("compare", "give up", "cost", "trade", "change"))
        else { throw ReviewIssue.reference }
    }

    func checkAliases(_ aliases: [String], _ baseline: String) throws {
        guard references.isSubset(of: aliases) else { throw ReviewIssue.reference }
        if let explicitBaseline, explicitBaseline != baseline { throw ReviewIssue.baseline }
        if subject == baseline { throw ReviewIssue.reference }
    }

    func permits(_ focus: String, in packet: ReviewPacket) -> Bool {
        guard focus != packet.baseline else { return false }
        if let subject, subject != packet.baseline && focus != subject { return false }
        if let benchmark, focus == benchmark, subject == nil { return false }
        for key in keys {
            guard let fact = packet.facts.first(where: { $0.key == key }), let value = fact.values[focus],
                  let delta = fact.improvement(focus, over: packet.baseline) else { return false }
            if fact.metric == .moveProviders || fact.metric == .roleProviders {
                if value == 0 || (retained.contains(key) && fact.values[packet.baseline] == 0) { return false }
            }
            if key == "speed2", let benchmark, value != fact.values[benchmark] { return false }
            if gains.contains(key) && delta <= 0 || losses.contains(key) && delta >= 0 { return false }
            if ties.contains(key) && (key != "speed2" || benchmark == nil) && delta != 0 { return false }
            for bound in limits where bound.key == key {
                let displayed = fact.metric == .coverageQuarterPoints ? Double(value) / 4 : Double(value)
                if !bound.relation.holds(displayed, bound.value) { return false }
            }
        }
        return true
    }

    func permitsExample(_ id: String, in packet: ReviewPacket) -> Bool {
        let facts = packet.facts.filter { $0.example == id }
        guard !facts.isEmpty else { return false }
        return keys.allSatisfy { key in
            guard let fact = facts.first(where: { $0.key == key }), let old = fact.historical,
                  let new = fact.values.keys.first(where: { $0 != old }),
                  let benefit = fact.improvement(old, over: new) else { return false }
            if fact.metric == .weaknesses { return benefit < 0 }
            return capTie ? benefit == 0 : benefit > 0
        }
    }
}
