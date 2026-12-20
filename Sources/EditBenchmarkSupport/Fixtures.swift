import Foundation
import PokelyticsCore

/// Fixed, compact domains use hand-entered alternatives. Their cross products
/// never depend on a shortlist or on the contents of EditCandidates.
enum Fixtures {
    static func anchors(_ catalog: Catalog) throws -> [Fixture] {
        let team = try faultLine(catalog)
        let historical = try controlled(team, catalog)
        return historical + bounded(team, catalog) + (try regressions(team, catalog))
    }

    static func roster(_ sets: [PokemonSet], _ catalog: Catalog, sample: Int = 0) -> Team {
        // Slot zero is the team. Members keep their IDs through permutations.
        func fixed(_ slot: Int) -> UUID {
            UUID(uuidString: String(format: "19122026-%04x-4000-8000-%012llx", slot, UInt64(sample)))!
        }
        return Team(id: fixed(0), name: "Benchmark", catalogRevision: catalog.revision,
                    members: sets.enumerated().map { Member(id: fixed($0.offset + 1), set: $0.element) })
    }

    static func build(_ id: String, _ catalog: Catalog) throws -> PokemonSet {
        guard let build = catalog.sets.first(where: { $0.id == id && $0.validated }) else {
            throw CatalogError.corrupt(id)
        }
        return build.set
    }

    static func faultLine(_ catalog: Catalog) throws -> Team {
        let ids = ["kingambit-endgame", "irontreads-support", "dragonite-dance",
                   "primarina-pivot", "dragapult-specs", "clefable-rocks"]
        var team = roster(try ids.map { try build($0, catalog) }, catalog)
        team.name = "Fault Line"
        return team
    }

    static let slow = Stats(hp: 252, atk: 252, spd: 4)
    static let fast = Stats(atk: 252, spd: 4, spe: 252)
    static let dance = ["dragonite": ["dragonite-dance"]]
    static let bird = EditMetric.attackers(.species("corviknight"))
    static let hazards = EditGoal(metric: .role(.hazards), desired: 1)
    static let removal = EditGoal(metric: .role(.hazardRemoval), desired: 1)

    /// Stored as full sets, including unchanged, so replay needn't draw
    /// candidates or import an external oracle. Only the named slot may differ.
    static func moveValues(_ member: Member, slot: Int, pool: [String]) -> [PokemonSet] {
        [member.set] + pool.map { move in
            var set = member.set
            if slot == set.moves.count { set.moves.append(move) }
            else { set.moves[slot] = move }
            return set
        }
    }

    private static func controlled(_ sample: Team, _ catalog: Catalog) throws -> [Fixture] {
        var team = sample
        team.members = [sample.members[0], sample.members[2], sample.members[1]]
        team.members[0].locked = true
        team.members[1].locked = true
        team.members[2].set.moves = ["ironhead", "heavyslam", "earthquake", "earthpower"]
        let treads = team.members[2]
        let roles = ["voltswitch", "stealthrock", "rapidspin"]
        let pivot = EditRequest(team: team, goal: .init(metric: .role(.pivot), desired: 1),
                                constraints: [hazards, removal], allowed: [.move], movePool: [treads.id: Set(roles)])
        var values = [treads.set]
        for slot in 0..<4 {
            // Keep or replace this slot. A replacement cannot occur twice.
            let replacements = values.flatMap { current in
                roles.filter { !current.moves.contains($0) }.map { move in
                    var copy = current
                    copy.moves[slot] = move
                    return copy
                }
            }
            values += replacements
        }
        let iron = Fixture(id: "irontreads", stratum: "role-composition", request: pivot, catalog: catalog,
                           explicit: [treads.id: values])

        var dragon = sample.members[2].set
        dragon.moves = Array(dragon.moves.prefix(3))
        dragon.evs = slow
        guard dragon.item == "heavydutyboots", dragon.nature == "adamant",
              sample.members[2].set.evs == fast else { throw CatalogError.corrupt("dragonite-dance") }
        let solo = roster([dragon], catalog)
        let id = solo.members[0].id
        func speed(_ name: String, depth: Int, fire: Bool) -> Fixture {
            let pool = fire ? ["firepunch"] : ["firepunch", "thunderpunch", "icepunch", "flamethrower"]
            let request = EditRequest(team: solo, goal: .init(metric: .speed(420), desired: 1, memberID: id),
                constraints: fire ? [.init(metric: bird, desired: 1)] : [],
                protected: [id: EditField.all.subtracting([.move(3), .item, .nature, .evs])],
                allowed: [.move, .item, .nature, .evs], movePool: [id: Set(pool)])
            return Fixture(id: name, stratum: fire ? "domain-depth" : "speed-composition",
                           request: request, catalog: catalog, templates: dance,
                           explicit: [id: dragonValues(dragon, pool: pool, depth: depth)], depth: depth)
        }

        let grass = roster([("dragonite", "multiscale"), ("mew", "synchronize"), ("tyranitar", "sandstream")].map {
            PokemonSet(species: $0.0, level: 100, ability: $0.1, nature: "serious",
                       evs: slow, ivs: .perfect, moves: ["protect"])
        }, catalog)
        let pools = [
            ["fireblast", "firepunch", "firespin", "flamethrower", "heatwave", "icepunch"],
            ["blastburn", "burningjealousy", "fireblast", "firefang", "firepledge", "firepunch", "firespin",
             "flamecharge", "flamethrower", "flareblitz", "heatcrash", "heatwave", "overheat", "temperflare"],
            ["fireblast"]
        ]
        let beam = oneSlot("beam", members: grass.members, pools: pools, slot: 1, base: grass, catalog: catalog,
                           goal: .init(metric: .attackers(.types([.grass])), desired: 3), stratum: "beam")
        return [iron, speed("dragonite", depth: 3, fire: false), beam,
                speed("firepunch-d3", depth: 3, fire: true), speed("firepunch-d4", depth: 4, fire: true)]
    }

