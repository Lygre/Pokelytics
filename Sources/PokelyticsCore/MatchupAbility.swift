// The pinned Gen 9 abilities with Showdown's notrace flag. Trace uses the
// opposing starting ability on entry, before either side Terastallizes.
private let cannotTrace: Set<String> = [
    "asoneglastrier", "asonespectrier", "battlebond", "comatose", "commander", "disguise",
    "embodyaspectcornerstone", "embodyaspecthearthflame", "embodyaspectteal", "embodyaspectwellspring",
    "flowergift", "forecast", "hungerswitch", "iceface", "illusion", "imposter", "multitype",
    "neutralizinggas", "poisonpuppeteer", "powerconstruct", "powerofalchemy", "protosynthesis",
    "quarkdrive", "receiver", "rkssystem", "schooling", "shieldsdown", "stancechange",
    "teraformzero", "terashell", "terashift", "trace", "zenmode", "zerotohero"
]

/// Resolve against the original legal sets. A copied ability is battle state
/// and must never replace the ability on the saved set or the opponent.
func matchupAbility(_ user: PokemonSet, against target: PokemonSet?, catalog: Catalog) -> String? {
    let ability = ThreatAnalyzer.knownAbility(user, catalog: catalog)
    guard ability == "trace", user.item.map(catalog.resolve) != "abilityshield",
          let other = ThreatAnalyzer.knownAbility(target, catalog: catalog),
          !cannotTrace.contains(other) else { return ability }
    return other
}

func orderAbilityActive(_ user: PokemonSet, against target: PokemonSet?, catalog: Catalog) -> Bool {
    target?.ability.map(catalog.resolve) != "neutralizinggas" || user.item.map(catalog.resolve) == "abilityshield"
}

// Seeds check the field, including for Flying types and Levitate users.
func terrainSeedStat(item: String?, terrain: String) -> Stat? {
    switch (item, terrain) {
    case ("electricseed", "Electric"), ("grassyseed", "Grassy"): .def
    case ("mistyseed", "Misty"), ("psychicseed", "Psychic"): .spd
    default: nil
    }
}
