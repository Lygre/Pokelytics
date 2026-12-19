import Foundation
import PokelyticsCore

/// Even a generated action is a suggestion. Swift resolves every reference
/// again in the frozen turn, and is the only source of text shown to players.
enum CopilotIntent: Sendable {
    case goals([GoalPatch.Change])
    case compare, explain(String), preview(String), copies, highlight(String)
    case favorite(String), ask, keepSix, search
    case clarify(Clarification)

    enum Clarification: Sendable {
        case unsupported, outcome, preference, form, speed, ambiguous, negation
        var message: String {
            switch self {
            case .unsupported: "Choose goals manually or ask about a visible comparison."
            case .outcome: "This model estimates preferences. It can’t predict wins, safe switches or guaranteed knockouts. Compare the measured trade-offs instead."
            case .preference: "A preference leaves eligibility unchanged. Use Help me choose to teach the ranking, or specify a requirement."
            case .form: "Which form or teammate do you mean? Use the full name, such as Rotom-Wash."
            case .speed: "What counts as fast for a special attacker? Try “Speed above 350” or “Speed at least 350”."
            case .ambiguous: "Please specify one change or choose goals manually. Your previous requirements are unchanged."
            case .negation: "Which existing requirement should be removed? Try “Drop Rapid Spin” or edit the goals directly."
            }
        }
    }
}

enum CopilotRules {
    static func interpret(_ text: String, in snapshot: CopilotContext) -> CopilotProposal {
        let input = CopilotInput(text)
        return resolve(input.intent(in: snapshot) ?? .clarify(.unsupported), input: input, in: snapshot)
    }

    static func resolve(_ intent: CopilotIntent, input: CopilotInput, in snapshot: CopilotContext) -> CopilotProposal {
        let missing = CopilotProposal(message: "Select current plans first. Use Compare to show two cards together.")
        let blocked = CopilotProposal(message: CopilotIntent.Clarification.ambiguous.message)
        switch intent {
        case .clarify(let why):
            return .init(message: why.message)
        case .favorite(let species):
            guard snapshot.species.isEmpty, input.namedSpecies(in: snapshot.catalog) == [species] else { return blocked }
            let builds = input.matchingBuilds(for: species, in: snapshot.catalog)
            if let choice = builds.first, builds.count == 1 {
                return .init(command: .favorite(choice.id), message: "Review the exact set before starting your draft.")
            }
            return .init(message: builds.isEmpty ? "No eligible catalog set. Use the picker to start a draft."
                         : "Which set would you like to build around?", favoriteChoices: builds)
        case .goals(let changes):
            guard !snapshot.species.isEmpty else { return .init(message: "Choose a favorite first.") }
            return GoalPatch(changes: changes).preview(in: snapshot, input: input)
        case .compare, .copies:
            guard !snapshot.species.isEmpty, let a = snapshot.card("A"), let b = snapshot.card("B") else { return missing }
            if case .copies = intent {
                guard snapshot.cards.count == 2 else { return missing }
                return .init(command: .proposeCopies(a.id, b.id),
                             message: "Review both names and sets. Saving copies leaves this draft intact.")
            }
            return .init(command: .compare(a.id, b.id), message: "Compare the two plans under the same requirements.")
        case .explain(let alias), .preview(let alias), .highlight(let alias):
            guard let card = snapshot.card(alias), !snapshot.species.isEmpty else { return missing }
            switch intent {
            case .highlight:
                guard snapshot.question, alias == "A" || alias == "B" else { return missing }
                return .init(command: .highlight(card.id), message: "Confirm Prefer \(alias) to update your ranking.")
            case .preview:
                return .init(command: .preview(card.id), message: "Review the changes before applying.")
            default:
                return .init(command: .explain(card.id), message: "Review the measured differences for \(alias).")
            }
        case .ask:
            guard !snapshot.species.isEmpty, snapshot.evidence == .complete else {
                return .init(message: "Complete your draft’s sets first. Learning requires comparable evidence.")
            }
            return .init(command: .askPreference, message: "Choose an option only if you have a preference.")
        case .keepSix:
            guard snapshot.species.count == 6 else { return blocked }
            let requested = input.goals(in: snapshot, species: input.namedSpecies(in: snapshot.catalog))
            guard let requested else {
                return .init(command: .keepSix(snapshot.goals), message: "Review the supported goals in Keep My Six.")
            }
            guard case .goals(let changes) = requested, changes.allSatisfy({
                switch $0 {
                case .weakness, .role: true
                default: false
                }
            }) else {
                return .init(message: "For Keep My Six, specify a weakness cap or team role. Other requirements need separate review.")
            }
            let review = GoalPatch(changes: changes).preview(in: snapshot, input: input)
            guard case .propose(let goals) = review.command else { return review }
            return .init(command: .keepSix(goals), message: review.message)
        case .search:
            guard !snapshot.species.isEmpty else { return blocked }
            return .init(command: .search, message: "Use the reviewed goals.")
        }
    }
}

