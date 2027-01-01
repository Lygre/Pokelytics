import PokelyticsCore
import SwiftUI

/// Keep a single owner above size changes, including when the comparison
/// itself is already presented in a sheet.
struct ReviewPresentation: ViewModifier {
    let model: AdaptivePlanner
    let fromComparison: Bool

    private var item: Binding<StrategyReviewSession?> {
        Binding(get: {
            guard (model.sheet?.id == "compare") == fromComparison else { return nil }
            return model.review
        }, set: { value in
            if value == nil, (model.sheet?.id == "compare") == fromComparison { model.closeReview() }
        })
    }

    func body(content: Content) -> some View {
        #if os(macOS)
        content.plannerSheet(item: item, wide: true) { StrategyReviewView(model: model, session: $0) }
        #else
        if UIDevice.current.userInterfaceIdiom == .pad {
            content.fullScreenCover(item: item) { StrategyReviewView(model: model, session: $0) }
        } else {
            content.sheet(item: item) { StrategyReviewView(model: model, session: $0) }
        }
        #endif
    }
}

struct StrategyReviewView: View {
    let model: AdaptivePlanner
    let session: StrategyReviewSession
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.scenePhase) private var scene
    @FocusState private var focused: Bool
    private var evidence: ReviewEvidence { session.evidence }
    private var cap: CapSearchDifference? { evidence.difference }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let wide = geometry.size.width >= 790 && !typeSize.isAccessibilitySize
                if session.current && geometry.size.width.isFinite && geometry.size.width > 0 {
                    #if os(macOS)
                    HSplitView {
                        if wide {
                            List { localComparison }
                                .frame(minWidth: 280, idealWidth: 390, maxWidth: 520)
                        }
                        reviewPanel(wide: wide).frame(minWidth: 360)
                    }
                    #else
                    HStack(spacing: 0) {
                        if wide {
                            List { localComparison }.frame(width: min(470, geometry.size.width * 0.44))
                            Divider()
                        }
                        reviewPanel(wide: wide)
                    }
                    #endif
                }
            }
            .navigationTitle("Strategy Review")
            .inlineNavigationTitle()
            .toolbar {
                #if os(macOS)
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { close() }.accessibilityIdentifier("review-close")
                }
                #else
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { close() }.accessibilityIdentifier("review-close")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Hide keyboard") { focused = false }
                }
                #endif
            }
        }
        .onChange(of: session.current) { if !session.current { close() } }
        .onChange(of: scene) { if scene == .background { close() } }
        .privacySensitive()
    }

    private func reviewPanel(wide: Bool) -> some View {
        ScrollViewReader { reader in
            List {
                if let card = session.card {
                    ReviewAnswer(model: model, session: session, card: card)
                }
                if cap?.examples.isEmpty != true {
                    question
                    if let request = session.request { preview(request) }
                }
                if !wide { localComparison }
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: session.phase) {
                if session.phase == .complete { reader.scrollTo("answer", anchor: .top) }
                if session.phase == .preview { reader.scrollTo("preview", anchor: .top) }
            }
        }
    }

    private func close() {
        if model.review === session { model.closeReview() }
    }

    @ViewBuilder private var localComparison: some View {
        if let cap {
            Section("Compare searches") {
                Text(cap.summary).font(.headline).accessibilityIdentifier("review-cap-counts")
                LabeledContent("Eligible", value: "\(cap.previousEligible) → \(cap.currentEligible)")
                LabeledContent("Efficient", value: "\(cap.previousEfficient) → \(cap.currentEfficient)")
                LabeledContent("Still efficient", value: String(cap.retainedEfficient))
                Text(cap.type.rawValue.capitalized + " weaknesses · " + (cap.previousLimit.map(String.init) ?? "No cap") + " → at most \(cap.limit)")
            }
            ForEach(Array(cap.examples.prefix(2).indices), id: \.self) { index in
                Section("Example \(index + 1)") {
                    CapReviewProof(model: model, session: session, diff: cap, index: index)
                }
            }
        } else {
            ForEach(Array(evidence.rows.enumerated()), id: \.element.id) { index, row in
                let letter = evidence.aliases[index]
                Section("Plan \(letter)" + (letter == session.baseline ? " · Reference" : "")) {
                    PlanCard(model: model, row: row, detailed: true, selectable: false)
                    ReviewActions(model: model, session: session, row: row)
                }
            }
        }
        Section("Evidence scope") {
            if let pool = model.pool {
                Text(pool.readiness.displayEvidence.label)
                if pool.readiness.displayEvidence.isProvisional { Text(pool.readiness.displayEvidence.explanation) }
                if pool.bounds != nil { Text("Bounded search. These comparisons only cover the plans searched.") }
                if let limitation = pool.threatLimitation { Text(limitation) }
            }
            Text("Base types and default Speed. Lower risk is better. Coverage is shown in points. Local checks are separate from Showdown validation. No damage rolls, guaranteed turns or win predictions.")
            Button("Change goals") {
                guard session.current else { return }
                close()
                model.sheet = .goals
            }.accessibilityHint("Review changes, then run Search to get new results.")
        }.font(.footnote)
    }

    private var example: String {
        if cap != nil { return "Why do I have more trade-offs now? Show me one I would have missed." }
        if evidence.rows.count == 3, session.baseline == "B", model.axes.contains(.speed) {
            return "I like the second pair. Can I get the first pair’s Speed back, keep Heal Bell and still limit Ground weaknesses to two? What would I give up?"
        }
        let focus = session.baseline == "B" ? "A" : "B"
        return "Compare \(focus) on risk and Ground weaknesses. What would I give up?"
    }

    private var question: some View {
        Section {
            if cap == nil {
                Picker("Reference for gains and losses", selection: Binding(get: { session.baseline }, set: { session.reference($0) })) {
                    Text("Choose a plan").tag(nil as String?)
                    ForEach(evidence.aliases, id: \.self) { alias in Text("Plan " + alias).tag(Optional(alias)) }
                }
                if evidence.rows.count == 3 {
                    Button("Remove plan C") { session.third(nil) }
                } else if (model.pool?.rows.count ?? 0) > 2 {
                    NavigationLink("Add a third plan") {
                        PlanRows(model: model, rows: model.pool?.rows ?? [], title: "Choose plan C", choosingThird: session)
                    }
                }
            }
            TextField("Ask about this comparison", text: Binding(get: { session.question }, set: { session.edit($0) }), axis: .vertical)
                .lineLimit(1...6).focused($focused).autocorrectionDisabled().noAutocapitalization()
                .accessibilityIdentifier("review-question")
            Button { session.edit(example); focused = false } label: {
                Text("Try “" + example + "”").font(.footnote).multilineTextAlignment(.leading)
            }.accessibilityIdentifier("review-example")
            if session.sanitized != session.question {
                Button("Remove detected nicknames") { session.edit(session.sanitized) }
            }
            if let message = session.message {
                if !session.exhausted { Text(message).font(.callout) }
                if cap == nil {
                    NavigationLink("Inspect evidence") { ReviewInspection(model: model, session: session) }
                }
            }
            if case .exhausted(let date, let canShow) = session.limit {
                Text(ReviewFailure.quota(date, canShow).message)
                if canShow { Button("View Apple’s limit suggestion") { session.showSuggestion() } }
            } else if session.limit == .approaching {
                Label(ReviewFailure.approaching.message, systemImage: "exclamationmark.circle")
            }
            if session.phase == .editing || session.phase == .complete {
                Button("Preview question and facts") { focused = false; session.preview() }
                    .disabled(session.question.isEmpty || (cap == nil && session.baseline == nil))
                    .accessibilityIdentifier("review-preview")
                    #if os(macOS)
                    .keyboardShortcut(.return, modifiers: .command)
                    #endif
            }
        } header: { Text("Ask Pokélytics") }
        footer: {
            Text("Each question starts here. Ordinary Ask and local comparisons stay on this device. Only Send can share this question and the facts you preview.")
        }
    }

    private func preview(_ request: ReviewRequest) -> some View {
        Section {
            Text(request.packet.question).font(.headline).id("preview")
            if session.hasCloud {
                Text("Apple Private Cloud Compute will process this question and the facts shown below. Your question leaves this device. Leave personal details out. Daily limits apply.")
                Text("Any details you type will be sent. Checks can miss personal details. Selected facts can reveal strategy. Apple discloses limited operational metadata.").font(.footnote)
            } else {
                Text("Private Cloud Compute is unavailable in this build or on this device. You can review locally.")
            }
            if session.busy {
                ProgressView(session.phase == .checking ? "Checking availability…" : "Reviewing…")
                Button("Cancel review") { session.cancel() }
                Text("Cancelling stops this review. It can’t recall a sent request.").font(.footnote)
            } else if session.phase == .confirmLimit {
                Button("Continue once") { session.continueOnce() }
                Button("Cancel review") { session.cancel() }
            } else {
                Button("Stay on device") { session.stayLocal() }.accessibilityIdentifier("review-local")
                if session.hasDevice { Button("Use on-device model") { session.onDevice() } }
            }
            ReviewPreviewFacts(request: request, catalog: model.catalog)
            if session.hasCloud && session.phase == .preview {
                Button("Send to Private Cloud Compute") { session.send() }
                    .disabled(!session.canSend).accessibilityIdentifier("review-send")
            }
            Button("Edit question") { session.edit(session.question); focused = true }
        } header: { Text("Preview") }
    }
}

