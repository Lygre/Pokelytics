import Foundation

private let drainingAttacks: Set<String> = [
    "absorb", "bitterblade", "bouncybubble", "drainingkiss", "drainpunch", "dreameater", "gigadrain",
    "hornleech", "leechlife", "matchagotcha", "megadrain", "oblivionwing", "paraboliccharge"
]

// Damaging moves with the Gen 9 defrost flag thaw their user before damage.
private let defrostingAttacks: Set<String> = [
    "flamewheel", "flareblitz", "fusionflare", "hydrosteam", "matchagotcha", "pyroball",
    "sacredfire", "scald", "scorchingsands", "steameruption"
]

func triageBonus(user: PokemonSet, target: PokemonSet, moveID: String, catalog: Catalog) -> Int {
    guard drainingAttacks.contains(moveID), matchupAbility(user, against: target, catalog: catalog) == "triage",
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

    private func applyReplyStages(after request: DamageRequest, boosts: inout Stats, lowered: inout Bool,
                                  details: inout [String]) throws {
        let move = catalog.resolve(request.move)
        if move == "clearsmog" {
            boosts = .zero
            details.append("Clear Smog reset stat stages before the reply.")
            return
        }
        let drop = replyDrop(move)
        // Accuracy is outside the five damage stats, but losing it still
        // triggers Lash Out, Defiant and Competitive on a successful reply.
        let accuracy = move == "mudslap"
        guard drop != nil || accuracy else { return }
        let stat = drop?.0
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
            || (accuracy && ["keeneye", "illuminate", "mindseye"].contains(ability))
            || (item == "clearamulet" && ability != "contrary") { return }

        // Reflection can change the opponent's stages. Consumed items and active
        // paradox boosts also need state that the two independent damage rolls lack.
        let activeParadox = request.defender.side.speedBoost
            || (target == "quarkdrive" && (request.terrain == "Electric" || item == "boosterenergy"))
            || (target == "protosynthesis" && (request.weather == "Sun" || item == "boosterenergy"))
        if ability == "mirrorarmor" || activeParadox || item == "whiteherb" || item == "ejectpack" {
            throw DamageIssue("Check the stat changes from \(request.move) before the reply.")
        }
        let before = boosts
        if let (stat, amount) = drop {
            let change = ability == "contrary" ? amount : ability == "simple" ? -2 * amount : -amount
            boosts[stat] = min(6, max(-6, before[stat] + change))
            lowered = boosts[stat] < before[stat]
        } else if ability != "contrary" {
            lowered = true
            details.append("\(request.move) lowered accuracy before the reply.")
        }
        if lowered {
            if target == "competitive" { boosts.spa = min(6, boosts.spa + 2) }
            if target == "defiant" { boosts.atk = min(6, boosts.atk + 2) }
        }
        for key in Stat.allCases where boosts[key] != before[key] {
            details.append("\(request.move) · \(key.rawValue.uppercased()) stage \(before[key]) → \(boosts[key]) before the reply.")
        }
    }

    // The attacker's new Speed is part of a Gyro Ball or Electro Ball reply.
    // Sheer Force suppresses secondary boosts but not a primary self change.
    private func applyAttackerStages(after request: DamageRequest, hit: DamageRange, boosts: inout Stats,
                                     details: inout [String]) throws {
        let move = catalog.resolve(request.move)
        let active = request.defender.ability != "Neutralizing Gas" || request.attacker.item == "Ability Shield"
        let ability = active ? catalog.resolve(hit.attackerAbility ?? request.attacker.ability) : ""
        let before = boosts
        if let change = hit.attackerSpeedChange {
            boosts.spe = min(6, max(-6, boosts.spe + change))
            let lost = max(0, before.spe - boosts.spe)
            if ability == "defiant" { boosts.atk = min(6, boosts.atk + 2 * lost) }
            if ability == "competitive" { boosts.spa = min(6, boosts.spa + 2 * lost) }
            if lost > 0 && ["White Herb", "Eject Pack"].contains(request.attacker.item ?? "") {
                throw DamageIssue("Check the opponent’s item after contact.")
            }
        }
        let speed: Int
        switch move {
        case "aquastep", "aurawheel", "esperwing", "flamecharge", "rapidspin", "trailblaze":
            speed = ability == "sheerforce" ? 0 : 1
        case "scaleshot": speed = 1
        case "hammerarm", "icehammer": speed = -1
        case "spinout": speed = -2
        default: speed = 0
        }
        let factor = ability == "contrary" ? -1 : ability == "simple" ? 2 : 1
        if move == "scaleshot" { boosts.def = min(6, max(-6, boosts.def - factor)) }
        boosts.spe = min(6, max(-6, boosts.spe + speed * factor))
        if (boosts.def < before.def || boosts.spe < before.spe), ability != "klutz",
           ["White Herb", "Eject Pack"].contains(request.attacker.item ?? "") {
            throw DamageIssue("Check the opponent’s item after \(request.move).")
        }
        if boosts != before {
            details.append("\(request.move) · opponent DEF \(boosts.def), SPE \(boosts.spe) before the reply.")
        }
    }

    private enum Interruption { case flinch, possibleSwitch }

    private func interruption(after move: String, from source: PokemonSet, against target: PokemonSet,
                              alliesFainted: Int) -> Interruption? {
        guard ["fakeout", "upperhand", "dragontail", "circlethrow"].contains(move) else { return nil }
        let attacker = orderAbilityActive(source, against: target, catalog: catalog)
            ? matchupAbility(source, against: target, catalog: catalog) : nil
        let defender = orderAbilityActive(target, against: source, catalog: catalog)
            ? matchupAbility(target, against: source, catalog: catalog) : nil
        let item = defender == "klutz" ? nil : target.item.map(catalog.resolve)
        let bypass = ["moldbreaker", "turboblaze", "teravolt"].contains(attacker ?? "") && item != "abilityshield"
        let ability = bypass ? nil : defender
        if move == "fakeout" || move == "upperhand" {
            if attacker == "sheerforce" || item == "covertcloak" || ability == "innerfocus" || ability == "shielddust" {
                return nil
            }
            return .flinch
        }
        if alliesFainted == 5 || ability == "guarddog" || ability == "suctioncups" { return nil }
        return .possibleSwitch
    }

    private struct Reply {
        var set: PokemonSet
        var foe: PokemonSet
        var conditions: MatchupConditions
    }

    // Pair HP with the held item on each possible roll. A berry can heal
    // between two hits, well before the user has an opportunity to reply.
    private func replies(_ set: PokemonSet, foe: PokemonSet, after hit: DamageRange, conditions: MatchupConditions) -> [Reply] {
        let endpoints = hit.minimum == hit.maximum ? [hit.maximum] : [hit.maximum, hit.minimum]
        let outcomes = hit.outcomes ?? endpoints.map { DamageRange.Outcome(hp: hit.hp - $0, consumed: false) }
        return outcomes.map { outcome in
            var position = Reply(set: set, foe: foe, conditions: conditions)
            position.conditions.own.hp = outcome.hp
            outcome.halfHPAbility?.apply(to: &position.conditions.own.boosts)
            if let hp = outcome.attackerHP { position.conditions.opponent.hp = hp }
            if outcome.consumed {
                position.set.item = nil
                hit.itemBoost?.apply(to: &position.conditions.own.boosts)
            }
            if outcome.attackerConsumed == true {
                position.foe.item = nil
                hit.attackerItemBoost?.apply(to: &position.conditions.opponent.boosts)
            }
            if outcome.transferred == true {
                swap(&position.set.item, &position.foe.item)
            }
            return position
        }
    }

    private func answer(_ set: PokemonSet, foe: PokemonSet, rule: MatchupRule) -> CheckEvidence {
        var conditions = rule.conditions
        conditions.own.tera = false
        let prefix = name(set) + " · "
        var details = [String]()
        var positions = [Reply(set: set, foe: foe, conditions: conditions)]
        var incoming: (request: DamageRequest, hit: DamageRange)?
        var statLowered = false
        var possibleSwitch: String?
        if rule.standard == .surviveKO {
            do {
                var request = try DamageRequest(attacker: foe, defender: set, move: rule.incomingMove,
                                                conditions: conditions, incoming: true, catalog: catalog)
                request.forReply = true
                // A power curve and a threshold ability (Eruption and
                // Blaze, for example) can put the worst roll in the middle.
                request.hpDependentReply = set.moves.contains {
                    ["eruption", "waterspout", "dragonenergy", "flail", "reversal"].contains(catalog.resolve($0))
                }
                let hit = try damage.range(request)
                incoming = (request, hit)
                var responder = set, opponent = foe
                if let seed = request.defender.consumedSeed {
                    responder.item = nil
                    conditions.own = request.defender.side
                    details.append("\(name(set)) consumed \(seed) before \(request.move).")
                }
                if let seed = request.attacker.consumedSeed {
                    opponent.item = nil
                    conditions.opponent = request.attacker.side
                    details.append("\(name(foe)) consumed \(seed) before \(request.move).")
                }
                details.append(prefix + request.move + " incoming · " + hit.display)
                guard hit.survives else { return CheckEvidence(.fail, details) }
                if let trigger = hit.outcomes?.compactMap(\.halfHPAbility).first {
                    if trigger == .angerShell, request.defender.item == "Eject Pack" {
                        return .review(prefix + "Check whether Eject Pack switches the user out after Anger Shell.")
                    }
                    let partial = hit.outcomes?.contains { $0.halfHPAbility == nil } == true
                    details.append(trigger.rawValue + (partial ? " activates on some rolls." : " activates before the reply."))
                }
                let move = catalog.resolve(request.move)
                if ["explosion", "mistyexplosion", "selfdestruct"].contains(move)
                    || hit.outcomes?.contains(where: { $0.attackerHP == 0 }) == true {
                    return .review(prefix + "The opponent can faint before the reply.")
                }
                if let type = hit.attackerType {
                    details.append("\(name(foe)) became \(type) before the reply.")
                }
                if let ability = hit.attackerAbility {
                    details.append("\(name(foe)) gained \(ability) on contact.")
                }
                if hit.grounded == true {
                    details.append("\(request.move) grounded \(name(set)) before the reply.")
                }
                if let status = hit.statusAfterHit {
                    conditions.own.paralyzed = status == "par"
                    conditions.own.status = conditions.own.paralyzed ? "" : status
                    let label = status.isEmpty ? "clear" : status.uppercased()
                    details.append("\(name(set)) · status before the reply · \(label)")
                }
                if let change = hit.abilityBoost {
                    change.apply(to: &conditions.own.boosts)
                    details.append("\(request.defender.ability) · \(change.stat.rawValue.uppercased()) stage \(conditions.own.boosts[change.stat]) before the reply.")
                } else if hit.absorbedBy != nil || hit.charged == true {
                    details.append("\(request.defender.ability) activated before the reply.")
                }
                if hit.maximum > 0, drainingAttacks.contains(move),
                   (conditions.opponent.hp ?? request.attacker.maxHP) < request.attacker.maxHP {
                    return .review(prefix + "Check the opponent’s recovery before the reply.")
                }
                if hit.maximum > 0 {
                    switch interruption(after: move, from: foe, against: set, alliesFainted: conditions.own.alliesFainted) {
                    case .flinch:
                        return CheckEvidence(.fail, details + [request.move + " prevents the reply by flinching the target."])
                    case .possibleSwitch:
                        possibleSwitch = request.move
                    case nil: break
                    }
                    try applyReplyStages(after: request, boosts: &conditions.own.boosts,
                                         lowered: &statLowered, details: &details)
                    try applyAttackerStages(after: request, hit: hit, boosts: &conditions.opponent.boosts, details: &details)
                    // Seed Sower triggers on the damaging hit, before Ice Spinner clears terrain.
                    switch hit.fieldChange {
                    case .grassyTerrain:
                        conditions.terrain = "Grassy"
                        conditions.own.consumeSeed(item: &responder.item, terrain: conditions.terrain,
                                                   ability: catalog.resolve(request.defender.ability), catalog: catalog)
                        conditions.opponent.consumeSeed(item: &opponent.item, terrain: conditions.terrain,
                                                        ability: catalog.resolve(request.attacker.ability), catalog: catalog)
                        details.append("Seed Sower started Grassy Terrain.")
                    case .sand:
                        conditions.weather = .sand
                        details.append("Sand Spit started a sandstorm.")
                    case nil: break
                    }
                    if !conditions.terrain.isEmpty, ["icespinner", "steelroller"].contains(move) {
                        details.append("\(request.move) removed \(conditions.terrain) Terrain before the reply.")
                        conditions.terrain = ""
                    }
                }
                // A change of item, form or stats between attacks can change
                // the return hit. Do not invent a post-hit state in these cases.
                if hit.maximum > 0 && (["knockoff", "trick", "switcheroo", "uturn", "voltswitch", "flipturn",
                                        "closecombat", "headlongrush", "superpower", "makeitrain",
                                        "armorcannon", "dragonascent", "hyperspacefury", "psyshieldbash", "spitup"].contains(move)
                    || ["weaknesspolicy", "ejectbutton", "redcard"].contains(set.item.map(catalog.resolve) ?? "")
                    || ["stamina", "weakarmor", "angerpoint", "emergencyexit", "wimpout"].contains(catalog.resolve(request.defender.ability))) {
                    return .review(prefix + "Check the change of state before the reply.")
                }
                if hit.outcomes?.contains(where: { $0.transferred == true }) == true {
                    details.append("A held item can change hands before the reply.")
                }
                positions = replies(responder, foe: opponent, after: hit, conditions: conditions)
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
                let hit = knockout(position.set, position.foe, move: move.id, conditions: position.conditions,
                                   after: incoming, statLowered: statLowered,
                                   lostItem: set.item != nil && position.set.item == nil,
                                   foeLostItem: foe.item != nil && position.foe.item == nil)
                if seen.insert(hit.status).inserted { checks.append(hit) }
                if hit.status == .fail { break }
            }
            let result = CheckEvidence.all(checks)
            // Being forced out cannot rescue a reply that already falls short.
            if result.status == .pass {
                if let move = possibleSwitch {
                    return CheckEvidence(.review, details + ["Check whether \(move) forces a switch before the reply."])
                }
                return CheckEvidence(.pass, details + result.lines)
            }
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
        if a == b && (uncertainOrder(set, against: foe) || uncertainOrder(foe, against: set)) {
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
            let klutz = matchupAbility(user, against: target, catalog: catalog) == "klutz"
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
                          conditions: MatchupConditions, after incoming: (request: DamageRequest, hit: DamageRange)? = nil,
                          statLowered: Bool = false, lostItem: Bool = false, foeLostItem: Bool = false) -> CheckEvidence {
        let id = catalog.resolve(move)
        var conditions = conditions
        if conditions.own.status == "frz", defrostingAttacks.contains(id) {
            conditions.own.status = ""
        }
        guard !requiresSetup(id, user: set, target: foe, conditions: conditions),
              !["slp", "frz"].contains(conditions.own.status) else {
            return .review("\(name(set)) · \(catalog.moves[id]?.name ?? move) requires a turn condition.")
        }
        do {
            let hit = incoming?.hit
            var request = try DamageRequest(attacker: set, defender: foe, move: move, conditions: conditions,
                                            incoming: false, after: incoming?.request, catalog: catalog)
            request.defenderType = hit?.attackerType
            request.defenderAbility = hit?.attackerAbility
            request.damagedEarlier = (hit?.minimum ?? 0) > 0
            request.actedAfterOpponent = hit != nil
            request.statLoweredEarlier = statLowered
            request.opponentDamagedEarlier = hit?.attackerHurt == true
            // Starting without an item does not activate Unburden. Either
            // side can consume a berry on just some rolls of the first hit.
            request.attackerAbilityOn = request.attackerAbilityOn
                || (hit?.absorbedBy == "Flash Fire" && request.attacker.ability == "Flash Fire")
                || (lostItem && request.attacker.ability == "Unburden")
            request.defenderAbilityOn = request.defenderAbilityOn || (foeLostItem && request.defender.ability == "Unburden")
            request.attackerCharged = hit?.charged == true
            request.attackerGrounded = hit?.grounded == true
            let result = try damage.range(request)
            return CheckEvidence(result.guaranteesKO ? .pass : .fail,
                ["\(name(set))’s \(request.move) → \(name(foe)) · " + result.display])
        } catch { return .review("\(name(set)) · \(error.localizedDescription)") }
    }
}