/// Short offline commands cover the common path, including follow-ups. For
/// free-form language, nil defers to the availability-gated language client.
struct CopilotInput: Sendable {
    let words: [String]
    private let padded: String

    init(_ text: String) {
        words = text.lowercased().replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: ">=", with: "≥")
            .replacingOccurrences(of: ">", with: " > ")
            .replacingOccurrences(of: "≥", with: " ≥ ")
            .split { !$0.isLetter && !$0.isNumber && !"'≥>".contains($0) }.map(String.init)
        padded = " " + words.joined(separator: " ") + " "
    }

    func has(_ phrases: String...) -> Bool { phrases.contains { padded.contains(" \($0) ") } }

    private static let counts = ["zero", "one", "two", "three", "four", "five", "six"]

    func number(_ text: String) -> Int? { Int(text) ?? Self.counts.firstIndex(of: text) }

    /// Resolve longest matching names first so Rotom-Wash does not also name
    /// Rotom, and Toxic Spikes does not add an unintended Spikes requirement.
    private func mentions(_ accepts: (String) -> Bool) -> [String] {
        var found = [String]()
        var start = 0
        while start < words.count {
            var end = min(start + 4, words.count)
            while end > start {
                let id = Catalog.canonicalID(words[start..<end].joined())
                if !id.isEmpty && accepts(id) {
                    if !found.contains(id) { found.append(id) }
                    start = end - 1
                    break
                }
                end -= 1
            }
            start += 1
        }
        return found
    }

    func containsID(_ id: String) -> Bool { !mentions { $0 == id }.isEmpty }

    func namedSpecies(in catalog: Catalog) -> [String] {
        mentions { catalog.species[$0]?.eligible == true }
    }

    func matchingBuilds(for species: String, in catalog: Catalog) -> [CatalogSet] {
        let builds = catalog.sets.filter {
            $0.validated && catalog.effectiveSpecies(for: $0.set)?.id == species
        }
        let hints = builds.filter { specifies($0, in: catalog) }
        return hints.isEmpty ? builds : hints
    }

    func specifies(_ build: CatalogSet, in catalog: Catalog) -> Bool {
        let suffix = build.id.split(separator: "-").last.map(String.init) ?? ""
        return has(suffix, build.strategyID.replacingOccurrences(of: "-", with: " "))
            || build.set.item.flatMap { catalog.items[$0] }.map { has($0.name.lowercased()) } == true
            || build.set.moves.contains { move in
                guard let name = catalog.moves[move]?.name.lowercased() else { return false }
                return has("with " + name) || has(name + " " + build.set.species)
            }
    }

    var side: String? {
        let a = has("first", "1st", "prefer a", "plan a", "pair a", "option a", "choose a", "preview a", "apply a") || words == ["a"]
        let b = has("second", "2nd", "b")
        let c = has("third", "3rd", "c")
        guard [a, b, c].filter({ $0 }).count == 1 else { return nil }
        return a ? "A" : b ? "B" : "C"
    }

    func intent(in snapshot: CopilotContext) -> CopilotIntent? {
        guard !words.isEmpty, words.count <= 100 else { return .clarify(.unsupported) }
        if has("winning", "win", "winrate", "guarantee", "ko", "damage", "safe switch", "knockout") {
            return .clarify(.outcome)
        }
        if has("don't", "dont", "do not", "not", "never", "without", "avoid", "except", "exclude")
            || (has("no") && !has("no more than", "no preference")) { return .clarify(.negation) }
        if has("help me choose", "ask me", "next comparison") { return .ask }
        if has("keep my six", "keep all six", "keep these six", "preserve all six") { return .keepSix }
        if has("save", "copy", "copies") {
            return has("both", "these two") ? .copies : .clarify(.ambiguous)
        }
        if has("compare", "discuss this comparison", "differ", "difference between") { return .compare }
        if has("explain", "why", "fell behind", "fall behind") {
            if let side { return .explain(side) }
            return snapshot.cards.count == 1 ? .explain("A") : .compare
        }
        if has("preview", "apply") { return side.map(CopilotIntent.preview) ?? .clarify(.ambiguous) }
        if snapshot.question, let side, has("prefer", "choose", "first", "second") || words.count == 1 {
            return .highlight(side)
        }
        if has("prefer", "preference", "prioritize", "ideally") { return .clarify(.preference) }
        if words == ["search"] || has("search now", "run the search") { return .search }
        if has("clear the extra restrictions", "clear extra restrictions") { return .goals([.clearExtra]) }
        let species = namedSpecies(in: snapshot.catalog)
        if let id = species.first {
            if species.count > 1 && (has("fifth", "sixth") || snapshot.species.isEmpty) { return .clarify(.form) }
            for name in species {
                guard let form = snapshot.catalog.species[name] else { return .clarify(.form) }
                if !form.name.contains("-") && !snapshot.species.contains(name)
                    && snapshot.catalog.species.values.contains(where: { $0.eligible && $0.num == form.num && $0.id != name }) {
                    return .clarify(.form)
                }
            }
            if snapshot.species.isEmpty { return .favorite(id) }
        }
        return goals(in: snapshot, species: species)
    }

    fileprivate func goals(in snapshot: CopilotContext, species: [String]) -> CopilotIntent? {
        // Removing hazards describes a battle role. Removing a requirement
        // edits the planner. Never carry a removal verb over a second clause.
        let fieldRemoval = has("remove hazards", "remove entry hazards", "clear hazards", "clear entry hazards")
        let drop = !fieldRemoval && has("drop", "remove", "clear")
        if (drop && has("and", "but", "keep", "add", "require", "include", "instead", "give me", "pin"))
            || (fieldRemoval && has("drop")) { return .clarify(.ambiguous) }
        var changes = [GoalPatch.Change]()
        if fieldRemoval { changes.append(.role(.hazardRemoval, remove: false)) }
        for id in species {
            if has("fifth", "sixth") {
                guard !drop, !(has("fifth") && has("sixth")) else { return .clarify(.ambiguous) }
                changes.append(.slot(id, fifth: has("fifth")))
            } else {
                changes.append(.teammate(id, remove: drop))
            }
        }
        if has("weak", "weakness", "weaknesses", "cap") {
            let types = words.indices.filter { i in
                guard PokeType(rawValue: words[i]) != nil else { return false }
                let previous = i > 0 ? words[i - 1] : ""
                let next = i + 1 < words.count ? words[i + 1] : ""
                return previous == "cap" || previous == "to" || ["weak", "weakness", "weaknesses", "cap"].contains(next)
            }
            guard types.count == 1, let index = types.first, let type = PokeType(rawValue: words[index]) else {
                return .clarify(.ambiguous)
            }
            if drop { changes.append(.weakness(type, nil)) }
            else {
                guard let count = ([index - 1] + Array((index + 1)...(index + 4))).compactMap({
                          words.indices.contains($0) ? number(words[$0]) : nil
                      }).first,
                      has("cap", "at most", "no more than", "maximum", "max", "limit", "up to") else { return .clarify(.ambiguous) }
                changes.append(.weakness(type, count))
            }
        }
        if has("speed", "fast", "faster", "special attacker", "special attackers") {
            if drop { changes.append(.fast(nil)) }
            else if let index = speedComparator(), let threshold = Int(words[index + 1]) {
                let marker = words.firstIndex(of: "fast") ?? words.firstIndex(of: "special")
                let count = marker.flatMap { $0 > 0 ? number(words[$0 - 1]) : nil }
                    ?? snapshot.goals.fastSpecial?.count ?? 1
                changes.append(.fast(.init(count: count, threshold: threshold, inclusive: ["least", "≥"].contains(words[index]))))
            } else { changes.append(.clarifySpeed) }
        }
        for role in UtilityRole.allCases {
            if fieldRemoval && (role == .hazards || role == .hazardRemoval) { continue }
            if has(role.label.lowercased()) || (role == .hazardRemoval && has("removal") && !has("status removal")) {
                changes.append(.role(role, remove: drop))
            }
        }
        let aliases = ["rocks": "stealthrock", "spin": "rapidspin"]
        let moves = mentions { id in
            aliases[id] != nil || snapshot.catalog.moves[id]?.eligible == true
        }
        for move in moves {
            let id = aliases[move] ?? move
            if id == "rapidspin" && has("actually", "instead", "make it", "replace removal") && !drop {
                changes.append(.replaceRemoval)
            } else {
                changes.append(.move(id, remove: drop))
            }
        }
        if has("different teammates", "separate", "split", "different providers", "different members") {
            changes.append(.split(true))
        }
        if has("same teammate", "one provider", "shared duties", "allow shared") {
            changes.append(.split(false))
        }
        if has("offensive", "offense") { changes.append(.clarifyOffense) }
        if drop && changes.count != 1 { return .clarify(.ambiguous) }
        return changes.isEmpty ? nil : .goals(changes)
    }

    private func speedComparator() -> Int? {
        words.indices.first { index in
            guard words.indices.contains(index + 1), Int(words[index + 1]) != nil else { return false }
            switch words[index] {
            case ">", "≥", "above", "over": return true
            case "least": return index > 0 && words[index - 1] == "at" && words.prefix(index).contains("speed")
            case "than": return index > 0 && ["higher", "greater", "faster"].contains(words[index - 1])
            default: return false
            }
        }
    }
}
