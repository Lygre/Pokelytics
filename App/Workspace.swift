import Foundation
import Observation
import PokelyticsCore
import SwiftData

enum Destination: Hashable {
    case builder, coverage, weakness, insights
}

@MainActor @Observable
final class Workspace {
    private(set) var team: Team {
        didSet {
            if team != oldValue {
                activeEditID = nil
                if team.id != oldValue.id && !builderSearch.options.requiredMatchupTests.isEmpty {
                    builderSearch.options.requiredMatchupTests = []
                }
                builderSearch.invalidate()
                freshPicks = freshPicks.filter { id in
                    guard team.id == oldValue.id, let old = oldValue.members.first(where: { $0.id == id })
                    else { return false }
                    return team.members.contains(old)
                }
                if team.id != oldValue.id || team.catalogRevision != oldValue.catalogRevision ||
                    team.members.count != 5 {
                    finishGoals = nil
                    retainedAdaptive = nil
                }
                if let current = anchor, !current.matches(team, catalog: catalog) {
                    // Deliberate manual edits and Undo rebase to the exact
                    // current set. A new form or roster slot ends protection.
                    if current.teamID == team.id, current.catalogRevision == team.catalogRevision,
                       let replacement = try? BuildAnchor(team: team, memberID: current.memberID,
                                                          policy: .exact, catalog: catalog),
                       replacement.formID == current.formID {
                        anchor = replacement
                    } else {
                        anchor = nil
                    }
                }
            }
            if team.id != oldValue.id || Set(team.members.map(\.id)) != Set(oldValue.members.map(\.id)) {
                fixIntent = nil
            }
        }
    }
    let catalog: Catalog
    let recommendationIndex: TeammateIndex
    let builderSearch = InsightsModel()
    // A name-only import can look identical to a new, blank species pick.
    // Only this session's untouched picker entries default to species mode.
    private var freshPicks: Set<UUID> = []
    var retainedAdaptive: AdaptiveGoals?
    var finishGoals: CompletionConstraints?
    private(set) var anchorToken = UUID()
    private(set) var anchor: BuildAnchor? {
        didSet {
            guard anchor != oldValue else { return }
            anchorToken = UUID()
            builderSearch.invalidate()
            activeEditID = nil
        }
    }
    var editorRequest: UUID?
    var selection: UUID? { didSet { if selection != oldValue { activeEditID = nil } } }
    var activeEditID: UUID?
    let analysis = AnalysisModel()
    let matchupMonitor = MatchupMonitor()
    var fixIntent: FixIntent?
    var destination: Destination = .builder
    var message: String?
    private(set) var dirty = false
    private(set) var savedTeamsToken = UUID()
    private(set) var savedTeams: [Team] = [] {
        didSet {
            guard oldValue != savedTeams else { return }
            savedTeamsToken = UUID()
            builderSearch.invalidate()
        }
    }
    private var history: [ActiveDraft] = []
    private(set) var base: UUID?
    let store: TeamLibraryStore
    let sync: LibrarySyncCoordinator
    var baseAdvanced: Bool {
        guard let base else { return false }
        return store.state.graph.heads(for: team.id) != [base]
    }

    convenience init(catalog: Catalog, context: ModelContext,
                     writer: @escaping TeamLibraryStore.Writer = { try $0.save() }) throws {
        try self.init(catalog: catalog, store: TeamLibraryStore(context: context, writer: writer))
    }

    init(catalog: Catalog, store: TeamLibraryStore, transport: (any LibraryTransport)? = nil) throws {
        self.catalog = catalog
        recommendationIndex = TeammateIndex(catalog: catalog)
        self.store = store
        self.sync = LibrarySyncCoordinator(store: store, transport: transport)
        let draft = store.state.active
        team = draft?.team ?? Team(catalogRevision: catalog.revision)
        selection = draft?.selection
        dirty = draft?.dirty ?? false
        base = draft?.base
        savedTeams = store.state.savedTeams
        repairSelection()
        store.didCommit = { [weak self] changed, queued in
            if changed { self?.refreshLibrary() }
            if queued { self?.sync.schedule() }
        }
    }

    private var active: ActiveDraft {
        ActiveDraft(team: team, selection: selection, dirty: dirty, base: base)
    }

    private func publish(_ draft: ActiveDraft) {
        team = draft.team
        selection = draft.selection
        dirty = draft.dirty
        base = draft.base
        repairSelection()
    }

