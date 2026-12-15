import PokelyticsCore
import SwiftUI

extension PokeType {
    /// Match the background color of each SVG for surrounding tints.
    /// Foreground text stays semantic, including for the pale Electric and Ice colors.
    var artColor: Color {
        let rgb: Int = switch self {
        case .normal:   0x858592
        case .fire:     0xE64C25
        case .water:    0x327DCB
        case .electric: 0xFFCE32
        case .grass:    0x29934C
        case .ice:      0x71DBDF
        case .fighting: 0xBF3D3D
        case .poison:   0xA24AB0
        case .ground:   0xB76A37
        case .flying:   0x85ADEE
        case .psychic:  0xD73779
        case .bug:      0xA4C947
        case .rock:     0xC8B374
        case .ghost:    0x65519F
        case .dragon:   0x4A51C6
        case .dark:     0x454250
        case .steel:    0x98B1C5
        case .fairy:    0xE784B5
        }
        return Color(red: Double(rgb >> 16) / 255,
                     green: Double((rgb >> 8) & 255) / 255,
                     blue: Double(rgb & 255) / 255)
    }
}

extension TeraKind {
    /// The catalogue's 18 types and the Tera-only Stellar option share one set of assets.
    var typeAssetName: String {
        switch self {
        case .ordinary(let type): "Type-" + type.rawValue
        case .stellar: "Type-stellar"
        }
    }

    fileprivate var artColor: Color {
        switch self {
        case .ordinary(let type): type.artColor
        case .stellar: .indigo
        }
    }
}

struct TypeIcon: View {
    private let kind: TeraKind
    private let size: CGFloat

    init(_ type: PokeType, size: CGFloat = 20) {
        self.init(tera: .ordinary(type), size: size)
    }

    init(tera: TeraKind, size: CGFloat = 20) {
        kind = tera
        self.size = size
    }

    static func stellar(size: CGFloat = 20) -> Self { Self(tera: .stellar, size: size) }

    var body: some View {
        Image(kind.typeAssetName)
            .renderingMode(.original)
            .resizable()
            .frame(width: size, height: size)
            .accessibilityLabel(kind.label)
    }
}

struct TypeBadge: View {
    private let kind: TeraKind
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .caption) private var iconSize: CGFloat = 18

    init(_ type: PokeType) { self.init(tera: .ordinary(type)) }
    init(tera: TeraKind) { kind = tera }
    static var stellar: Self { Self(tera: .stellar) }

    var body: some View {
        HStack(spacing: 4) {
            TypeIcon(tera: kind, size: iconSize).accessibilityHidden(true)
            Text(kind.label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 2)
        .padding(.leading, 2)
        .padding(.trailing, 7)
        .background(kind.artColor.opacity(scheme == .dark ? 0.24 : 0.13),
                    in: RoundedRectangle(cornerRadius: iconSize / 2 + 2))
    }
}

/// Keep primary and secondary types in catalogue order even when they wrap in a sidebar.
struct TypeBadges: View {
    private let types: [PokeType]

    init(_ types: [PokeType]) { self.types = types }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) { badges }
            VStack(alignment: .leading, spacing: 3) { badges }
        }
    }

    private var badges: some View {
        ForEach(types, id: \.self) { TypeBadge($0) }
    }
}

/// Native menus and pickers extract a title and an image from a Label.
struct TypeMenuLabel: View {
    private let kind: TeraKind

    init(_ type: PokeType) { self.init(tera: .ordinary(type)) }
    init(tera: TeraKind) { kind = tera }
    static var stellar: Self { Self(tera: .stellar) }

    var body: some View {
        Label(kind.label, image: kind.typeAssetName)
    }
}

#Preview("Type artwork") {
    List {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), alignment: .leading)], spacing: 10) {
            ForEach(PokeType.allCases, id: \.self) { TypeBadge($0) }
            TypeBadge.stellar
        }
        TypeBadges([.fighting, .psychic]).frame(width: 100, alignment: .leading)
        TypeBadges([.steel, .fairy]).environment(\.dynamicTypeSize, .accessibility3)
    }
}
