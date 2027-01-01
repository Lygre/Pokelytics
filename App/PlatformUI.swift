import SwiftUI

// Preserve the mobile keyboard and navigation behaviors on shared controls.
extension View {
    func inlineNavigationTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    func numberPadInput() -> some View {
        #if os(iOS)
        keyboardType(.numberPad)
        #else
        self
        #endif
    }

    func noAutocapitalization() -> some View {
        #if os(iOS)
        textInputAutocapitalization(.never)
        #else
        self
        #endif
    }
}

extension View {
    /// A toolbar search field can repeatedly gain and lose focus while AppKit
    /// lays out a newly presented navigation sheet on macOS 15.
    @ViewBuilder
    func catalogFilter(text: Binding<String>, prompt: String, drawer: Bool = false) -> some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField(prompt, text: text)
                    .accessibilityIdentifier("catalog-search")
                if !text.wrappedValue.isEmpty {
                    Button("Clear search", systemImage: "xmark.circle.fill") { text.wrappedValue = "" }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                }
            }
            .padding(10)
            Divider()
            self
        }
        #else
        searchable(text: text, placement: drawer ? .navigationBarDrawer(displayMode: .always) : .automatic,
                   prompt: prompt)
        #endif
    }
}