    private func refreshLibrary() {
        activeEditID = nil
        savedTeams = store.state.savedTeams
    }

    var canUndo: Bool { !history.isEmpty }
    var selectedMember: Member? { team.members.first { $0.id == selection } }
    var needsCatalogReview: Bool { team.catalogRevision != catalog.revision }

    /// Let existing single-pick search treat a favorite like a protected
    /// outgoing slot. Only this transient search input gains a lock.
    var protectedTeam: Team {
        guard let anchor, let slot = team.members.firstIndex(where: { $0.id == anchor.memberID }) else {
            return team
        }
        var protected = team
        protected.members[slot].locked = true
        return protected
    }

    func beginPlan(memberID: UUID, policy: AnchorPolicy? = nil) throws {
        let preference = policy ?? (freshPicks.contains(memberID) ? .species : .exact)
        anchor = try BuildAnchor(team: team, memberID: memberID, policy: preference, catalog: catalog)
    }

    func endPlan() { anchor = nil }

    func apply(_ plan: BuildAroundPlan) throws {
        guard plan.anchor == anchor else { throw RecommendationFailure.stale }
        let proposed = try plan.checkedTeam(current: team, catalog: catalog)
        try commitAtomically(proposed, selecting: plan.anchor.memberID)
    }

    /// No active draft transition. This appends an independent saved version
    /// without changing the editor's selection, session, base or undo history.
    @discardableResult
    func savePlanCopy(_ plan: BuildAroundPlan) throws -> Team {
        guard anchor == plan.anchor, case .strategy(let strategy) = plan.choice,
              let full = plan.fullTeam else { throw RecommendationFailure.stale }
        _ = try plan.checkedTeam(current: team, catalog: catalog)
        let copy = full.independentCopy(name: "Dragonite · " + strategy.title)
        try store.transaction { next in
            try next.append(TeamVersion(team: copy, operation: .copied))
        }
        return copy
    }

    private func repairSelection() {
        if !team.members.contains(where: { $0.id == selection }) { selection = team.members.first?.id }
    }

    func select(_ memberID: UUID) {
        guard team.members.contains(where: { $0.id == memberID }) else { return }
        selection = memberID
        persistDraft()
    }

    func editMember(_ id: UUID) {
        guard team.members.contains(where: { $0.id == id }) else { return }
        if selection != id { select(id) }
        editorRequest = UUID()
        destination = .builder
    }

    func speciesConflict(for set: PokemonSet, replacing id: UUID? = nil, in roster: Team? = nil) -> String? {
        guard let species = catalog.effectiveSpecies(for: set) else { return nil }
        for other in (roster ?? team).members where other.id != id {
            if let existing = catalog.effectiveSpecies(for: other.set), existing.num == species.num {
                return "\(existing.name) is already on this team. Species Clause allows only one Pokémon per Pokédex number, including alternate forms."
            }
        }
        return nil
    }

    private func edit(_ proposed: Team, selecting incoming: UUID?) throws -> ActiveDraft {
        guard proposed.validForStorage else { throw LibraryError.invalidRecord }
        // Allow existing duplicate slots in older drafts to be edited or removed one at a time.
        for member in proposed.members {
            if let previous = team.members.first(where: { $0.id == member.id }),
               previous.set.species == member.set.species { continue }
            if let conflict = speciesConflict(for: member.set, replacing: member.id, in: proposed) {
                throw EditError.invalid(conflict)
            }
        }
        var edited = proposed
        edited.editRevision = max(team.editRevision + 1, proposed.editRevision)
        let focus = incoming ?? selection
        let selected = edited.members.contains { $0.id == focus } ? focus : edited.members.first?.id
        return ActiveDraft(team: edited, selection: selected, dirty: true, base: team.id == edited.id ? base : nil)
    }

    private func remember() {
        history.append(active)
        if history.count > 60 { history.removeFirst() }
    }

    func commit(_ proposed: Team, selecting incoming: UUID? = nil) {
        guard proposed != team else { return }
        do {
            let draft = try edit(proposed, selecting: incoming)
            remember()
            publish(draft)
            persistDraft()
        } catch { message = error.localizedDescription }
    }

    /// A reviewed recommendation either commits in full or leaves the editor,
    /// selection, draft and undo stack untouched. Ordinary typing stays editable.
    func commitAtomically(_ proposed: Team, selecting selected: UUID? = nil) throws {
        guard proposed != team else { return }
        let draft = try edit(proposed, selecting: selected)
        try store.transaction { $0.active = draft }
        remember()
        publish(draft)
    }

