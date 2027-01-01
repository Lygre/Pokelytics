#if os(macOS)
import SwiftUI
import UniformTypeIdentifiers

/// Files carry the same text as Copy Team. Only ExchangeView's explicit
/// confirmation can turn a preview into a change to the active draft.
struct MacShowdownFile: FileDocument {
    static let readableContentTypes: [UTType] = [.plainText]
    let text: String

    init(text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        text = try Self.decode(bytes)
    }

    static func read(_ url: URL) throws -> String {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try decode(Data(contentsOf: url, options: .mappedIfSafe))
    }

    private static func decode(_ data: Data) throws -> String {
        guard let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        return text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
    }

    var plainTextFile: FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { plainTextFile }
}
#endif
