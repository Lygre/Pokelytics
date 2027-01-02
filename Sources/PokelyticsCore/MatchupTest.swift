import Foundation

public enum MatchupKind: String, Codable, CaseIterable, Sendable {
    case speed, resilience, answers, survival, endgame

    public var label: String {
        switch self {
        case .speed: "Speed"
        case .resilience: "Role resilience"
        case .answers: "Independent answers"
        case .survival: "Damage survival"
        case .endgame: "No-Tera endgame"
        }
    }
}

public enum AnswerStandard: String, Codable, CaseIterable, Sendable {
    case coverage, fasterKO, surviveKO
    public var label: String {
        switch self {
        case .coverage: "Super-effective coverage"
        case .fasterKO: "Move first and KO"
        case .surviveKO: "Survive and KO in reply"
        }
    }
}

public struct MatchupSide: Hashable, Codable, Sendable {
    /// nil follows the current maximum, even when training changes.
    public var hp: Int?
    public var boosts: Stats = .zero
    public var tailwind = false
    public var paralyzed = false
    public var speedBoost = false
    public var tera = false
    public var reflect = false
    public var lightScreen = false
    public var status = ""
    public var alliesFainted = 0

    var hasValidStatus: Bool {
        paralyzed ? status.isEmpty : ["", "brn", "psn", "tox", "slp", "frz"].contains(status)
    }

    public init() {}
}

public struct MatchupConditions: Hashable, Codable, Sendable {
    public var own = MatchupSide()
    public var opponent = MatchupSide()
    public var weather: SpeedWeather = .clear
    public var terrain = ""
    public var trickRoom = false
    public var hits: Int?
    public var outgoingHits: Int?
    // Old Speed tests always included abilities. Keep their encoded
    // representation unchanged unless the preview explicitly disables them.
    private var speedAbilities: Bool?
    public var usesSpeedAbilities: Bool {
        get { speedAbilities ?? true }
        set { speedAbilities = newValue ? nil : false }
    }
    public init() {}

    /// Speed previews use separate weather per row. A saved matchup has one field.
    public static func speedPreview(own: SpeedModifiers, opponent: SpeedModifiers?,
                                    trickRoom: Bool, withAbilities: Bool = true) -> Self? {
        if let opponent, own.weather != opponent.weather { return nil }
        func side(_ value: SpeedModifiers) -> MatchupSide {
            var result = MatchupSide()
            result.boosts.spe = value.stage
            result.paralyzed = value.paralyzed
            result.tailwind = value.tailwind
            result.speedBoost = value.speedBoost
            return result
        }
        var result = Self()
        result.own = side(own)
        if let opponent { result.opponent = side(opponent) }
        result.weather = own.weather
        result.trickRoom = trickRoom
        result.usesSpeedAbilities = withAbilities
        return result
    }
}

/// Each finish is an independent position with the same closer. No HP or
/// other turn state is carried between different opponents.
public struct MatchupFinish: Hashable, Codable, Sendable {
    public var target: ThreatTarget
    public var move: String
    public var incomingMove: String
    public var conditions: MatchupConditions

    public init(target: ThreatTarget, move: String, incomingMove: String, conditions: MatchupConditions = .init()) {
        self.target = target
        self.move = move
        self.incomingMove = incomingMove
        self.conditions = conditions
    }
}

public struct MatchupRule: Hashable, Codable, Sendable {
    public var kind: MatchupKind
    /// Canonical starting form, never a roster position or a nickname.
    public var subject = ""
    public var target: ThreatTarget?
    public var benchmark: Int?
    public var role: TeamRole = .hazardRemoval
    public var standard: AnswerStandard = .coverage
    public var count = 2
    public var conditions = MatchupConditions()
    public var incomingMove = ""
    public var requiredMoves: [String] = []
    public var support: [TeamRole] = []
    public var finishes: [MatchupFinish] = []

    public init(kind: MatchupKind) { self.kind = kind }
}

public struct MatchupTest: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var name: String
    public var note: String
    public var rule: MatchupRule

    public init(id: UUID = UUID(), name: String, note: String = "", rule: MatchupRule) {
        self.id = id
        self.name = name
        self.note = note
        self.rule = rule
    }

    public func independentCopy() -> Self { Self(name: name, note: note, rule: rule) }
}

public struct MatchupSuite: Identifiable, Hashable, Codable, Sendable {
    public var id: UUID
    public var name: String
    public var tests: [MatchupTest]

    public init(id: UUID = UUID(), name: String, tests: [MatchupTest] = []) {
        self.id = id
        self.name = name
        self.tests = tests
    }

    public func independentCopy() -> Self {
        Self(name: name, tests: tests.map { $0.independentCopy() })
    }
}

public enum MatchupStatus: String, Hashable, Sendable {
    case pass = "Passing", fail = "Failing", review = "Needs review"
    public var label: String { rawValue }
}

public struct MatchupResult: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let status: MatchupStatus
    public let details: [String]
    init(_ test: MatchupTest, _ status: MatchupStatus, _ details: [String]) {
        self.id = test.id
        self.name = test.name
        self.status = status
        self.details = details
    }
}