    func reviewCatalog() {
        var reviewed = team
        reviewed.catalogRevision = catalog.revision
        commit(reviewed)
    }

    func undo() {
        guard var previous = history.last else { return }
        previous.team.editRevision = team.editRevision + 1
        if previous.team.id == team.id { previous.base = base }
        previous.dirty = true
        // Consume the entry only after persistence succeeds. A failed Undo
        // leaves the same comparison and selection available for a retry.
        do {
            try store.transaction { $0.active = previous }
            history.removeLast()
            publish(previous)
        } catch { fail(error) }
    }

    func update(_ id: UUID, _ change: (inout Member) -> Void) {
        guard let i = team.members.firstIndex(where: { $0.id == id }) else { return }
        var edited = team
        change(&edited.members[i])
        commit(edited)
    }

    func remove(_ id: UUID) {
        guard let i = team.members.firstIndex(where: { $0.id == id }) else { return }
        var edited = team
        edited.members.remove(at: i)
        let focus = edited.members.isEmpty ? nil : edited.members[min(i, edited.members.count - 1)].id
        commit(edited, selecting: selection == id ? focus : selection)
    }

    func add(_ set: PokemonSet) {
        var edited = team
        let member = Member(set: set)
        edited.members.append(member)
        commit(edited, selecting: member.id)
        if set == PokemonSet(species: set.species), team.members.contains(member) {
            freshPicks.insert(member.id)
        }
    }

    func renameDraft(_ name: String) {
        var edited = team
        edited.name = name
        commit(edited)
    }

    var drafts: [DraftSnapshot] {
        store.state.drafts.records.values.filter { $0.team != nil }.sorted { $0.date > $1.date }
    }

    var canKeepDraft: Bool {
        guard let draft = store.state.active, let session = draft.session,
              draft.team.hasSameContent(as: team) else { return false }
        let id = DraftSnapshot.ID(source: store.state.installation, session: session)
        return store.state.drafts.records[id]?.team?.hasSameContent(as: team) == true
    }

    func resumeAsCopy(_ snapshot: DraftSnapshot, saveCurrentAsCopy: Bool = false) throws {
        guard store.state.drafts.records[snapshot.id] == snapshot, let source = snapshot.team else {
            throw LibraryError.stale
        }
        let value = source.independentCopy()
        let draft = ActiveDraft(team: value, selection: value.members.first?.id, dirty: true, base: nil)
        try store.transaction(transition: saveCurrentAsCopy ? .finishAndResume : .resume) { next in
            if saveCurrentAsCopy {
                let copy = team.independentCopy(name: "\(team.name) copy")
                try next.append(TeamVersion(team: copy, operation: .copied))
            }
            next.active = draft
        }
        publish(draft)
        history.removeAll()
    }

    func discard(_ snapshot: DraftSnapshot) throws {
        guard snapshot.id.source == store.state.installation else { throw LibraryError.notOwner }
        guard store.state.drafts.records[snapshot.id] == snapshot, snapshot.team != nil else {
            throw LibraryError.stale
        }
        if store.state.active?.session == snapshot.id.session {
            guard snapshot.team?.hasSameContent(as: team) == true else { throw LibraryError.stale }
            try retireLocalDraft()
        } else {
            try store.transaction { next in
                try next.drafts.receive(snapshot.retired(by: next.installation))
            }
        }
    }

    func retireLocalDraft() throws {
        let original = base.flatMap { store.state.graph.versions[$0]?.team }
        let value = original ?? Team(catalogRevision: catalog.revision)
        let draft = ActiveDraft(team: value, selection: value.members.first?.id, dirty: false,
                                base: original == nil ? nil : base)
        try store.transaction(transition: .finish) { $0.active = draft }
        publish(draft)
        history.removeAll()
    }

    func open(_ next: Team, keepAsDraft: Bool = false) -> Bool {
        var value = next
        value.editRevision = max(team.editRevision, next.editRevision) + 1
        let latest = store.state.graph.current(value.id)
        let draft = ActiveDraft(team: value, selection: value.members.first?.id, dirty: false, base: latest?.id)
        do {
            if !store.state.graph.heads(for: value.id).isEmpty,
               latest?.team?.hasSameContent(as: value) != true { throw LibraryError.stale }
            try store.transaction(transition: keepAsDraft ? .keep : .finish) { $0.active = draft }
            publish(draft)
            history.removeAll()
            return true
        } catch { fail(error); return false }
    }

