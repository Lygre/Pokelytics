import Foundation
import PokelyticsCore

protocol PlannerLanguageClient: Sendable {
    var status: String { get }
    func interpret(_ text: String, in snapshot: CopilotContext, tools: CopilotTools) async throws -> CopilotReply
}

enum CopilotFailure: Error {
    case unavailable, locale, disabled, preparing, context, declined, interrupted, timedOut, invalid

    var message: String {
        switch self {
        case .unavailable: "On-device generation isn’t available here."
        case .locale: "The on-device model doesn’t support this language."
        case .disabled: "Apple Intelligence is turned off."
        case .preparing: "The on-device model is still downloading or getting ready."
        case .context: "Please use a short request without pasting a team."
        case .declined: "The on-device model declined this request."
        case .interrupted: "On-device generation was interrupted. Try again."
        case .timedOut: "The on-device request timed out."
        case .invalid: "The proposed action couldn’t be verified against this draft."
        }
    }

    var fallback: CopilotProposal {
        .init(message: message + " Choose goals manually, use Compare or try Help me choose.")
    }
}

/// Untrusted structured output. Neither the fake nor the system adapter gets
/// to supply an app command or any player-facing prose.
struct CopilotReply: Sendable {
    struct Edit: Sendable, Hashable {
        let kind: String
        var term = ""
        var value = 0

        func validated(for input: CopilotInput, in snapshot: CopilotContext) throws -> GoalPatch.Change {
            let identifier = Catalog.canonicalID(term)
            let mentioned = !identifier.isEmpty && input.containsID(identifier)
            guard term.count <= 40, (0...999).contains(value) else { throw CopilotFailure.invalid }
            switch kind {
            case "move", "dropMove":
                guard let move = snapshot.catalog.moves[identifier], move.eligible,
                      mentioned || (identifier == "stealthrock" && input.has("rocks"))
                        || (identifier == "rapidspin" && input.has("spin")) else { throw CopilotFailure.invalid }
                return .move(identifier, remove: kind == "dropMove")
            case "role", "dropRole":
                guard let role = UtilityRole.allCases.first(where: { Catalog.canonicalID($0.rawValue) == identifier }),
                      input.has(role.label.lowercased())
                        || (role == .hazardRemoval && input.has("removal", "hazards", "hazard", "spinner", "defogger"))
                        || (role == .teamStatusRemoval && input.has("cleric", "status cure"))
                        || (role == .hazards && input.has("hazards", "hazard setter"))
                        || (role == .phasing && input.has("force switches", "phazer")) else { throw CopilotFailure.invalid }
                return .role(role, remove: kind == "dropRole")
            case "teammate", "fifth", "sixth":
                guard input.namedSpecies(in: snapshot.catalog).contains(identifier) else { throw CopilotFailure.invalid }
                if kind == "teammate" { return .teammate(identifier, remove: false) }
                guard input.has(kind, kind == "fifth" ? "5th" : "6th") else { throw CopilotFailure.invalid }
                return .slot(identifier, fifth: kind == "fifth")
            case "cap":
                guard let type = PokeType(rawValue: identifier), mentioned, value <= 6,
                      input.words.contains(where: { input.number($0) == value }) else { throw CopilotFailure.invalid }
                return .weakness(type, value)
            case "split", "share":
                guard input.has("different", "separate", "split", "shared", "same", "together", "apart") else {
                    throw CopilotFailure.invalid
                }
                return .split(kind == "split")
            default:
                throw CopilotFailure.invalid
            }
        }
    }

    let snapshotID: UUID
    let action: String
    var side = ""
    var edits: [Edit] = []

