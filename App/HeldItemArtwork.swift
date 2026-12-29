import ImageIO
import PokelyticsCore
import SwiftUI

extension Catalog {
    /// Saved imports can have display names, aliases or items unavailable in this format.
    func heldItem(_ value: String?) -> EffectRecord? {
        guard let value else { return nil }
        return items[Self.canonicalID(value)] ?? items[resolve(value)]
    }
}

@MainActor
enum HeldItemArtwork {
    // The entire set is under 250 KB. Load the index once, then decode only requested icons.
    private static let data: [String: Data] = {
        guard let url = Bundle.main.url(forResource: "HeldItems", withExtension: "json"),
              let bytes = try? Data(contentsOf: url, options: .mappedIfSafe),
              let entries = try? JSONDecoder().decode([String: Data].self, from: bytes) else { return [:] }
        return entries
    }()
    private static let cache = NSCache<NSString, CGImage>()

    static func image(for id: String) -> CGImage? {
        if let cached = cache.object(forKey: id as NSString) { return cached }
        guard let bytes = data[id],
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        cache.setObject(image, forKey: id as NSString)
        return image
    }
}

/// Most miniatures are only 20 pixels wide. Preserve their outlines on Retina screens.
/// A softly lit background keeps the dark pixels readable in either appearance.
struct HeldItemIcon: View {
    let id: String
    var size: CGFloat = 24
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let image = HeldItemArtwork.image(for: id) {
            Image(decorative: image, scale: 1)
                .renderingMode(.original)
                .resizable()
                .interpolation(.none)
                .scaledToFit()
                .padding(size * 0.12)
                .frame(width: size, height: size)
                .background(colorScheme == .dark ? Color(white: 0.85) : Color(white: 0.95), in: Circle())
                .overlay(Circle().strokeBorder(.black.opacity(0.08)))
                .accessibilityHidden(true)
        }
    }
}

struct HeldItemLabel: View {
    let value: String?
    let catalog: Catalog
    var empty = "No item"
    @ScaledMetric(relativeTo: .subheadline) private var side: CGFloat = 24

    var body: some View {
        let item = catalog.heldItem(value)
        HStack(spacing: 5) {
            if let item { HeldItemIcon(id: item.id, size: min(side, 38)) }
            Text(item?.name ?? value ?? empty)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

struct HeldItemComparison: View {
    let before: String?
    let after: String?
    let catalog: Catalog

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                HeldItemLabel(value: before, catalog: catalog)
                Image(systemName: "arrow.right").accessibilityLabel("changes to")
                HeldItemLabel(value: after, catalog: catalog).bold()
            }
            VStack(alignment: .leading) {
                LabeledContent("Before") { HeldItemLabel(value: before, catalog: catalog) }
                LabeledContent("After") { HeldItemLabel(value: after, catalog: catalog).bold() }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
