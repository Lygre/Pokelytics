extension MatchupEvaluator {
    func answers(_ rule: MatchupRule, _ sets: [PokemonSet]) -> CheckEvidence {
        .review("Choose a supported answer standard.")
    }
    func combat(_ rule: MatchupRule, _ set: PokemonSet, _ sets: [PokemonSet]) -> CheckEvidence {
        .review("Damage calculation unavailable.")
    }
}
