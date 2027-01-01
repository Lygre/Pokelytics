import Foundation

private let drainingAttacks: Set<String> = [
    "absorb", "bitterblade", "bouncybubble", "drainingkiss", "drainpunch", "dreameater", "gigadrain",
    "hornleech", "leechlife", "matchagotcha", "megadrain", "oblivionwing", "paraboliccharge"
]

extension MatchupEvaluator {
    func answers(_ rule: MatchupRule, _ sets: [PokemonSet]) -> CheckEvidence {
        guard let target = rule.target, !target.typing(catalog: catalog).isEmpty,
              (1...6).contains(rule.count) else { return .review("Review the target and number of answers.") }
        let values: [CheckEvidence]
        let label = "\(rule.standard.label) against \(target.knownSet(catalog: catalog).map(name) ?? target.name(catalog: catalog))"
        if rule.standard == .coverage {
            let team = Team(members: sets.map { Member(set: $0) })
            let report = ThreatAnalyzer.report(team: team, target: target, catalog: catalog)
            values = team.members.map { member in
                let set = member.set
                let moves = set.moves.compactMap { raw -> String? in
                    let id = catalog.resolve(raw)
                    guard let hit = report.outgoing[member.id]?[id]?.effective, hit > 1 else { return nil }
                    return (catalog.moves[id]?.name ?? raw) + " ×\(hit)"
                }
                if !moves.isEmpty {
                    return CheckEvidence(.pass, ["\(name(set)) · " + moves.joined(separator: ", ")])
                }
                return report.unknownIDs.contains(member.id) ? .review("Unresolved coverage · \(name(set))") : CheckEvidence(.fail, [])
            }
        } else {
            guard let foe = target.knownSet(catalog: catalog),
                  foe.moves.map(catalog.resolve).contains(catalog.resolve(rule.incomingMove)) else {
                return .review("Choose an opposing set and attack.")
            }
            values = sets.map { answer($0, foe: foe, rule: rule) }
        }
        return count(values, minimum: rule.count, label: label)
    }

    private func answer(_ set: PokemonSet, foe: PokemonSet, rule: MatchupRule) -> CheckEvidence {
        var conditions = rule.conditions
        conditions.own.tera = false
        let prefix = name(set) + " · "
        var details = [String]()
        var received: DamageRange?
        if rule.standard == .surviveKO {
            do {
                let request = try DamageRequest(attacker: foe, defender: set, move: rule.incomingMove,
                                                conditions: conditions, incoming: true, catalog: catalog)
                let hit = try damage.range(request)
                details.append(prefix + request.move + " incoming · " + hit.display)
                guard hit.survives else { return CheckEvidence(.fail, details) }
                if hit.maximum > 0, drainingAttacks.contains(catalog.resolve(rule.incomingMove)),
                   (conditions.opponent.hp ?? request.attacker.maxHP) < request.attacker.maxHP {
                    return .review(prefix + "Check the opponent’s recovery before the reply.")
                }
                received = hit
                conditions.own.hp = hit.hp - hit.maximum
                if hit.maximum > 0, catalog.resolve(rule.incomingMove) == "clearsmog" {
                    conditions.own.boosts = .zero
                    details.append(prefix + "Clear Smog reset stat stages before the reply.")
                }
                // A change of item, form or stats between attacks can change
                // the return hit. Do not invent a post-hit state in these cases.
                if hit.maximum > 0 && (["knockoff", "trick", "switcheroo", "uturn", "voltswitch", "flipturn",
                                        "closecombat", "headlongrush", "superpower", "makeitrain"].contains(catalog.resolve(rule.incomingMove))
                    || ["weaknesspolicy", "ejectbutton", "redcard"].contains(set.item.map(catalog.resolve) ?? "")
                    || ["stamina", "weakarmor", "berserk", "angerpoint", "emergencyexit", "wimpout"].contains(set.ability.map(catalog.resolve) ?? "")) {
                    return .review(prefix + "Check the change of state before the reply.")
                }
            } catch { return .review(prefix + error.localizedDescription) }
        }
        var possible = [CheckEvidence]()
        for raw in set.moves {
            guard let move = catalog.moves[catalog.resolve(raw)], move.category != .status else { continue }
            var checks = [CheckEvidence]()
            if rule.standard == .fasterKO {
                let order = first(set, foe, move: move.id, incoming: rule.incomingMove, conditions: conditions)
                checks.append(order)
                if order.status == .fail { possible.append(order); continue }
            }
            let hit = knockout(set, foe, move: move.id, conditions: conditions)
            checks.append(hit)
            if let received, received.minimum != received.maximum {
                var healthy = conditions
                healthy.own.hp = received.hp - received.minimum
                let highHP = knockout(set, foe, move: move.id, conditions: healthy)
                if highHP.status != hit.status { checks.append(highHP) }
            }
            let result = CheckEvidence.all(checks)
            if result.status == .pass { return CheckEvidence(.pass, details + result.lines) }
            possible.append(result)
        }
        if let uncertain = possible.first(where: { $0.status == .review }) {
            return CheckEvidence(.review, details + uncertain.lines)
        }
        if unknownMoves(set) { return .review(prefix + "Incomplete moves.") }
        return CheckEvidence(.fail, details + (possible.first?.lines ?? [prefix + "No damaging reply."]))
    }

