import ImageIO
import PokelyticsCore
import SQLite3
import SwiftUI
import UIKit

/// A form can change without the selected set's species changing (for example, a mask).
/// Key the image by the resolved form and just the two fields that affect its appearance.
struct SpriteKey: Hashable, Sendable {
    let id: String
    let shiny: Bool
    let female: Bool

    init(_ species: SpeciesRecord, set: PokemonSet? = nil) {
        id = species.id
        shiny = set?.shiny == true
        female = (set?.gender ?? species.gender) == "F"
    }

    var cacheKey: NSString { (id + (female ? "-f" : "") + (shiny ? "-s" : "")) as NSString }
}

/// A single read-only connection and indexed query, owned exclusively by the sprite actor.
/// A female variant is optional. Fall back only within the same form and shiny palette.
private final class SpriteDatabase {
    private let db: OpaquePointer
    private let lookup: OpaquePointer

    init?() {
        guard let url = Bundle.main.url(forResource: "Sprites", withExtension: "sqlite") else { return nil }
        var handle: OpaquePointer?
        var statement: OpaquePointer?
        let query = """
            SELECT image FROM sprites
            WHERE id = ? AND shiny = ? AND female <= ?
            ORDER BY female DESC LIMIT 1
            """
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let handle,
              sqlite3_prepare_v2(handle, query, -1, &statement, nil) == SQLITE_OK, let statement else {
            sqlite3_close(handle)
            return nil
        }
        db = handle
        lookup = statement
    }

    deinit {
        sqlite3_finalize(lookup)
        sqlite3_close(db)
    }

    func data(for key: SpriteKey) -> Data? {
        defer { sqlite3_reset(lookup) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(lookup, 1, key.id, -1, transient) == SQLITE_OK,
              sqlite3_bind_int(lookup, 2, key.shiny ? 1 : 0) == SQLITE_OK,
              sqlite3_bind_int(lookup, 3, key.female ? 1 : 0) == SQLITE_OK,
              sqlite3_step(lookup) == SQLITE_ROW, let bytes = sqlite3_column_blob(lookup, 0) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(lookup, 0)))
    }
}

/// Decode only the visible rows. Share the prepared image between the roster, detail and reports.
actor SpriteStore {
    static let shared = SpriteStore()
    private let database = SpriteDatabase()
    private let images = NSCache<NSString, UIImage>()

    private init() { images.totalCostLimit = 12 * 1024 * 1024 }

    func image(for key: SpriteKey) -> UIImage? {
        if let image = images.object(forKey: key.cacheKey) { return image }
        // Decode the WebP on this actor. UIKit's display preparation can reject
        // a WebP and leave the original compressed image to decode during drawing.
        guard !Task.isCancelled, let bytes = database?.data(for: key),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let pixels = CGImageSourceCreateImageAtIndex(
                source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
              ) else { return nil }
        let image = UIImage(cgImage: pixels)
        images.setObject(image, forKey: key.cacheKey, cost: pixels.bytesPerRow * pixels.height)
        return image
    }
}

struct PokemonSprite: View {
    private let key: SpriteKey?
    private let types: [PokeType]
    private let size: CGFloat
    @Environment(\.colorScheme) private var scheme
    @State private var loaded: (key: SpriteKey, image: UIImage?)?

    init(_ species: SpeciesRecord?, set: PokemonSet? = nil, size: CGFloat = 50) {
        key = species.map { SpriteKey($0, set: set) }
        types = species?.types ?? []
        self.size = size
    }

    var body: some View {
        ZStack {
            if size >= 44 {
                let primary = types.first?.artColor ?? Color.gray
                let secondary = types.last?.artColor ?? primary
                Circle()
                    .fill(LinearGradient(colors: [primary, secondary], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .opacity(scheme == .dark ? 0.26 : 0.12)
                    .padding(size * 0.035)
            }
            if let key, let loaded, loaded.key == key, let image = loaded.image {
                Image(uiImage: image)
                    .renderingMode(.original)
                    .resizable().scaledToFit()
                    .shadow(color: .black.opacity(0.14), radius: size * 0.025, y: size * 0.035)
            } else if key == nil || loaded?.key == key {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: size * 0.55)).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: key) {
            guard let key else { loaded = nil; return }
            let image = await SpriteStore.shared.image(for: key)
            guard !Task.isCancelled else { return }
            loaded = (key, image)
        }
        // A lazy list may retain row state after scrolling. Let the bounded cache own offscreen images.
        .onDisappear { loaded = nil }
    }
}

/// Shared species identity in the roster, catalogue, editor and recommendations.
struct BuildHeading: View {
    let species: SpeciesRecord?
    let name: String
    var set: PokemonSet? = nil
    var heldItem: EffectRecord?
    var score: String?
    var large = false
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 10))
        layout {
            PokemonSprite(species, set: set, size: large ? 64 : 50)
                .overlay(alignment: .bottomTrailing) {
                    if let heldItem {
                        HeldItemIcon(id: heldItem.id, size: 23)
                            .shadow(color: .black.opacity(0.15), radius: 1, y: 1)
                            .offset(x: 4, y: 3)
                    }
                }
            VStack(alignment: .leading, spacing: 4) {
                layout {
                    Text(name).font(large ? .title2.bold() : .headline)
                        .accessibilityLabel(heldItem.map { name + ", holding " + $0.name } ?? name)
                    if let score {
                        if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
                        Text(score).font(.body.monospacedDigit().weight(.semibold)).fixedSize()
                    }
                }
                if let species { TypeBadges(species.types) }
                else { Text("Unknown typing").font(.caption).foregroundStyle(.secondary) }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
