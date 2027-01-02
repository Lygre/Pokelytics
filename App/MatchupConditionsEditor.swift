import PokelyticsCore
import SwiftUI

func positiveNumber(_ value: Binding<Int?>) -> Binding<String> {
    Binding(get: { value.wrappedValue.map(String.init) ?? "" },
            set: { value.wrappedValue = $0.isEmpty ? nil : (Int($0) ?? 0) })
}

extension MatchupConditions {
    var inputIssue: String? {
        if [own.hp, opponent.hp].compactMap({ $0 }).contains(where: { $0 < 1 }) {
            return "Enter positive HP or leave it blank for full health."
        }
        return nil
    }

    var summary: String {
        var parts: [String] = []
        if !usesSpeedAbilities { parts.append("Abilities off") }
        if !own.effects.isEmpty { parts.append("Your side · " + own.effects) }
        if !opponent.effects.isEmpty { parts.append("Opponent · " + opponent.effects) }
        if weather != .clear { parts.append(weather.rawValue.capitalized) }
        if !terrain.isEmpty { parts.append(terrain + " Terrain") }
        if trickRoom { parts.append("Trick Room") }
        if let hits { parts.append("Opposing hits · \(hits)") }
        if let outgoingHits { parts.append("Your hits · \(outgoingHits)") }
        return parts.joined(separator: "\n")
    }
}

struct MatchupConditionsEditor: View {
    @Binding var conditions: MatchupConditions
    let mode: MatchupKind
    var manual = false

    var body: some View {
        Section {
            MatchupSideEditor(side: $conditions.own, title: "Your side", speedOnly: mode == .speed,
                              allowTera: mode != .endgame && mode != .answers)
            if !manual {
                MatchupSideEditor(side: $conditions.opponent, title: "Opponent", speedOnly: mode == .speed,
                                  allowTera: true)
            }
            DisclosureGroup("Field") {
                if mode == .speed { Toggle("With abilities", isOn: $conditions.usesSpeedAbilities) }
                Picker("Weather", selection: $conditions.weather) {
                    ForEach(SpeedWeather.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                Picker("Terrain", selection: $conditions.terrain) {
                    Text("None").tag("")
                    ForEach(["Electric", "Grassy", "Misty", "Psychic"], id: \.self) { Text($0).tag($0) }
                }
                if mode != .survival { Toggle("Trick Room", isOn: $conditions.trickRoom) }
            }
            if mode != .speed {
                DisclosureGroup("Multi-hit moves") {
                    if mode != .endgame { hitPicker("Opposing hits", $conditions.hits) }
                    if mode != .survival { hitPicker("Your hits", $conditions.outgoingHits) }
                    Text("Choose a hit count for variable multi-hit attacks. Single-hit moves and moves with a fixed count use their own number of hits.").font(.footnote)
                }
            }
            if conditions != MatchupConditions() {
                Button("Reset conditions") { conditions = MatchupConditions() }
            }
        } header: {
            Text("Battle conditions")
        } footer: {
            if mode == .speed {
                if conditions.usesSpeedAbilities {
                    Text("Enter stages before Tera. Weather and terrain apply to both sides. Sun, Electric Terrain and Booster Energy activate matching abilities automatically. Use the Speed trigger for an already active boost.")
                } else {
                    Text("Abilities are off for both sides. Turn them on under Field to include their Speed effects.")
                }
            } else {
                Text("Each check assumes the attack hits without a critical hit. Use the highest roll for survival and the lowest for a knockout. Set boosts that have already happened.")
            }
        }
    }

    private func hitPicker(_ title: String, _ hits: Binding<Int?>) -> some View {
        Picker(title, selection: hits) {
            Text("Unspecified").tag(nil as Int?)
            ForEach(1...10, id: \.self) { Text("\($0)").tag(Optional($0)) }
        }
    }
}

private extension MatchupSide {
    var effects: String {
        var parts: [String] = []
        if let hp { parts.append("\(hp) HP") }
        for stat in Stat.allCases where stat != .hp && boosts[stat] != 0 {
            parts.append("\(boosts[stat].formatted(.number.sign(strategy: .always()))) \(stat.rawValue.uppercased())")
        }
        if tera { parts.append("Tera") }
        if tailwind { parts.append("Tailwind") }
        if speedBoost { parts.append("Speed trigger") }
        if paralyzed { parts.append("Paralyzed") }
        if !status.isEmpty { parts.append(status.uppercased()) }
        if reflect { parts.append("Reflect") }
        if lightScreen { parts.append("Light Screen") }
        if alliesFainted > 0 { parts.append("\(alliesFainted) fainted") }
        return parts.joined(separator: " · ")
    }
}

private struct MatchupSideEditor: View {
    @Binding var side: MatchupSide
    let title: String
    let speedOnly: Bool
    let allowTera: Bool

    var body: some View {
        DisclosureGroup {
            if !speedOnly {
                LabeledContent("Current HP") {
                    TextField("Full HP", text: positiveNumber($side.hp)).numberPadInput()
                        .multilineTextAlignment(.trailing)
                }
            }
            // Protosynthesis and Quark Drive compare all five boosted stats.
            stage(.atk, "Attack")
            stage(.def, "Defense")
            stage(.spa, "Sp. Attack")
            stage(.spd, "Sp. Defense")
            stage(.spe, "Speed")
            status
            if allowTera { Toggle("Use set’s Tera type", isOn: $side.tera) }
            Toggle("Tailwind", isOn: $side.tailwind)
            Toggle("Speed trigger active", isOn: $side.speedBoost)
            if !speedOnly {
                Toggle("Reflect", isOn: $side.reflect)
                Toggle("Light Screen", isOn: $side.lightScreen)
                Stepper("Fainted allies · \(side.alliesFainted)", value: $side.alliesFainted, in: 0...5)
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                if !side.effects.isEmpty { Text(side.effects).font(.footnote).foregroundStyle(.secondary) }
            }
        }
    }

    private func stage(_ stat: Stat, _ label: String) -> some View {
        let stage = Binding(get: { side.boosts[stat] }, set: { side.boosts[stat] = $0 })
        return Stepper("\(label) stage · \(stage.wrappedValue)", value: stage, in: -6...6)
            .accessibilityIdentifier("matchup-stage-" + stat.rawValue)
    }

    private var status: some View {
        Picker("Status", selection: Binding(get: { side.paralyzed ? "par" : side.status }, set: { code in
            side.paralyzed = code == "par"
            side.status = side.paralyzed ? "" : code
        })) {
            Text("None").tag("")
            Text("Paralysis").tag("par")
            Text("Burn").tag("brn")
            Text("Poison").tag("psn")
            Text("Bad poison").tag("tox")
            Text("Sleep").tag("slp")
            Text("Freeze").tag("frz")
        }
        .accessibilityIdentifier("matchup-status")
    }
}