    func combat(_ rule: MatchupRule, _ set: PokemonSet, _ sets: [PokemonSet]) -> CheckEvidence {
        if rule.kind == .survival {
            guard let foe = rule.target?.knownSet(catalog: catalog) else { return .review("Choose an opposing set.") }
            do {
                let request = try DamageRequest(attacker: foe, defender: set, move: rule.incomingMove,
                                                conditions: rule.conditions, incoming: true, catalog: catalog)
                let hit = try damage.range(request)
                return CheckEvidence(hit.survives ? .pass : .fail,
                    ["\(name(foe))’s \(request.move) → \(name(set)) · " + hit.display])
            } catch { return .review(error.localizedDescription) }
        }
        guard !rule.finishes.isEmpty else { return .review("Add a finishing matchup.") }
        var checks = rule.support.map { providerCount($0, sets, minimum: 1) }
        let equipped = Set(set.moves.map(catalog.resolve))
        for raw in rule.requiredMoves {
            let id = catalog.resolve(raw)
            guard let move = catalog.moves[id] else { checks.append(.review("Unrecognized required move.")); continue }
            checks.append(equipped.contains(id) ? CheckEvidence(.pass, ["Equipped · \(move.name)"])
                          : .fail("Missing \(move.name) on \(name(set))."))
        }
        for finish in rule.finishes {
            guard let foe = finish.target.knownSet(catalog: catalog) else {
                checks.append(.review("Choose a known opposing set.")); continue
            }
            var conditions = finish.conditions
            conditions.own.tera = false
            guard equipped.contains(catalog.resolve(finish.move)) else {
                checks.append(.fail("Missing \(catalog.moves[catalog.resolve(finish.move)]?.name ?? finish.move) on \(name(set))."))
                continue
            }
            checks.append(first(set, foe, move: finish.move, incoming: finish.incomingMove, conditions: conditions))
            checks.append(knockout(set, foe, move: finish.move, conditions: conditions))
        }
        return .all(checks)
    }

    private func first(_ set: PokemonSet, _ foe: PokemonSet, move: String, incoming: String,
                       conditions: MatchupConditions) -> CheckEvidence {
        guard let left = line(set, conditions.own, conditions), let right = line(foe, conditions.opponent, conditions),
              let l = left.effective, let r = right.effective,
              let mine = left.priority[catalog.resolve(move)], let theirs = right.priority[catalog.resolve(incoming)],
              let ownPriority = mine.value, let opposingPriority = theirs.value else {
            return .review("Check \(name(set)) and \(name(foe))’s Speed, moves and priority.")
        }
        func triageBonus(_ user: PokemonSet, _ attack: String) -> Int {
            user.ability.map(catalog.resolve) == "triage" && drainingAttacks.contains(catalog.resolve(attack)) ? 3 : 0
        }
        let a = ownPriority + triageBonus(set, move)
        let b = opposingPriority + triageBonus(foe, incoming)
        if a == b && (uncertainOrder(set) || uncertainOrder(foe)) {
            return .review("Items or abilities may change the order at equal priority.")
        }
        guard mine.condition == nil, theirs.condition == nil else {
            return .review("\(name(set)) vs \(name(foe)) · Conditional priority requires review.")
        }
        let earlier = a == b ? SpeedAnalyzer.compare(left, right, trickRoom: conditions.trickRoom) == .earlier : a > b
        let reason = a == b ? (l == r ? "Speed tie" : conditions.trickRoom ? "Trick Room" : "Equal priority") : "Priority \(a) vs \(b)"
        return CheckEvidence(earlier ? .pass : .fail, ["\(name(set)) \(l) vs \(name(foe)) \(r) · \(reason)"])
    }

    private func knockout(_ set: PokemonSet, _ foe: PokemonSet, move: String,
                          conditions: MatchupConditions) -> CheckEvidence {
        let id = catalog.resolve(move)
        guard !["suckerpunch", "thunderclap", "upperhand", "fakeout", "firstimpression", "focuspunch",
                "solarbeam", "solarblade", "meteorbeam", "fly", "dig", "dive", "phantomforce", "skullbash"].contains(id),
              !["slp", "frz"].contains(conditions.own.status) else {
            return .review("\(name(set)) · \(catalog.moves[id]?.name ?? move) requires a turn condition.")
        }
        do {
            let request = try DamageRequest(attacker: set, defender: foe, move: move, conditions: conditions,
                                            incoming: false, catalog: catalog)
            let hit = try damage.range(request)
            return CheckEvidence(hit.guaranteesKO ? .pass : .fail,
                ["\(name(set))’s \(request.move) → \(name(foe)) · " + hit.display])
        } catch { return .review("\(name(set)) · \(error.localizedDescription)") }
    }
}