    private static func dragonValues(_ dragon: PokemonSet, pool: [String], depth: Int) -> [PokemonSet] {
        let natures = ["adamant", "bashful", "bold", "brave", "calm", "careful", "docile", "gentle", "hardy",
                       "hasty", "impish", "jolly", "lax", "lonely", "mild", "modest", "naive", "naughty", "quiet",
                       "quirky", "rash", "relaxed", "sassy", "serious", "timid"]
        var options = [PokemonSet]()
        for move in [nil] + pool.map(Optional.some) {
            for item in [dragon.item, "choicescarf", nil] {
                for nature in natures {
                    for evs in [slow, fast] {
                        let edits = [move != nil, item != dragon.item, nature != dragon.nature, evs != dragon.evs]
                        guard edits.filter({ $0 }).count <= depth else { continue }
                        var value = dragon
                        if let move { value.moves.append(move) }
                        value.item = item
                        value.nature = nature
                        value.evs = evs
                        options.append(value)
                    }
                }
            }
        }
        return options
    }

    private static func oneSlot(_ id: String, members: [Member], pools: [[String]], slot: Int,
                                base: Team, catalog: Catalog, goal: EditGoal, constraints: [EditGoal] = [],
                                stratum: String = "fourth-move") -> Fixture {
        var team = base
        team.members = members
        let options = Dictionary(uniqueKeysWithValues: zip(members, pools).map {
            ($0.id, moveValues($0, slot: slot, pool: $1))
        })
        let request = EditRequest(team: team, goal: goal, constraints: constraints,
            protected: options.mapValues { _ in EditField.all.subtracting([.move(slot)]) },
            allowed: [.move], movePool: Dictionary(uniqueKeysWithValues: zip(members, pools).map { ($0.id, Set($1)) }))
        return Fixture(id: id, stratum: stratum, request: request, catalog: catalog, explicit: options)
    }

    /// Mirror the six BoundedSearchTests pools and all three cyclic orderings
    /// from EditSearchTests. The fixed IDs let ties survive team reordering.
    private static func bounded(_ team: Team, _ catalog: Catalog) -> [Fixture] {
        let fairy = team.members[5], dragon = team.members[2], steel = team.members[1]
        let fairyMoves = ["thunderbolt", "firepunch", "flamethrower", "chargebeam", "icebeam",
                          "calmmind", "healingwish", "focusblast", "encore", "lightscreen",
                          "psychic", "shadowball", "protect"]
        let dragonMoves = ["thunderpunch", "firepunch", "flamethrower", "roost", "tailwind",
                           "encore", "dragonclaw", "icepunch", "hurricane", "brickbreak",
                           "dracometeor", "icebeam", "aquajet"]
        let steelMoves = ["voltswitch", "wildcharge", "thunderfang", "thunder", "bodypress",
                          "earthpower", "flashcannon", "gyroball", "icefang", "icespinner",
                          "ironhead", "megahorn", "rockslide", "sandstorm", "stoneedge",
                          "supercellslam", "rest", "protect", "irondefense", "electroball",
                          "electricterrain", "bodyslam", "bulldoze", "heavyslam", "rocktomb"]
        let cases: [[(Member, [String])]] = [
            [(fairy, fairyMoves), (dragon, ["firepunch", "thunderpunch", "stoneedge"])],
            [(dragon, dragonMoves), (steel, ["voltswitch", "wildcharge", "ironhead"])],
            [(steel, steelMoves), (fairy, ["thunderbolt", "firepunch", "icebeam"])],
            [(fairy, fairyMoves), (dragon, ["firepunch", "heatwave", "roost", "icepunch"]),
             (steel, ["voltswitch", "wildcharge"])],
            [(fairy, ["thunderbolt", "fireblast", "knockoff", "healingwish"]), (dragon, dragonMoves),
             (steel, ["thunderfang", "voltswitch"])],
            [(fairy, ["chargebeam", "thunderpunch"]), (dragon, ["flamethrower", "thunder"]),
             (steel, steelMoves)]
        ]
        var fixtures = cases.enumerated().map { index, pairs in
            oneSlot("bounded-\(index + 1)", members: pairs.map(\.0), pools: pairs.map(\.1), slot: 3,
                    base: team, catalog: catalog, goal: .init(metric: bird, desired: pairs.count), constraints: [hazards])
        }
        var ordering = [(dragon, ["firepunch", "thunderpunch"]), (fairy, ["thunderbolt"]), (steel, ["voltswitch"])]
        for id in ["permutation", "permutation-2", "permutation-3"] {
            fixtures.append(oneSlot(id, members: ordering.map(\.0), pools: ordering.map(\.1), slot: 3,
                                    base: team, catalog: catalog, goal: .init(metric: bird, desired: 2)))
            ordering.append(ordering.removeFirst())
        }
        fixtures.append(oneSlot("tie", members: [steel], pools: [["thunderfang", "thunder"]], slot: 3,
                                base: team, catalog: catalog, goal: .init(metric: bird, desired: 1)))
        return fixtures
    }
}
