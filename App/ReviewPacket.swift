import Foundation
import PokelyticsCore

/// This is the entire inference boundary. In particular it cannot encode a
/// planner, team, build, preference event, transcript, tool or action.
struct ReviewPacket: Codable, Sendable, Equatable {
    enum Kind: String, Codable, Sendable { case compare, explainCap }
    struct Scope: Codable, Sendable, Equatable {
        let evidence: String
        let bounded: Bool
        let conditions: String
    }
    struct Search: Codable, Sendable, Equatable {
        let type: PokeType
        let previousLimit: Int?
        let limit, previousEligible, currentEligible, removedPairs: Int
        let previousEfficient, currentEfficient, retainedEfficient, removedEfficient, newlyEfficient: Int
    }
    let schema: Int
    let kind: Kind
    let question: String
    let baseline: String
    let plans: [String]
    let scope: Scope
    let search: Search?
    let facts: [ReviewFact]

    func serialized() throws -> String {
        try ReviewPrivacy.check(question, names: [])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        guard data.count <= 12 * 1024, facts.count <= 36 else { throw ReviewIssue.narrow }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Shared columns bind every value to one alias. For cap proofs H is always
/// historical, N is current. A metric's unit and direction are never inferred
/// from prompt text. Only canonical move, role and type IDs are possible terms.
struct ReviewFact: Codable, Sendable, Equatable, Identifiable {
    enum Metric: String, Codable, Sendable {
        case risk, coverageQuarterPoints, roleDepth, speed2, pinnedProviders
        case weaknesses, moveProviders, roleProviders
        var axis: PlanAxis? {
            switch self {
            case .risk: .defense
            case .coverageQuarterPoints: .coverage
            case .roleDepth: .roles
            case .speed2: .speed
            case .pinnedProviders: .threats
            default: nil
            }
        }
        init(_ axis: PlanAxis) {
            switch axis {
            case .defense: self = .risk
            case .coverage: self = .coverageQuarterPoints
            case .roles: self = .roleDepth
            case .speed: self = .speed2
            case .threats: self = .pinnedProviders
            }
        }
        var lower: Bool { self == .risk || self == .weaknesses }
    }
    let id: String
    let metric: Metric
    let term: String?
    let values: [String: Int]
    let lowerIsBetter: Bool
    let example, historical: String?

    init(_ number: Int, _ metric: Metric, term: String? = nil, values: [String: Int],
         example: String? = nil, historical: String? = nil) {
        id = "f\(number)"
        self.metric = metric
        self.term = term
        self.values = values
        lowerIsBetter = metric.lower
        self.example = example
        self.historical = historical
    }

    var key: String { term ?? metric.rawValue }
    func improvement(_ focus: String, over baseline: String) -> Int? {
        guard let f = values[focus], let b = values[baseline] else { return nil }
        return lowerIsBetter ? b - f : f - b
    }
    func formatted(_ value: Int) -> String {
        metric.axis?.formatted(metric == .risk ? -value : value) ?? String(value)
    }
}

enum ReviewSelection: Equatable, Sendable {
    case compare(focus: String, baseline: String, support: [String], cost: [String])
    case explainCap(String)
    case clarify(String)
    case unsupported
}

enum ReviewReadiness: Equatable, Sendable {
    case ready, approaching, exhausted(Date?, Bool)
}

protocol StrategyReviewClient: Sendable {
    func preflight() async throws -> ReviewReadiness
    func review(_ packet: ReviewPacket) async throws -> ReviewSelection
    func showLimitSuggestion() async
}

extension StrategyReviewClient {
    func preflight() async throws -> ReviewReadiness { .ready }
    func showLimitSuggestion() async {}
}

enum ReviewFailure: Error, Equatable {
    case unavailable, ineligible, notReady, locale, offline, service, rateLimited, timeout, refusal
    case guardrail, overflow, invalid, quota(Date?, Bool), approaching
    var message: String {
        switch self {
        case .unavailable: "This model isn’t available here. You can still compare locally."
        case .ineligible: "This device isn’t eligible for this model."
        case .notReady: "Apple Intelligence isn’t ready. Check Settings or try again later."
        case .locale: "The model doesn’t support the current language or region."
        case .offline: "You’re offline. The comparison and evidence are still available."
        case .service: "The service is unavailable. Preview again to retry."
        case .rateLimited: "Too many requests. Wait before trying again."
        case .timeout: "The review timed out. A late answer won’t appear."
        case .refusal, .guardrail: "The model declined this request. Inspect the local evidence or edit the question."
        case .overflow: "This request exceeds the model’s context. Try fewer conditions."
        case .invalid: "The answer didn’t match the verified evidence. Inspect the plans or edit your question."
        case .quota(let date, _): "Daily limit reached." + (date.map { " Resets \($0.formatted())." } ?? "")
        case .approaching: "You’re approaching the daily limit."
        }
    }
}

enum ReviewIssue: Error, Equatable {
    case question, nickname, baseline, reference, missing, narrow, unsupported, stale
    var message: String {
        switch self {
        case .question: "Enter one line of 1–480 UTF-8 bytes. Remove links, handles, contact details, control characters and pasted sets."
        case .nickname: "Remove the detected nickname before continuing."
        case .baseline: "Choose the reference plan for gains and losses. Make sure it matches the question."
        case .reference: "Specify a plan letter, exact move, measure or limit. First is A and second is B."
        case .missing: "The measured facts don’t verify every condition. Inspect evidence or narrow your question."
        case .narrow: "Ask about fewer conditions so a single review can cover them all."
        case .unsupported: "Ask about measured trade-offs. Reviews can’t predict battles, infer preferences, verify Showdown legality or change plans."
        case .stale: "This review expired. Reopen it from the current results."
        }
    }
}

enum ReviewPrivacy {
    static func removingNicknames(_ text: String, names: [String]) -> String {
        names.filter { !$0.isEmpty }.sorted { $0.count > $1.count }.reduce(text) { result, name in
            let literal = NSRegularExpression.escapedPattern(for: name)
            return result.replacingOccurrences(of: "(?i)(?<![\\p{L}\\p{N}])" + literal + "(?![\\p{L}\\p{N}])",
                                               with: "", options: .regularExpression)
        }
    }

    static func check(_ text: String, names: [String]) throws {
        guard (1...480).contains(text.utf8.count), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.union(.newlines).contains($0) })
        else { throw ReviewIssue.question }
        let normalized = text.precomposedStringWithCompatibilityMapping
        let forbidden = [
            #"[@#|]|//|(?i:\b(?:www\.|mailto:|tel:|https?:|ftp:|[a-z]+/u/|u/|discord:|username\b|handle\b|user\s+name\b|gamertag\b))"#,
            #"(?i)\b(?:[\p{L}\d-]+\.)+[\p{L}]{2,}\b|\b(?:\d{1,3}\.){3}\d{1,3}\b"#,
            #"(?i)\b\d+\s+(?:\w+\s+){1,5}(?:street|st|road|rd|avenue|ave|lane|ln|drive|dr|way|blvd|boulevard|ct|court|place|pl|parkway|pkwy|highway|hwy|terrace|ter|circle|cir|trail|trl|square|sq)\b|\bP\.?\s*O\.?\s+box\b|(?:\d[\s.()\-]*){7}"#,
            #"(?i)===|\b(ability|evs|ivs|tera type|level|shiny|happiness|nature|moves)\s*:|\bnature\b|^\s*-\s+"#
        ]
        guard !forbidden.contains(where: { normalized.range(of: $0, options: .regularExpression) != nil }) else {
            throw ReviewIssue.question
        }
        guard removingNicknames(normalized, names: names.map(\.precomposedStringWithCompatibilityMapping)) == normalized
        else { throw ReviewIssue.nickname }
    }
}
