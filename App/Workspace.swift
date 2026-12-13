import Foundation
import Observation
import PokelyticsCore
import SwiftData

@Model
final class LocalTeamRecord {
    @Attribute(.unique) var key: String
    var payload: Data

    init(key: String, payload: Data) {
        self.key = key
        self.payload = payload
    }
}

private struct ActiveDraft: Codable {
    let team: Team
    let selection: UUID?
    let dirty: Bool
}

enum Destination: Hashable {
    case builder, coverage, weakness, insights
}

@MainActor @Observable
final class Workspace {
    private(set) var team: Team
    let catalog: Catalog
    var selection: UUID?
    var destination: Destination = .builder
    var message: String?
    private(set) var dirty = false
    private(set) var savedTeams: [Team] = []
    private var history: [(team: Team, selected: UUID?)] = []
    // SwiftData's main context can outlive its container. The loading task ends
    // before the first edit, so the workspace must retain both for every fetch.
    @ObservationIgnored private let container: ModelContainer
    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private let writer: (ModelContext) throws -> Void
    private let draftKey = "active-draft-v1"

    init(catalog: Catalog, context: ModelContext,
         writer: @escaping (ModelContext) throws -> Void = { try $0.save() }) throws {
        self.catalog = catalog
        self.container = context.container
        self.context = context
        self.writer = writer
        team = Team(catalogRevision: catalog.revision)
        context.autosaveEnabled = false
        let records = try context.fetch(FetchDescriptor<LocalTeamRecord>())
        for row in records {
            if row.key == draftKey {
                let draft = try JSONDecoder().decode(ActiveDraft.self, from: row.payload)
                team = draft.team
                selection = draft.selection
                dirty = draft.dirty
            } else {
                savedTeams.append(try JSONDecoder().decode(Team.self, from: row.payload))
            }
        }
        sortLibrary()
        repairSelection()
    }

    var canUndo: Bool { !history.isEmpty }
    var selectedMember: Member? { team.members.first { $0.id == selection } }
    var needsCatalogReview: Bool { team.catalogRevision != catalog.revision }

    private func repairSelection() {
        if !team.members.contains(where: { $0.id == selection }) { selection = team.members.first?.id }
    }

    func select(_ memberID: UUID) {
        guard team.members.contains(where: { $0.id == memberID }) else { return }
        selection = memberID
        persistDraft()
    }

    func commit(_ proposed: Team, selecting incoming: UUID? = nil) {
        guard proposed != team else { return }
        guard proposed.members.count <= 6,
              Set(proposed.members.map(\.id)).count == proposed.members.count else {
            message = "A roster can contain up to six distinct member instances."
            return
        }
        history.append((team, selection))
        if history.count > 60 { history.removeFirst() }
        let revision = max(team.editRevision + 1, proposed.editRevision)
        team = proposed
        team.editRevision = revision
        if let incoming { selection = incoming }
        repairSelection()
        dirty = true
        persistDraft()
    }

    func reviewCatalog() {
        var reviewed = team
        reviewed.catalogRevision = catalog.revision
        commit(reviewed)
    }

    func undo() {
        guard let previous = history.popLast() else { return }
        let revision = team.editRevision + 1
        team = previous.team
        team.editRevision = revision
        selection = previous.selected
        dirty = true
        persistDraft()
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
    }

    func renameDraft(_ name: String) {
        var edited = team
        edited.name = name
        commit(edited)
    }

    // Publish the switch only after the next draft is recoverable on relaunch.
    func open(_ next: Team) -> Bool {
        var draft = next
        draft.editRevision = max(team.editRevision, next.editRevision) + 1
        let focus = draft.members.first?.id
        do {
            try writeDraft(draft, selection: focus, dirty: false)
            try writer(context)
        } catch {
            fail(error)
            return false
        }
        team = draft
        selection = focus
        history.removeAll()
        dirty = false
        return true
    }

    func persistDraft() {
        do {
            try writeDraft(team, selection: selection, dirty: dirty)
            try writer(context)
        } catch { fail(error) }
    }

    @discardableResult
    func save(asCopy: Bool = false, name: String? = nil) -> Bool {
        var saved = team
        var focus = selection
        if asCopy {
            saved = Team(name: name ?? "\(team.name) copy", formatID: team.formatID,
                         catalogRevision: team.catalogRevision, editRevision: team.editRevision + 1,
                         members: team.members.map { Member(set: $0.set, locked: $0.locked) })
            if let i = team.members.firstIndex(where: { $0.id == selection }) { focus = saved.members[i].id }
        } else if let name, name != saved.name {
            saved.name = name
            saved.editRevision += 1
        }
        do {
            try upsert(key: saved.id.uuidString, data: JSONEncoder().encode(saved))
            try writeDraft(saved, selection: focus, dirty: false)
            try writer(context)
            team = saved
            selection = focus
            if asCopy { history.removeAll() }
            dirty = false
            storeInLibrary(saved)
            return true
        } catch { fail(error); return false }
    }

    func renameSaved(_ id: UUID, to name: String) {
        guard var saved = savedTeams.first(where: { $0.id == id }) else { return }
        saved.name = name
        saved.editRevision += 1
        var active = team
        if active.id == id {
            active.name = name
            active.editRevision += 1
        }
        do {
            try upsert(key: id.uuidString, data: JSONEncoder().encode(saved))
            try writeDraft(active, selection: selection, dirty: dirty)
            try writer(context)
            team = active
            storeInLibrary(saved)
        } catch { fail(error) }
    }

    func deleteSaved(_ id: UUID) {
        do {
            if let row = try find(key: id.uuidString) { context.delete(row) }
            let pending = dirty || team.id == id
            try writeDraft(team, selection: selection, dirty: pending)
            try writer(context)
            dirty = pending
            savedTeams.removeAll { $0.id == id }
        } catch { fail(error) }
    }

    private func storeInLibrary(_ saved: Team) {
        savedTeams.removeAll { $0.id == saved.id }
        savedTeams.append(saved)
        sortLibrary()
    }

    private func sortLibrary() {
        savedTeams.sort {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id.uuidString < $1.id.uuidString : order == .orderedAscending
        }
    }

    private func find(key: String) throws -> LocalTeamRecord? {
        var request = FetchDescriptor<LocalTeamRecord>(predicate: #Predicate { $0.key == key })
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    private func writeDraft(_ value: Team, selection: UUID?, dirty: Bool) throws {
        let draft = ActiveDraft(team: value, selection: selection, dirty: dirty)
        try upsert(key: draftKey, data: JSONEncoder().encode(draft))
    }

    private func upsert(key: String, data: Data) throws {
        if let row = try find(key: key) { row.payload = data }
        else { context.insert(LocalTeamRecord(key: key, payload: data)) }
    }

    private func fail(_ error: Error) {
        context.rollback()
        message = "Couldn’t write to the local store. Your current edits are still open. Try saving again. \(error.localizedDescription)"
    }
}
