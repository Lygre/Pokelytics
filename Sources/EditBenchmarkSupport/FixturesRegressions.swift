import Foundation
import PokelyticsCore

extension Fixtures {
    static func regressions(_ sample: Team, _ catalog: Catalog) throws -> [Fixture] {
        var cases = [Fixture]()
        func add(_ id: String, _ stratum: String, _ request: EditRequest, templates: [String: [String]] = [:]) {
            cases.append(Fixture(id: id, stratum: stratum, request: request, catalog: catalog, templates: templates))
        }
        func locked(except slots: Set<Int>) -> Team {
            var team = sample
            for index in team.members.indices { team.members[index].locked = !slots.contains(index) }
            return team
        }
        func open(_ fields: EditField...) -> Set<EditField> { EditField.all.subtracting(fields) }
        let steel = sample.members[1].id, dragon = sample.members[2].id, fairy = sample.members[5].id
        let three = EditGoal(metric: bird, desired: 3)
        for loss in [false, true] {
            let id = loss ? steel : dragon
            let pair = EditRequest(team: locked(except: [loss ? 1 : 2, 5]), goal: three,
                constraints: [hazards, removal], protected: [id: open(.move(loss ? 1 : 3)), fairy: open(.move(2))],
                allowed: [.move], movePool: [id: [loss ? "voltswitch" : "firepunch"], fairy: ["thunderbolt"]])
            add(loss ? "setter-loss" : "quick-pair", "handoff", pair)
        }
        for blocked in [false, true] {
            var relay = locked(except: [1, 2, 5])
            relay.members[1].set.moves[1] = "icespinner"
            relay.members[1].locked = blocked
            add(blocked ? "relay-locked" : "relay", "handoff",
                EditRequest(team: relay, goal: three, constraints: [hazards, removal],
                    protected: [steel: open(.move(1)), dragon: open(.move(3)), fairy: open(.move(2))],
                    allowed: [.move], movePool: [steel: ["stealthrock"], dragon: ["firepunch"], fairy: ["thunderbolt"]]))
        }

        // KeepRosterView overlays all fields for a Build Around favorite,
        // regardless of its explicit lock. Its preferred move would satisfy the
        // same target as the two teammates that remain available.
        let core = locked(except: [1, 2, 5])
        let anchor = try BuildAnchor(team: core, memberID: dragon, catalog: catalog)
        add("favorite", "protection", EditRequest(team: core, goal: three, constraints: [hazards, removal],
            protected: [anchor.memberID: EditField.all, steel: open(.move(3), .item), fairy: open(.move(3))],
            allowed: [.move, .item], movePool: [dragon: ["firepunch"], steel: ["voltswitch"], fairy: ["thunderbolt"]]))
        add("alias", "protection", EditRequest(team: locked(except: [5]), goal: .init(metric: bird, desired: 2),
            protected: [fairy: open(.move(3))], allowed: [.move], movePool: [fairy: ["tbolt", "Thunderbolt"]]))

        for mixed in [false, true] {
            var team = locked(except: mixed ? [2, 5] : [2])
            team.members[2].set.evs = slow
            add(mixed ? "mixed" : "speed270", "speed-composition",
                EditRequest(team: team, goal: .init(metric: .speed(270), desired: 1, memberID: dragon),
                    constraints: mixed ? [.init(metric: bird, desired: 2)] : [],
                    protected: [dragon: open(.nature, .evs), fairy: open(.move(2))],
                    movePool: [fairy: ["thunderbolt"]]), templates: mixed ? [:] : dance)
        }
        let thresholds = try sample.members.map { member in
            guard let value = SpeedAnalyzer.line(set: member.set, catalog: catalog).effective else {
                throw CatalogError.corrupt(member.set.species)
            }
            return EditGoal(metric: .speed(value), desired: 1, memberID: member.id)
        }
        for depth in 1...6 {
            add("depth-\(depth)", "team-depth",
                EditRequest(team: locked(except: Set(0..<depth)), goal: thresholds[0],
                            constraints: Array(thresholds.prefix(depth).dropFirst()), allowed: [.item]))
        }

        let kingdra = roster([PokemonSet(species: "kingdra", ability: "sniper", nature: "serious",
                                        evs: Stats(spe: 252), moves: ["surf"])], catalog)
        let id = kingdra.members[0].id
        let debris = roster([try build("glimmora-lead", catalog)], catalog)
        let meteor = roster([try build("glimmora-meteor", catalog)], catalog)
        for enabled in [false, true] {
            let toggle = enabled ? "on" : "off"
            let rain = AnalysisScenario(withAbilities: enabled, speed: [id: .init(weather: .rain)])
            add("kingdra-\(toggle)", "context", EditRequest(team: kingdra, goal: .init(metric: .speed(300), desired: 1),
                context: .init(scenario: rain), allowed: [.ability]))
            // The lead can trade its setter move for another attack. The other
            // Glimmora can change ability alongside a Scarf, losing the role.
            let context = AnalysisContext(scenario: .init(withAbilities: enabled))
            add("debris-\(toggle)", "context",
                EditRequest(team: debris, goal: .init(metric: .speed(300), desired: 1), context: context,
                    protected: [id: open(.move(0), .item)], allowed: [.move, .item], movePool: [id: ["sludgewave"]]))
            add("corrosion-\(toggle)", "context",
                EditRequest(team: meteor, goal: .init(metric: .speed(300), desired: 1), context: context,
                            allowed: [.ability, .item]))
        }
        add("invalid-trigger", "context", EditRequest(team: locked(except: [1]),
            goal: .init(metric: .speed(600), desired: 1),
            context: .init(scenario: .init(speed: [steel: .init(speedBoost: true)])), allowed: [.nature, .item]))
        let clod = roster([try build("clodsire-unaware", catalog)], catalog)
        add("weakness", "context", EditRequest(team: clod, goal: .init(metric: .weakness(.water), desired: 0),
            constraints: [.init(metric: .resistance(.water), desired: 1)], allowed: [.ability]))
        for reverse in [false, true] {
            add(reverse ? "tie-trick" : "tie-normal", "context",
                EditRequest(team: kingdra, goal: .init(metric: .speed(269), desired: 1),
                            context: .init(scenario: .init(trickRoom: reverse)), allowed: [.nature]))
        }
        add("already-met", "exit", EditRequest(team: sample, goal: hazards, constraints: [three]))
        let setter = roster([sample.members[5].set], catalog)
        add("conflict", "exit", EditRequest(team: setter, goal: .init(metric: bird, desired: 1),
            constraints: [hazards], protected: [id: open(.move(2))], allowed: [.move], movePool: [id: ["thunderbolt"]]))
        for beyond in [false, true] {
            // The dance template replaces slot 3 + item. With fast EVs it
            // overlaps a product that can still gain a third (nature) field.
            // With slow EVs and Jolly it instead changes four fields at once.
            var original = sample.members[2].set
            original.item = "choiceband"
            original.moves.removeLast()
            if beyond {
                original.evs = slow
                original.nature = "jolly"
            }
            let solo = roster([original], catalog)
            let request = EditRequest(team: solo, goal: .init(metric: .role(.terrainRemoval), desired: 1),
                constraints: beyond ? [] : [.init(metric: .speed(270), desired: 1)],
                protected: [id: open(.move(3), .item, .nature, .evs)], movePool: [id: ["icespinner"]])
            add(beyond ? "beyond-d" : "overlap", "template", request, templates: dance)
        }
        return cases
    }
}
