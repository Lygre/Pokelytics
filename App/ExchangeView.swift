import PokelyticsCore
import SwiftUI
#if os(macOS)
import AppKit
import UniformTypeIdentifiers
#else
import UIKit
#endif

struct ExchangeView: View {
    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var exporting = false
    @State private var text = ""
    @State private var mode: ImportMode = .newTeam
    @State private var preview: ImportPreview?
    @State private var error: String?
    @State private var copied = false
    @ScaledMetric(relativeTo: .body) private var editorHeight = 175

    #if os(macOS)
    @State private var savingFile = false
    @State private var readingFile = false
    #endif

    init(workspace: Workspace, initialText: String = "", exporting: Bool = false) {
        self.workspace = workspace
        _exporting = State(initialValue: exporting)
        _text = State(initialValue: initialText)
        if !initialText.isEmpty {
            _preview = State(initialValue: ImportPreview(text: initialText, mode: .newTeam,
                                                        active: workspace.team, catalog: workspace.catalog))
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Exchange", selection: $exporting) {
                    Text("Import").tag(false)
                    Text("Export").tag(true).accessibilityIdentifier("export-mode")
                }
                .pickerStyle(.segmented)
                if exporting { exportForm } else { importForm }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Showdown exchange")
            .inlineNavigationTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
    }

    @ViewBuilder private var importForm: some View {
        Section("Showdown team text") {
            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .autocorrectionDisabled()
                .noAutocapitalization()
                // Let the text scroll inside the editor. A full team can run to
                // 70 lines and should not push Preview several screens below it.
                .frame(height: min(editorHeight, 280))
                .accessibilityLabel("Showdown team text")
                .accessibilityIdentifier("exchange-text")
                .onChange(of: text) { _, _ in preview = nil; error = nil }
            HStack {
                Spacer()
                #if os(macOS)
                Button("Open text file…") { readingFile = true }
                    .fileImporter(isPresented: $readingFile, allowedContentTypes: [.plainText]) { result in
                        do {
                            text = try MacShowdownFile.read(result.get())
                            preview = nil
                            error = nil
                        } catch { self.error = error.localizedDescription }
                    }
                #endif
                // Older SwiftUI runtimes can deliver paste results off the
                // main actor. Only update the editor on its owning actor.
                PasteButton(payloadType: String.self) { @Sendable [editor = $text] values in
                    let pasted = values.joined(separator: "\n\n")
                    Task { @MainActor in editor.wrappedValue = pasted }
                }
                .accessibilityIdentifier("import-paste")
                Spacer()
            }
            .buttonStyle(.borderless)
        }
        Section {
            Picker("Import as", selection: $mode) {
                ForEach(ImportMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .accessibilityIdentifier("import-mode")
            .onChange(of: mode) { _, _ in preview = nil; error = nil }
            Button("Preview import") {
                error = nil
                preview = ImportPreview(text: text, mode: mode, active: workspace.team, catalog: workspace.catalog)
            }
            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityIdentifier("import-preview")
            if preview == nil, let error { Label(error, systemImage: "exclamationmark.triangle") }
        }
        if let preview {
            Section("Resulting roster · \(preview.proposed.members.count) / 6") {
                ForEach(preview.proposed.members) { member in
                    let form = workspace.catalog.effectiveSpecies(for: member.set)
                    BuildHeading(species: form, name: member.set.nickname ?? form?.name ?? member.set.species,
                                 set: member.set, heldItem: workspace.catalog.heldItem(member.set.item))
                }
                if !preview.overwritten.isEmpty {
                    Text("Replaces \(preview.overwritten.map { workspace.catalog.effectiveSpecies(for: $0.set)?.name ?? $0.set.species }.joined(separator: ", ")).")
                } else if mode == .newTeam && workspace.dirty {
                    if workspace.canKeepDraft {
                        Label("Your current edits will stay in Unfinished teams.", systemImage: "doc.badge.clock")
                    } else {
                        Label("Confirming will save your current edits as a separate team before importing.", systemImage: "exclamationmark.triangle")
                    }
                }
                if !workspace.team.members.isEmpty && (mode == .replace || (mode == .newTeam && workspace.dirty)) {
                    DisclosureGroup("Current roster before import") {
                        Text(ShowdownCodec.export(workspace.team, catalog: workspace.catalog))
                            .font(.system(.subheadline, design: .monospaced)).textSelection(.enabled)
                    }
                }
            }
            if preview.canConfirm && preview.proposed.id == workspace.team.id {
                MatchupChanges(before: workspace.team, after: preview.proposed, catalog: workspace.catalog)
            }
            Section("Import review") {
                ForEach(preview.diagnostics.indices, id: \.self) { index in
                    let diagnostic = preview.diagnostics[index]
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(diagnostic.line > 0 ? "Line \(diagnostic.line) · " : "")\(diagnostic.field) · \(diagnostic.severity.rawValue.capitalized)")
                            .font(.subheadline.bold())
                        Text(diagnostic.message)
                        Text(diagnostic.suggestion).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if preview.diagnostics.isEmpty { Text("Passed local import checks.") }
                Text("Full Showdown team legality is unchecked.").font(.footnote).foregroundStyle(.secondary)
                if let error { Label(error, systemImage: "exclamationmark.triangle") }
                Button(mode == .newTeam && workspace.dirty && !workspace.canKeepDraft ? "Save a copy and import" : "Confirm import") {
                    do {
                        let result = try preview.confirmed(against: workspace.team)
                        if mode == .newTeam && workspace.dirty && !workspace.canKeepDraft {
                            guard workspace.save(asCopy: true) else { error = workspace.message; return }
                        }
                        try workspace.commitAtomically(result, selecting: mode == .append ? workspace.selection : result.members.first?.id)
                        #if os(macOS)
                        workspace.destination = .builder
                        #endif
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }
                .disabled(!preview.canConfirm)
                .accessibilityIdentifier("confirm-import")
            }
        }
    }

    @ViewBuilder private var exportForm: some View {
        let output = ShowdownCodec.export(workspace.team, catalog: workspace.catalog)
        let issues = TeamValidator.issues(workspace.team, catalog: workspace.catalog)
        let unknown = workspace.team.members.flatMap { $0.set.extraLines }
        if !issues.isEmpty || !unknown.isEmpty {
            Section("Export review") {
                ForEach(issues.indices, id: \.self) { Text(issues[$0].message) }
                ForEach(unknown.indices, id: \.self) { Text("Preserved unsupported field · \(unknown[$0])") }
            }
        }
        Section(workspace.team.name) {
            if output.isEmpty {
                ContentUnavailableView("Empty roster", systemImage: "tray", description: Text("Add a member to export your team."))
            } else {
                Button {
                    #if os(macOS)
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(output, forType: .string)
                    #else
                    UIPasteboard.general.string = output
                    copied = true
                    #endif
                } label: { Label(copied ? "Copied" : "Copy team", systemImage: copied ? "checkmark" : "doc.on.doc") }
                .accessibilityIdentifier("copy-export")
                #if os(macOS)
                Button("Save text file…") { savingFile = true }
                    .accessibilityIdentifier("save-export-file")
                    .fileExporter(isPresented: $savingFile, document: MacShowdownFile(text: output),
                                  contentType: .plainText, defaultFilename: workspace.team.name + ".txt") { result in
                        if case .failure(let failure) = result { error = failure.localizedDescription }
                    }
                if let error { Label(error, systemImage: "exclamationmark.triangle") }
                #endif
                ShareLink(item: output)
                Text(output).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    .accessibilityIdentifier("export-text")
            }
        }
    }
}
