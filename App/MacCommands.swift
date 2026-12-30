#if os(macOS)
import AppKit
import SwiftUI

enum MacTeamAction {
    case new, save, copy, open, export, destination(Destination)
}

struct MacTeamActions {
    let workspace: Workspace
    let perform: (MacTeamAction) -> Void
}

private struct TeamActionsKey: FocusedValueKey {
    typealias Value = MacTeamActions
}

extension FocusedValues {
    var teamActions: MacTeamActions? {
        get { self[TeamActionsKey.self] }
        set { self[TeamActionsKey.self] = newValue }
    }
}

struct MacCommands: Commands {
    @FocusedValue(\.teamActions) private var actions

    var body: some Commands {
        SidebarCommands()
        CommandGroup(replacing: .newItem) {
            Button("New Team") { actions?.perform(.new) }.keyboardShortcut("n")
                .disabled(actions == nil)
            Button("Import Showdown File…") { actions?.perform(.open) }.keyboardShortcut("o")
                .disabled(actions == nil)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save Team") { actions?.perform(.save) }.keyboardShortcut("s")
                .disabled(actions == nil)
            Button("Save a Copy…") { actions?.perform(.copy) }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(actions == nil)
            Button("Export Showdown File…") { actions?.perform(.export) }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(actions?.workspace.team.members.isEmpty != false)
        }
        CommandGroup(replacing: .undoRedo) {
            // The responder owns typing history, including field editors in sheets.
            Button("Undo") {
                if let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
                    editor.undoManager?.undo()
                } else if NSApp.keyWindow?.sheetParent == nil {
                    actions?.workspace.undo()
                }
            }.keyboardShortcut("z")
            Button("Redo Typing") {
                (NSApp.keyWindow?.firstResponder as? NSTextView)?.undoManager?.redo()
            }.keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandGroup(after: .sidebar) {
            ForEach(MacSection.all) { item in
                Button(item.title) { actions?.perform(.destination(item.id)) }
                    .keyboardShortcut(item.shortcut)
                    .disabled(actions == nil)
            }
        }
    }
}

struct MacSection: Identifiable {
    let id: Destination
    let title: String
    let icon: String
    let shortcut: KeyEquivalent

    static let all = [
        Self(id: .builder, title: "Builder", icon: "person.3", shortcut: "1"),
        Self(id: .coverage, title: "Coverage", icon: "scope", shortcut: "2"),
        Self(id: .weakness, title: "Weakness", icon: "shield.lefthalf.filled", shortcut: "3"),
        Self(id: .insights, title: "Insights", icon: "lightbulb", shortcut: "4")
    ]
}
#endif
