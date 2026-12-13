import Foundation

public enum AnalysisIntent: Hashable, Sendable {
    case attackers(ThreatTarget), resistance(PokeType), weakness(PokeType), role(TeamRole), speed(Int)
}

public enum TeamRole: String, CaseIterable, Codable, Sendable {
    case hazards, hazardRemoval, phasing, screens, teamStatusRemoval
    case pivot, priority, speedControl, itemRemoval, recovery, teamHealing, status
    case setup, disruption, terrainRemoval, weather, terrain, courtChange

    public var label: String {
        switch self {
        case .hazards: "Entry hazards"
        case .hazardRemoval: "Hazard removal"
        case .phasing: "Phasing"
        case .screens: "Screens"
        case .teamStatusRemoval: "Team status removal"
        case .pivot: "Switching moves"
        case .priority: "Priority attacks"
        case .speedControl: "Speed control"
        case .itemRemoval: "Item removal"
        case .recovery: "Personal recovery"
        case .teamHealing: "Team healing"
        case .status: "Status spreading"
        case .setup: "Offensive setup"
        case .disruption: "Disruption"
        case .terrainRemoval: "Terrain removal"
        case .weather: "Weather setting"
        case .terrain: "Terrain setting"
        case .courtChange: "Side condition swap"
        }
    }
}

public enum TeraKind: Hashable, Codable, Sendable {
    case ordinary(PokeType), stellar

    public var label: String {
        switch self {
        case .ordinary(let type): type.rawValue.capitalized
        case .stellar: "Stellar"
        }
    }
}

public struct TeraChoice: Hashable, Codable, Sendable {
    public let memberID: UUID
    public let type: TeraKind
    public init(memberID: UUID, type: TeraKind) {
        self.memberID = memberID
        self.type = type
    }
}

public enum SpeedWeather: String, CaseIterable, Codable, Sendable {
    case clear, rain, sun, sand, snow
}

public struct SpeedModifiers: Hashable, Codable, Sendable {
    public var stage: Int
    public var paralyzed, tailwind, speedBoost: Bool
    public var weather: SpeedWeather

    public init(stage: Int = 0, paralyzed: Bool = false, tailwind: Bool = false,
                weather: SpeedWeather = .clear, speedBoost: Bool = false) {
        self.stage = stage
        self.paralyzed = paralyzed
        self.tailwind = tailwind
        self.weather = weather
        self.speedBoost = speedBoost
    }
}

/// Never persist a scenario in a roster. Opposing overrides belong to exactly one selected target.
public struct AnalysisScenario: Hashable, Codable, Sendable {
    public static let base = AnalysisScenario()
    public let withAbilities: Bool
    public let tera: TeraChoice?
    public let opposingTera: TeraKind?
    public let speed: [UUID: SpeedModifiers]
    public let trickRoom: Bool
    public let opponent: ThreatTarget?
    public let opponentSpeed: SpeedModifiers

    public init(withAbilities: Bool = true, tera: TeraChoice? = nil, opposingTera: TeraKind? = nil,
                speed: [UUID: SpeedModifiers] = [:], trickRoom: Bool = false,
                opponent: ThreatTarget? = nil, opponentSpeed: SpeedModifiers = .init()) {
        self.withAbilities = withAbilities
        self.tera = tera
        self.opposingTera = opposingTera
        self.speed = speed
        self.trickRoom = trickRoom
        self.opponent = opponent
        self.opponentSpeed = opponentSpeed
    }
}

public struct AnalysisContext: Hashable, Codable, Sendable {
    public static let version = "gen9ou-context-1"
    public let scenario: AnalysisScenario
    public let targets: [ThreatTarget]
    public let benchmark: Int?

    public init(scenario: AnalysisScenario = .base, targets: [ThreatTarget] = [], benchmark: Int? = nil) {
        self.scenario = scenario
        var seen = Set<ThreatTarget>()
        self.targets = Array(targets.lazy.filter { seen.insert($0).inserted }.prefix(6))
        self.benchmark = benchmark
    }
}
