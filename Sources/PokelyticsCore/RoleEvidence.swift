import Foundation

public struct RoleEvidence: Hashable, Sendable {
    public let source: String
    public let isAbility: Bool
    public let condition: String?

    /// The five original roles stay in TeamAnalyzer and are never assigned new
    /// mask bits. Conditional or ambiguous effects use explicit rules here.
    public static func collect(set: PokemonSet, catalog: Catalog) -> [TeamRole: [RoleEvidence]] {
        collect(set: set, base: TeamAnalyzer.compile(set, catalog: catalog).utility,
                ability: ThreatAnalyzer.knownAbility(set, catalog: catalog), catalog: catalog)
    }

    static func collect(set: PokemonSet, base: [UtilityRole: [String]], ability: String?,
                        catalog: Catalog) -> [TeamRole: [RoleEvidence]] {
        var result: [TeamRole: [RoleEvidence]] = [:]
        func add(_ role: TeamRole, _ id: String, _ condition: String? = nil, ability: Bool = false) {
            result[role, default: []].append(Self(source: id, isAbility: ability, condition: condition))
        }
        for (key, moves) in base {
            guard let role = TeamRole(rawValue: key.rawValue) else { continue }
            for move in moves { add(role, move, conditions[move]) }
        }
        var seen = Set<String>()
        for raw in set.moves {
            let id = catalog.resolve(raw)
            guard seen.insert(id).inserted, let move = catalog.moves[id], move.eligible else { continue }
            let condition = conditions[id]
            for role in moveRoles[id] ?? [] { add(role, id, condition) }
            if move.category != .status && ((move.priority ?? 0) > 0 || id == "grassyglide") {
                add(.priority, id, condition)
            }
        }
        if let ability {
            switch ability {
            case "drizzle", "drought", "snowwarning", "sandstream": add(.weather, ability, "On entry", ability: true)
            case "electricsurge", "grassysurge", "mistysurge", "psychicsurge": add(.terrain, ability, "On entry", ability: true)
            case "toxicdebris": add(.hazards, ability, "When struck by a physical attack", ability: true)
            default: break
            }
        }
        return result
    }

    private static let conditions = [
        "courtchange": "Swaps side conditions, including your own hazards",
        "suckerpunch": "Only against an attacking foe", "thunderclap": "Only against an attacking foe",
        "grassyglide": "Requires Grassy Terrain and grounding", "firstimpression": "Only on entry",
        "fakeout": "Only on entry", "upperhand": "Requires opposing priority",
        "auroraveil": "Requires snow", "rapidspin": "Must hit", "mortalspin": "Must hit",
        "icespinner": "Must hit", "defog": "Also clears opposing hazards",
        "wish": "Heals the recipient on the following turn", "healingwish": "User faints",
        "lunardance": "User faints", "shedtail": "Requires sufficient HP", "strengthsap": "Depends on target Attack",
        "moonlight": "Healing varies with weather", "synthesis": "Healing varies with weather",
        "morningsun": "Healing varies with weather", "shoreup": "Healing varies with weather",
        "chillyreception": "Sets snow and switches", "trickroom": "Reverses equal-priority order",
        "knockoff": "Requires a removable item", "nuzzle": "Must hit"
    ]
    private static let moveRoles: [String: [TeamRole]] = {
        let rules: [(TeamRole, String)] = [
            (.pivot, "uturn voltswitch flipturn teleport partingshot chillyreception shedtail"),
            (.speedControl, "tailwind trickroom stickyweb thunderwave nuzzle icywind electroweb rocktomb bulldoze lowsweep glare scaryface stringshot mudshot cottonspore"),
            (.itemRemoval, "knockoff corrosivegas"),
            (.recovery, "recover roost slackoff softboiled milkdrink shoreup moonlight morningsun synthesis strengthsap healorder"),
            (.teamHealing, "wish healingwish lunardance"),
            (.status, "thunderwave willowisp toxic poisonpowder stunspore nuzzle glare banefulbunker toxicspikes"),
            (.setup, "swordsdance dragondance nastyplot calmmind quiverdance shellsmash bulkup bellydrum coil shiftgear victorydance growth tailglow workup tidyup clangoroussoul"),
            (.disruption, "taunt encore disable torment haze clearsmog knockoff trick switcheroo healblock psychicnoise partingshot"),
            (.terrainRemoval, "icespinner defog steelroller splinteredstormshards"),
            (.weather, "raindance sunnyday sandstorm snowscape chillyreception"),
            (.terrain, "electricterrain grassyterrain mistyterrain psychicterrain"),
            (.courtChange, "courtchange")
        ]
        var result: [String: [TeamRole]] = [:]
        for (role, names) in rules {
            for id in names.split(separator: " ") { result[String(id), default: []].append(role) }
        }
        return result
    }()
}