struct ReviewActions: View {
    let model: AdaptivePlanner
    let session: StrategyReviewSession
    let row: PlanRow

    var body: some View {
        if !row.isCurrent {
            Button("Preview " + model.title(row)) {
                guard session.current, (try? model.checked(row)) != nil else { return }
                model.closeReview()
                model.sheet = .preview(row)
            }
        }
        if model.pool?.readiness.evidence == .complete && (model.mode != .add || model.session.original.members.count == 5) {
            SavePlans(model: model, rows: [row]).disabled(!session.current)
        }
    }
}

/// Show the units and aliases in plain language next to the exact serialized
/// bytes. Nothing from the local evidence table is appended to the prompt.
private struct ReviewPreviewFacts: View {
    let request: ReviewRequest
    let catalog: Catalog
    private var packet: ReviewPacket { request.packet }

    var body: some View {
        Text(packet.kind == .compare
             ? "Plans " + packet.plans.formatted() + " · Reference " + packet.baseline
             : "Compare searches · H is historical, N is current")
            .font(.subheadline.bold()).accessibilityIdentifier("review-packet")
        Text((packet.scope.bounded ? "Bounded search · " : "") +
             (RecommendationEvidence(rawValue: packet.scope.evidence)?.label ?? "") + " · " + packet.scope.conditions)
            .font(.footnote)
        if let search = packet.search {
            Text("\(search.type.rawValue.capitalized) cap of \(search.limit) · \(search.previousEligible) → \(search.currentEligible) eligible · \(search.previousEfficient) → \(search.currentEfficient) efficient")
            Text("\(search.removedPairs) excluded · \(search.retainedEfficient) remained efficient · \(search.removedEfficient) lost · \(search.newlyEfficient) newly efficient")
        }
        ForEach(packet.facts) { fact in
            let entries = packet.plans.compactMap { alias in
                fact.values[alias].map { alias + " " + String($0) }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text([fact.example, fact.id, label(fact)].compactMap { $0 }.joined(separator: " · ")).font(.footnote.bold())
                Text(entries.joined(separator: "   ")).monospacedDigit()
                Text(fact.lowerIsBetter ? "Lower is better" : "Higher is better").font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
        DisclosureGroup("Exact request data") {
            Text(verbatim: request.json).font(.caption.monospaced()).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func label(_ fact: ReviewFact) -> String {
        let term = fact.term ?? ""
        switch fact.metric {
        case .coverageQuarterPoints: return "Coverage in quarter-points"
        case .moveProviders: return (catalog.moves[term]?.name ?? term) + " providers"
        case .roleProviders: return (UtilityRole(rawValue: term)?.label ?? term) + " providers"
        case .weaknesses: return term.capitalized + " weaknesses"
        default: return fact.metric.axis?.label ?? fact.metric.rawValue
        }
    }
}