    func validated(for input: CopilotInput, in snapshot: CopilotContext) throws -> CopilotProposal {
        guard snapshotID == snapshot.id, edits.count <= 6, Set(edits).count == edits.count,
              (action == "goals") == !edits.isEmpty else { throw CopilotFailure.invalid }
        if case .clarify = input.intent(in: snapshot) { throw CopilotFailure.invalid }
        if ["explain", "preview", "highlight"].contains(action) {
            guard snapshot.card(side) != nil, side == input.side else { throw CopilotFailure.invalid }
        } else if !side.isEmpty { throw CopilotFailure.invalid }

        let intent: CopilotIntent
        switch action {
        case "goals":
            guard !input.has("prefer", "preference", "ideally", "would like to avoid") else { throw CopilotFailure.invalid }
            if edits.contains(where: { $0.kind.hasPrefix("drop") }) && !input.has("remove", "drop", "clear", "discard") {
                throw CopilotFailure.invalid
            }
            intent = .goals(try edits.map { try $0.validated(for: input, in: snapshot) })
        case "compare": intent = .compare
        case "explain": intent = .explain(side)
        case "preview": intent = .preview(side)
        case "highlight": intent = .highlight(side)
        case "copies":
            guard input.has("save", "copies", "duplicate", "copy") && input.has("both", "two") else { throw CopilotFailure.invalid }
            intent = .copies
        case "ask":
            guard input.has("ask", "question", "choose", "decide", "quiz", "help") else { throw CopilotFailure.invalid }
            intent = .ask
        case "clarify": intent = .clarify(.unsupported)
        default: throw CopilotFailure.invalid
        }
        return CopilotRules.resolve(intent, input: input, in: snapshot)
    }
}

/// One actor per turn serializes concurrent tool calls. All search reads use
/// only the already-reviewed cache. No tool can launch or nest a solver.
actor CopilotTools {
    enum Read: Hashable {
        case draft, report
        case lookup(String, String)
        case compare(String, String)
    }

    let snapshot: CopilotContext
    private(set) var calls = Set<Read>()

    init(snapshot: CopilotContext) { self.snapshot = snapshot }

    func read(_ request: Read) throws -> String {
        try Task.checkCancellation()
        let key: Read
        switch request {
        case .compare(let a, let b): key = .compare(min(a, b), max(a, b))
        case .lookup(let kind, let term):
            guard (1...40).contains(term.count) else { throw CopilotFailure.invalid }
            key = .lookup(kind, Catalog.canonicalID(term))
        default: key = request
        }
        guard calls.count < 4, calls.insert(key).inserted else { throw CopilotFailure.invalid }
        let catalog = snapshot.catalog
        switch key {
        case .draft:
            let goals = snapshot.goals
            let moves = goals.completion.moves.compactMap { catalog.moves[$0]?.name }
            let roles = goals.completion.requiredRoles.map(\.label).sorted()
            let caps = goals.weaknessCaps.map { "\($0.key.rawValue) ≤ \($0.value)" }.sorted()
            let fast = goals.fastSpecial.map { "\($0.count) special Speed \($0.inclusive ? "≥" : ">") \($0.threshold)" }
            let species = goals.requiredSpecies.compactMap { catalog.species[$0]?.name }.sorted()
            let builds = catalog.sets.filter { goals.requiredBuilds.contains($0.id) }.map(\.id)
            let facts = moves + roles + caps + species + builds + [fast].compactMap { $0 }
            return "\(snapshot.species.count) slots filled, protected slots \(snapshot.protectedSlots). " +
                "\(snapshot.evidence?.label ?? "Unverified"). Goals \(facts.joined(separator: ", ")). " +
                "Separate providers \(goals.completion.differentProviders). No battle predictions."
        case .report:
            guard let total = snapshot.eligibleCount else { return "No reviewed report. Ask the player to search." }
            let visible = ["A", "B", "C"].filter { snapshot.card($0) != nil }
            return "\(total) eligible. Visible aliases \(visible). Preference question \(snapshot.question)."
        case .compare(let a, let b):
            guard a != b, let first = snapshot.card(a), let second = snapshot.card(b) else {
                throw CopilotFailure.invalid
            }
            let values = PlanAxis.allCases.compactMap { axis -> String? in
                guard let left = first.metrics[axis], let right = second.metrics[axis] else { return nil }
                return "\(axis.rawValue) \(a)=\(left) \(b)=\(right)"
            }
            return "Maximize these signed measures. Coverage uses quarter-points. " + values.joined(separator: ", ")
        case .lookup(let kind, let term):
            guard !term.isEmpty else { throw CopilotFailure.invalid }
            switch kind {
            case "move":
                guard let move = catalog.moves[term], move.eligible else { return "No eligible move." }
                return move.name
            case "species":
                let records = catalog.species.values.filter { $0.isRegularChoice && $0.id.hasPrefix(term) }.sorted { $0.id < $1.id }
                return records.isEmpty ? "No eligible species." : records.prefix(3).map(\.name).joined(separator: ", ")
            case "role":
                return UtilityRole.allCases.first(where: { Catalog.canonicalID($0.label) == term })?.label ?? "Unknown role."
            default: throw CopilotFailure.invalid
            }
        }
    }
}