    func persistDraft() {
        do { try store.transaction { $0.active = active } }
        catch { fail(error) }
    }

    @discardableResult
    func save(asCopy: Bool = false, name: String? = nil) -> Bool {
        var saved = team
        var focus = selection
        if asCopy {
            saved = team.independentCopy(name: name ?? "\(team.name) copy")
            if let i = team.members.firstIndex(where: { $0.id == selection }) { focus = saved.members[i].id }
        } else if let name, name != saved.name {
            saved.name = name
            saved.editRevision += 1
        }
        let previous = asCopy ? nil : base
        do {
            try store.transaction(transition: .finish) { next in
                var id = previous
                if previous.flatMap({ next.graph.versions[$0]?.team })?.hasSameContent(as: saved) != true {
                    let version = TeamVersion(team: saved, parents: previous.map { [$0] } ?? [],
                                              operation: asCopy ? .copied : .saved)
                    try next.append(version)
                    id = version.id
                }
                next.active = ActiveDraft(team: saved, selection: focus, dirty: false, base: id)
            }
            if let draft = store.state.active { publish(draft) }
            if asCopy { history.removeAll() }
            refreshLibrary()
            return true
        } catch { fail(error); return false }
    }

    func renameSaved(_ id: UUID, to name: String, expectedHead: UUID? = nil) {
        guard let current = store.state.graph.current(id), var saved = current.team,
              expectedHead == nil || expectedHead == current.id else {
            message = LibraryError.stale.localizedDescription
            return
        }
        guard saved.name != name else { return }
        saved.name = name
        saved.editRevision += 1
        let version = TeamVersion(team: saved, parents: [current.id], operation: .renamed)
        var draft = active
        if draft.team.id == id, draft.base == current.id {
            draft.team.name = name
            draft.team.editRevision += 1
            draft.base = version.id
        }
        do {
            try store.transaction { next in
                try next.append(version)
                next.active = draft
            }
            publish(draft)
            refreshLibrary()
        } catch { fail(error) }
    }

    func deleteSaved(_ id: UUID, expectedHead: UUID? = nil) {
        guard let current = store.state.graph.current(id), current.team != nil,
              expectedHead == nil || expectedHead == current.id else {
            message = LibraryError.stale.localizedDescription
            return
        }
        let version = TeamVersion(deleting: id, parents: [current.id])
        var draft = active
        if team.id == id {
            draft.dirty = true
            if draft.base == current.id { draft.base = version.id }
        }
        do {
            try store.transaction { next in
                try next.append(version)
                next.active = draft
            }
            publish(draft)
            refreshLibrary()
        } catch { fail(error) }
    }

    private func fail(_ error: Error) {
        message = "Couldn’t write to the local store. Your current edits are still open. Try saving again. \(error.localizedDescription)"
    }
}

enum Resolution {
    case use(UUID)
    case keepBoth(UUID)
}

enum RestoreMatchupTests {
    case current, historical
}

extension Workspace {
    /// A clean editor may be behind a save from another device. Only the
    /// destination team's own unsaved edits take priority over its latest save.
    func differingTestsForRestore(_ source: Team) -> Team? {
        let destination = team.id == source.id && dirty ? team : store.state.graph.current(source.id)?.team
        guard let destination, destination.matchupTests != source.matchupTests ||
                destination.matchupSuites != source.matchupSuites else { return nil }
        return destination
    }

    func restore(versionID: UUID, asCopy: Bool, discardCurrent: Bool = false,
                 expectedHeads: Set<UUID>? = nil, saveCurrentAsCopy: Bool = false,
                 matchupTests: RestoreMatchupTests? = nil) throws {
        let graph = store.state.graph
        guard let source = graph.versions[versionID]?.team, !graph.pending.contains(versionID),
              expectedHeads == nil || expectedHeads == graph.heads(for: source.id),
              asCopy || graph.heads(for: source.id).count == 1 else { throw LibraryError.stale }
        let finishing = discardCurrent || saveCurrentAsCopy
        if dirty && !finishing && !canKeepDraft { throw LibraryError.stale }
        var value = asCopy ? source.independentCopy(name: "\(source.name) copy") : source
        if !asCopy, let destination = differingTestsForRestore(source) {
            guard let matchupTests else {
                throw EditError.invalid("Choose which matchup tests to keep before restoring.")
            }
            if matchupTests == .current {
                value.matchupTests = destination.matchupTests
                value.matchupSuites = destination.matchupSuites
            }
        }
        value.editRevision = max(value.editRevision, team.editRevision) + 1
        let version = TeamVersion(team: value, parents: asCopy ? [] : graph.heads(for: source.id),
                                  operation: asCopy ? .copied : .restored)
        let draft = ActiveDraft(team: value, selection: value.members.first?.id, dirty: false, base: version.id)
        try store.transaction(transition: finishing ? .finish : .keep) { next in
            // Validate before staging either operation, then commit the rescue
            // copy and restored version together, including draft retirement.
            if saveCurrentAsCopy {
                let copy = team.independentCopy(name: "\(team.name) copy")
                try next.append(TeamVersion(team: copy, operation: .copied))
            }
            try next.append(version)
            next.active = draft
        }
        publish(draft)
        history.removeAll()
        refreshLibrary()
    }

