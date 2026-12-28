import Foundation
import Observation

/// A new prompt cancels the previous turn. The independent timeout task is
/// intentional. A task group would wait for an uncooperative model to exit.
@MainActor @Observable
final class CopilotSession {
    private let client: any PlannerLanguageClient
    private let timeout: Duration
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var active: UUID?
    private(set) var busy = false
    var status: String { client.status }

    init(client: (any PlannerLanguageClient)? = nil, timeout: Duration = .seconds(8)) {
        self.timeout = timeout
        self.client = client ?? Self.systemClient()
    }

    private static func systemClient() -> any PlannerLanguageClient {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-offlineCopilot") { return ManualPlannerClient() }
        if ProcessInfo.processInfo.arguments.contains("-fakeCopilot") {
            return ScriptedPlannerClient { text, snapshot, tools in
                let input = CopilotInput(text)
                _ = try await tools.read(.draft)
                if input.has("stealth rock", "rocks") && input.has("rapid spin", "spin") {
                    var edits = [CopilotReply.Edit(kind: "move", term: "Stealth Rock"),
                                 .init(kind: "move", term: "Rapid Spin")]
                    if input.has("different", "split", "separate") { edits.append(.init(kind: "split")) }
                    return .init(snapshotID: snapshot.id, action: "goals", edits: edits)
                }
                throw CopilotFailure.unavailable
            }
        }
        #endif
        #if compiler(>=6.2) && canImport(FoundationModels) && !POKELYTICS_NO_FOUNDATION_MODELS
        if #available(iOS 26.0, macOS 26.0, *) { return DevicePlannerClient() }
        #endif
        return ManualPlannerClient()
    }

    func submit(_ text: String, in snapshot: CopilotContext,
                completion: @escaping @MainActor (CopilotProposal) -> Void) {
        cancel()
        let token = UUID()
        active = token
        busy = true
        deadline = Task { [weak self, timeout] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard let self, active == token else { return }
            cancel()
            var result = CopilotRules.interpret(text, in: snapshot)
            result.message = CopilotFailure.timedOut.message + " " + result.message
            completion(result)
        }
        work = Task { [weak self, client] in
            let result = await Self.propose(text, in: snapshot, client: client)
            guard !Task.isCancelled, let self, active == token else { return }
            deadline?.cancel()
            deadline = nil
            work = nil
            active = nil
            busy = false
            completion(result)
        }
    }

    func cancel() {
        active = nil
        work?.cancel()
        work = nil
        deadline?.cancel()
        deadline = nil
        busy = false
    }

    nonisolated static func propose(_ text: String, in snapshot: CopilotContext,
                                    client: any PlannerLanguageClient) async -> CopilotProposal {
        guard (1...480).contains(text.utf8.count), !text.contains("@"),
              !text.contains(where: \.isNewline) else { return CopilotFailure.context.fallback }
        let input = CopilotInput(text)
        let parsed = input.intent(in: snapshot)
        // Explicit ambiguities, negation and safety boundaries are decided
        // locally even when the language model is available.
        if case .clarify(let reason) = parsed { return .init(message: reason.message) }
        do {
            try Task.checkCancellation()
            let reply = try await client.interpret(text, in: snapshot, tools: CopilotTools(snapshot: snapshot))
            try Task.checkCancellation()
            guard reply.snapshotID == snapshot.id else { return CopilotFailure.invalid.fallback }
            let proposal = try reply.validated(for: input, in: snapshot)
            if let parsed {
                // A generated summary cannot drop clauses from an understood
                // command, hide a clarification or reverse displayed sides.
                let local = CopilotRules.resolve(parsed, input: input, in: snapshot)
                guard local.command != nil, local.command == proposal.command else { return local }
                if case .goals(let changes) = parsed {
                    for change in changes {
                        switch change {
                        case .clarifySpeed, .clarifyOffense: return local
                        default: continue
                        }
                    }
                }
            }
            return proposal
        } catch {
            if let parsed { return CopilotRules.resolve(parsed, input: input, in: snapshot) }
            return ((error as? CopilotFailure) ?? .interrupted).fallback
        }
    }
}

struct ManualPlannerClient: PlannerLanguageClient {
    var status: String { CopilotFailure.unavailable.message + " Short commands and controls work offline." }
    func interpret(_ text: String, in snapshot: CopilotContext, tools: CopilotTools) async throws -> CopilotReply {
        throw CopilotFailure.unavailable
    }
}

#if DEBUG
struct ScriptedPlannerClient: PlannerLanguageClient {
    var status: String { "Scripted adapter for testing" }
    let script: @Sendable (String, CopilotContext, CopilotTools) async throws -> CopilotReply

    func interpret(_ text: String, in snapshot: CopilotContext, tools: CopilotTools) async throws -> CopilotReply {
        try await script(text, snapshot, tools)
    }
}
#endif
