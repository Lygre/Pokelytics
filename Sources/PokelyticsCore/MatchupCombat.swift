import Foundation

private let drainingAttacks: Set<String> = [
    "absorb", "bitterblade", "bouncybubble", "drainingkiss", "drainpunch", "dreameater", "gigadrain",
    "hornleech", "leechlife", "matchagotcha", "megadrain", "oblivionwing", "paraboliccharge"
]

func orderAbilityActive(_ user: PokemonSet, against target: PokemonSet?, catalog: Catalog) -> Bool {
    target?.ability.map(catalog.resolve) != "neutralizinggas" || user.item.map(catalog.resolve) == "abilityshield"
}

func triageBonus(user: PokemonSet, target: PokemonSet, moveID: String, catalog: Catalog) -> Int {
    guard user.ability.map(catalog.resolve) == "triage", drainingAttacks.contains(moveID),
          orderAbilityActive(user, against: target, catalog: catalog) else { return 0 }
    return 3
}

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

    // Gen 9 damaging moves with a guaranteed secondary stat drop on the target.
    // Defense and Speed can also power a reply (Body Press, Gyro Ball, Electro Ball).
    private func replyDrop(_ move: String) -> (Stat, Int)? {
        switch move {
        case "bittermalice", "breakingswipe", "chillingwater", "lunge", "tropkick": (.atk, 1)
        case "mysticalfire", "skittersmack", "snarl", "spiritbreak", "strugglebug": (.spa, 1)
        case "firelash", "gravapple", "thunderouskick": (.def, 1)
        case "appleacid": (.spd, 1)
        case "acidspray", "luminacrash": (.spd, 2)
        case "bulldoze", "drumbeating", "electroweb", "glaciate", "icywind",
             "lowsweep", "mudshot", "pounce", "rocktomb": (.spe, 1)
        default: nil
        }
    }

    private func applyReplyStages(after request: DamageRequest, boosts: inout Stats, details: inout [String]) throws {
        let move = catalog.resolve(request.move)
        if move == "clearsmog" {
            boosts = .zero
            details.append("Clear Smog reset stat stages before the reply.")
            return
        }
        guard let (stat, amount) = replyDrop(move) else { return }
        let source = catalog.resolve(request.attacker.ability)
        let target = catalog.resolve(request.defender.ability)
        let item = target == "klutz" ? nil : request.defender.item.map(catalog.resolve)
        if source == "neutralizinggas" || target == "neutralizinggas" {
            throw DamageIssue("Check the active abilities before the reply.")
        }
        if source == "sheerforce" || item == "covertcloak" { return }
        let bypass = ["moldbreaker", "turboblaze", "teravolt"].contains(source) && item != "abilityshield"
        let ability = bypass ? "" : target
        if target == "fullmetalbody" || ["clearbody", "whitesmoke", "shielddust"].contains(ability)
            || (stat == .atk && ability == "hypercutter") || (stat == .def && ability == "bigpecks")
            || (item == "clearamulet" && ability != "contrary") { return }

        // Reflection can change the opponent's stages. Consumed items and active
        // paradox boosts also need state that the two independent damage rolls lack.
        let activeParadox = request.defender.side.speedBoost
            || (target == "quarkdrive" && (request.terrain == "Electric" || item == "boosterenergy"))
            || (target == "protosynthesis" && (request.weather == "Sun" || item == "boosterenergy"))
        if ability == "mirrorarmor" || activeParadox || item == "whiteherb" || item == "ejectpack" {
            throw DamageIssue("Check the stat changes from \(request.move) before the reply.")
        }
        let change = ability == "contrary" ? amount : ability == "simple" ? -2 * amount : -amount
        let before = boosts
        boosts[stat] = min(6, max(-6, before[stat] + change))
        if boosts[stat] < before[stat] {
            if target == "competitive" { boosts.spa = min(6, boosts.spa + 2) }
            if target == "defiant" { boosts.atk = min(6, boosts.atk + 2) }
        }
        for key in Stat.allCases where boosts[key] != before[key] {
            details.append("\(request.move) · \(key.rawValue.uppercased()) stage \(before[key]) → \(boosts[key]) before the reply.")
        }
    }

    private struct Reply {
        var set: PokemonSet
        var conditions: MatchupConditions
    }

    // A berry changes both HP and the held item. Compute the two together
    // for each attainable roll, without changing the saved set or rule.
    private func replies(_ set: PokemonSet, after hit: DamageRange, request: DamageRequest,
                         conditions: MatchupConditions, details: inout [String]) throws -> [Reply] {
        let move = catalog.resolve(request.move)
        let source = catalog.resolve(request.attacker.ability)
        let target = catalog.resolve(request.defender.ability)
        let ability = source == "neutralizinggas" ? "" : target
        let unnerve = target != "neutralizinggas" && ["unnerve", "asoneglastrier", "asonespectrier"].contains(source)
        let healBlocked = move == "psychicnoise" && ability != "shielddust" && source != "sheerforce"
        let berry = set.item.map(catalog.resolve) == "sitrusberry" && ability != "klutz" && !unnerve && !healBlocked
        let canEat = berry && hit.maximum > 0 && hit.hp - hit.maximum <= hit.maxHP / 2
        if canEat && (hit.rolls == nil || ["bugbite", "pluck", "incinerate"].contains(move)) {
            throw DamageIssue("Check Sitrus Berry consumption during \(request.move).")
        }
        let endpoints = hit.minimum == hit.maximum ? [hit.maximum] : [hit.maximum, hit.minimum]
        let rolls = canEat ? hit.rolls ?? endpoints : endpoints
        var result = [Reply]()
        var heals = 0
        for damage in rolls {
            var position = Reply(set: set, conditions: conditions)
            var hp = hit.hp - damage
            if canEat && hp <= hit.maxHP / 2 {
                let recovery = hit.maxHP / (ability == "ripen" ? 2 : 4)
                hp = min(hit.maxHP, hp + recovery + (ability == "cheekpouch" ? hit.maxHP / 3 : 0))
                position.set.item = nil
                heals += 1
            }
            position.conditions.own.hp = hp
            result.append(position)
        }
        if heals > 0 {
            let qualifier = heals == result.count ? "" : " on some damage rolls"
            details.append("Sitrus Berry restored HP and was consumed\(qualifier) before the reply.")
        }
        return result
    }

    private func answer(_ set: PokemonSet, foe: PokemonSet, rule: MatchupRule) -> CheckEvidence {
        var conditions = rule.conditions
        conditions.own.tera = false
        let prefix = name(set) + " · "
        var details = [String]()
        var positions = [Reply(set: set, conditions: conditions)]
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
                if hit.maximum > 0 {
                    try applyReplyStages(after: request, boosts: &conditions.own.boosts, details: &details)
                    if !conditions.terrain.isEmpty, ["icespinner", "steelroller"].contains(catalog.resolve(request.move)) {
                        details.append("\(request.move) removed \(conditions.terrain) Terrain before the reply.")
                        conditions.terrain = ""
                    }
                }
                // A change of item, form or stats between attacks can change
                // the return hit. Do not invent a post-hit state in these cases.
                if hit.maximum > 0 && (["knockoff", "trick", "switcheroo", "uturn", "voltswitch", "flipturn",
                                        "closecombat", "headlongrush", "superpower", "makeitrain",
                                        "armorcannon", "dragonascent", "hyperspacefury", "psyshieldbash"].contains(catalog.resolve(rule.incomingMove))
                    || ["weaknesspolicy", "ejectbutton", "redcard"].contains(set.item.map(catalog.resolve) ?? "")
                    || ["stamina", "weakarmor", "berserk", "angerpoint", "emergencyexit", "wimpout"].contains(set.ability.map(catalog.resolve) ?? "")) {
                    return .review(prefix + "Check the change of state before the reply.")
                }
                positions = try replies(set, after: hit, request: request, conditions: conditions, details: &details)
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
            var seen = Set<MatchupStatus>()
            for position in positions {
                let hit = knockout(position.set, foe, move: move.id, conditions: position.conditions)
                if seen.insert(hit.status).inserted { checks.append(hit) }
                if hit.status == .fail { break }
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
        guard let left = line(set, conditions.own, conditions, against: foe),
              let right = line(foe, conditions.opponent, conditions, against: set),
              let l = left.effective, let r = right.effective,
              let mine = left.priority[catalog.resolve(move)], let theirs = right.priority[catalog.resolve(incoming)],
              let ownPriority = mine.value, let opposingPriority = theirs.value else {
            return .review("Check \(name(set)) and \(name(foe))’s Speed, moves and priority.")
        }
        let a = ownPriority + triageBonus(user: set, target: foe, moveID: catalog.resolve(move), catalog: catalog)
        let b = opposingPriority + triageBonus(user: foe, target: set, moveID: catalog.resolve(incoming), catalog: catalog)
        if a == b && (uncertainOrder(set) || uncertainOrder(foe)) {
            return .review("Items or abilities may change the order at equal priority.")
        }
        guard mine.condition == nil, theirs.condition == nil else {
            return .review("\(name(set)) vs \(name(foe)) · Conditional priority requires review.")
        }
        let order = SpeedAnalyzer.compare(left, right, trickRoom: conditions.trickRoom)
        let earlier = a == b ? order == .earlier : a > b
        let reason = a == b ? (order == .tie ? "Speed tie" : conditions.trickRoom ? "Trick Room" : "Equal priority") : "Priority \(a) vs \(b)"
        return CheckEvidence(earlier ? .pass : .fail, ["\(name(set)) \(l) vs \(name(foe)) \(r) · \(reason)"])
    }

    // All damaging charge moves in the pinned Gen 9 learnsets. Only a
    // skipped charge can deliver an immediate hit from a fresh position.
    private func requiresSetup(_ id: String, user: PokemonSet, target: PokemonSet,
                               conditions: MatchupConditions) -> Bool {
        switch id {
        case "suckerpunch", "thunderclap", "upperhand", "fakeout", "firstimpression", "focuspunch",
             "futuresight", "doomdesire", "lastresort", "belch", "spitup", "snore":
            return true
        case "bounce", "dig", "dive", "electroshot", "fly", "freezeshock", "iceburn", "meteorbeam",
             "phantomforce", "shadowforce", "skyattack", "solarbeam", "solarblade", "skullbash":
            let item = user.item.map(catalog.resolve)
            let klutz = user.ability.map(catalog.resolve) == "klutz"
                && orderAbilityActive(user, against: target, catalog: catalog)
            if item == "powerherb" && !klutz { return false }
            if item == "utilityumbrella" && !klutz { return true }
            let weather = fieldWeather(conditions, for: user, against: target)
            if id == "solarbeam" || id == "solarblade" { return weather != .sun }
            if id == "electroshot" { return weather != .rain }
            return true
        default: return false
        }
    }

    private func knockout(_ set: PokemonSet, _ foe: PokemonSet, move: String,
                          conditions: MatchupConditions) -> CheckEvidence {
        let id = catalog.resolve(move)
        guard !requiresSetup(id, user: set, target: foe, conditions: conditions),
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