    func resolve(teamID: UUID, heads: Set<UUID>, choice: Resolution) throws {
        let selected: UUID
        switch choice {
        case .use(let id), .keepBoth(let id): selected = id
        }
        try store.transaction { next in
            guard heads.count > 1, next.graph.heads(for: teamID) == heads, heads.contains(selected),
                  let version = next.graph.versions[selected] else { throw LibraryError.stale }
            if case .keepBoth = choice {
                for id in heads where id != selected {
                    if let other = next.graph.versions[id]?.team {
                        try next.append(TeamVersion(team: other.independentCopy(), operation: .copied))
                    }
                }
            }
            let resolved = version.team.map { TeamVersion(team: $0, parents: heads, operation: .resolved) }
                ?? TeamVersion(deleting: teamID, parents: heads)
            try next.append(resolved)
        }
        // Resolution concerns the saved library only. A dirty editor keeps its
        // captured base and can be compared or saved as a separate branch.
        refreshLibrary()
    }
}

extension Workspace {
    var savedMatchupSuites: [MatchupSuite] {
        let graph = store.state.suites
        return graph.suiteIDs.compactMap { graph.current($0)?.suite }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
        }
    }

    var conflictingSuiteIDs: [UUID] {
        let graph = store.state.suites
        return graph.suiteIDs.filter { graph.heads(for: $0).count > 1 }.sorted { $0.uuidString < $1.uuidString }
    }

    func suiteHeads(for id: UUID) -> [SuiteVersion] {
        let graph = store.state.suites
        return graph.heads(for: id).compactMap { graph.versions[$0] }.sorted {
            $0.date == $1.date ? $0.id.uuidString < $1.id.uuidString : $0.date > $1.date
        }
    }

    /// Library edits must never change the open team's history or draft session.
    func saveSuite(_ suite: MatchupSuite, expectedHead: UUID? = nil) throws {
        try store.transaction { next in
            let heads = next.suites.heads(for: suite.id)
            if let expectedHead {
                guard heads == [expectedHead], let previous = next.suites.current(suite.id)?.suite else {
                    throw LibraryError.stale
                }
                guard previous != suite else { return }
            } else {
                guard heads.isEmpty, !next.suites.versions.values.contains(where: { $0.suiteID == suite.id })
                else { throw LibraryError.stale }
            }
            try next.suites.insert([SuiteVersion(suite: suite, parents: heads)])
        }
    }

    func deleteSuite(_ id: UUID, expectedHead: UUID) throws {
        try store.transaction { next in
            guard next.suites.heads(for: id) == [expectedHead], next.suites.current(id)?.suite != nil else {
                throw LibraryError.stale
            }
            try next.suites.insert([SuiteVersion(deleting: id, parents: [expectedHead])])
        }
    }

    func resolveSuite(_ id: UUID, heads: Set<UUID>, choice: Resolution) throws {
        let selected: UUID
        switch choice {
        case .use(let version), .keepBoth(let version): selected = version
        }
        try store.transaction { next in
            guard heads.count > 1, next.suites.heads(for: id) == heads, heads.contains(selected),
                  let version = next.suites.versions[selected] else { throw LibraryError.stale }
            var revisions: [SuiteVersion] = []
            if case .keepBoth = choice {
                for other in heads where other != selected {
                    if let suite = next.suites.versions[other]?.suite {
                        revisions.append(SuiteVersion(suite: suite.independentCopy()))
                    }
                }
            }
            revisions.append(version.suite.map { SuiteVersion(suite: $0, parents: heads) }
                ?? SuiteVersion(deleting: id, parents: heads))
            try next.suites.insert(revisions)
        }
    }
}
