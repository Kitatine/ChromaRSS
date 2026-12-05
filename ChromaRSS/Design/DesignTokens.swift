import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

enum ChromaSpacing {
    static let xxs: CGFloat = 4
    static let xs: CGFloat = 8
    static let s: CGFloat = 12
    static let m: CGFloat = 16
    static let l: CGFloat = 20
    static let xl: CGFloat = 28
}

enum ChromaRadius {
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 22
    static let pill: CGFloat = 999
}

enum StreamLayoutMode: String, CaseIterable, Identifiable, Sendable {
    case magazine
    case cards
    case compact

    var id: String { rawValue }

    var title: String {
        switch self {
        case .magazine: "Magazine"
        case .cards: "Cards"
        case .compact: "Compact"
        }
    }

    var systemImage: String {
        switch self {
        case .magazine: "rectangle.grid.1x2"
        case .cards: "square.text.square"
        case .compact: "list.bullet"
        }
    }
}

enum ReaderTheme: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case sepia
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "System"
        case .light: "Paper"
        case .sepia: "Sepia"
        case .dark: "Midnight"
        }
    }

    var systemImage: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .sepia: "book.pages"
        case .dark: "moon.stars"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light, .sepia: .light
        case .dark: .dark
        }
    }

    var canvasColor: Color {
        switch self {
        case .system: ChromaPalette.systemCanvas
        case .light: Color(red: 0.953, green: 0.961, blue: 0.976)
        case .sepia: Color(red: 0.961, green: 0.937, blue: 0.894)
        case .dark: Color(red: 0.059, green: 0.067, blue: 0.090)
        }
    }

    var surfaceColor: Color {
        switch self {
        case .system: ChromaPalette.systemSurface
        case .light: .white
        case .sepia: Color(red: 0.984, green: 0.969, blue: 0.937)
        case .dark: Color(red: 0.098, green: 0.114, blue: 0.149)
        }
    }

    var elevatedColor: Color {
        switch self {
        case .system: ChromaPalette.systemElevated
        case .light: Color(red: 0.918, green: 0.929, blue: 0.953)
        case .sepia: Color(red: 0.929, green: 0.898, blue: 0.835)
        case .dark: Color(red: 0.137, green: 0.157, blue: 0.204)
        }
    }

    var borderColor: Color {
        switch self {
        case .system: Color.primary.opacity(0.08)
        case .light: Color.black.opacity(0.07)
        case .sepia: Color(red: 0.45, green: 0.36, blue: 0.24).opacity(0.16)
        case .dark: Color.white.opacity(0.09)
        }
    }
}

enum HeadlineDesign: String, CaseIterable, Identifiable, Sendable {
    case serif
    case sans

    var id: String { rawValue }

    var title: String {
        switch self {
        case .serif: "Editorial Serif"
        case .sans: "Modern Sans"
        }
    }

    var fontDesign: Font.Design {
        switch self {
        case .serif: .serif
        case .sans: .default
        }
    }
}

enum SurfaceStyle: String, CaseIterable, Identifiable, Sendable {
    case liquidGlass
    case frostedGlass
    case solid

    var id: String { rawValue }

    var title: String {
        switch self {
        case .liquidGlass: "Liquid Glass"
        case .frostedGlass: "Frosted Glass"
        case .solid: "Classic Solid"
        }
    }

    var subtitle: String {
        switch self {
        case .liquidGlass: "Refractive translucent glass"
        case .frostedGlass: "Soft matte blur"
        case .solid: "Opaque editorial cards"
        }
    }

    var systemImage: String {
        switch self {
        case .liquidGlass: "sparkles"
        case .frostedGlass: "rectangle.portrait.on.rectangle.portrait.angled"
        case .solid: "square.fill"
        }
    }
}

enum AccentStyle: String, CaseIterable, Identifiable, Sendable {
    case indigo
    case ocean
    case emerald
    case coral
    case plum

    var id: String { rawValue }

    var title: String {
        switch self {
        case .indigo: "Indigo"
        case .ocean: "Ocean"
        case .emerald: "Emerald"
        case .coral: "Coral"
        case .plum: "Plum"
        }
    }

    var color: Color {
        switch self {
        case .indigo: ChromaPalette.unreadIndigo
        case .ocean: ChromaPalette.teal
        case .emerald: ChromaPalette.emerald
        case .coral: ChromaPalette.coral
        case .plum: ChromaPalette.plum
        }
    }

    var secondaryColor: Color {
        switch self {
        case .indigo: Color(red: 0.38, green: 0.54, blue: 0.98)
        case .ocean: Color(red: 0.16, green: 0.75, blue: 0.84)
        case .emerald: Color(red: 0.24, green: 0.80, blue: 0.58)
        case .coral: Color(red: 0.96, green: 0.53, blue: 0.32)
        case .plum: Color(red: 0.72, green: 0.44, blue: 0.94)
        }
    }
}

enum ChromaPalette {
    static let unreadIndigo = Color(red: 0.231, green: 0.357, blue: 0.859)
    static let starAmber = Color(red: 0.945, green: 0.616, blue: 0.118)
    static let emerald = Color(red: 0.118, green: 0.635, blue: 0.435)
    static let coral = Color(red: 0.902, green: 0.322, blue: 0.298)
    static let teal = Color(red: 0.078, green: 0.569, blue: 0.663)
    static let plum = Color(red: 0.506, green: 0.294, blue: 0.788)

    static let heroGradient = LinearGradient(
        colors: [
            Color(red: 0.176, green: 0.259, blue: 0.722),
            Color(red: 0.275, green: 0.435, blue: 0.918)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let monogramPairs: [(Color, Color)] = [
        (Color(red: 0.23, green: 0.36, blue: 0.86), Color(red: 0.36, green: 0.51, blue: 0.96)),
        (Color(red: 0.08, green: 0.57, blue: 0.66), Color(red: 0.15, green: 0.72, blue: 0.76)),
        (Color(red: 0.85, green: 0.33, blue: 0.27), Color(red: 0.95, green: 0.49, blue: 0.34)),
        (Color(red: 0.48, green: 0.28, blue: 0.77), Color(red: 0.65, green: 0.42, blue: 0.91)),
        (Color(red: 0.13, green: 0.61, blue: 0.43), Color(red: 0.22, green: 0.76, blue: 0.56)),
        (Color(red: 0.82, green: 0.52, blue: 0.12), Color(red: 0.95, green: 0.68, blue: 0.24))
    ]

    static func gradientColors(for seed: String) -> (Color, Color) {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in seed.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return monogramPairs[Int(hash % UInt64(monogramPairs.count))]
    }

    static var systemCanvas: Color {
        #if os(iOS)
        Color(uiColor: .systemGroupedBackground)
        #else
        Color(nsColor: .underPageBackgroundColor)
        #endif
    }

    static var systemSurface: Color {
        #if os(iOS)
        Color(uiColor: .secondarySystemGroupedBackground)
        #else
        Color(nsColor: .controlBackgroundColor)
        #endif
    }

    static var systemElevated: Color {
        #if os(iOS)
        Color(uiColor: .tertiarySystemGroupedBackground)
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }
}

extension EnvironmentValues {
    @Entry var chromaTheme: ReaderTheme = .system
    @Entry var chromaHeadlineDesign: HeadlineDesign = .serif
    @Entry var chromaSurfaceStyle: SurfaceStyle = .liquidGlass
    @Entry var chromaAccent: AccentStyle = .indigo
}

struct ChromaCanvasBackground: View {
    @Environment(\.chromaTheme) private var theme
    @Environment(\.chromaSurfaceStyle) private var surfaceStyle
    @Environment(\.chromaAccent) private var accent
    @Environment(\.colorScheme) private var systemColorScheme

    private var isDark: Bool {
        theme == .dark || (theme == .system && systemColorScheme == .dark)
    }

    var body: some View {
        ZStack {
            theme.canvasColor
            if surfaceStyle != .solid {
                let primaryOpacity = surfaceStyle == .liquidGlass ? (isDark ? 0.30 : 0.22) : (isDark ? 0.18 : 0.12)
                let secondaryOpacity = surfaceStyle == .liquidGlass ? (isDark ? 0.24 : 0.18) : (isDark ? 0.14 : 0.10)
                GeometryReader { proxy in
                    let w = max(proxy.size.width, 320)
                    let h = max(proxy.size.height, 480)
                    ZStack {
                        Circle()
                            .fill(accent.color.opacity(primaryOpacity))
                            .frame(width: w * 0.85, height: w * 0.85)
                            .blur(radius: 75)
                            .position(x: w * 0.15, y: h * 0.12)

                        Circle()
                            .fill(accent.secondaryColor.opacity(secondaryOpacity))
                            .frame(width: w * 0.78, height: w * 0.78)
                            .blur(radius: 80)
                            .position(x: w * 0.88, y: h * 0.38)

                        Circle()
                            .fill(ChromaPalette.plum.opacity(secondaryOpacity * 0.85))
                            .frame(width: w * 0.72, height: w * 0.72)
                            .blur(radius: 85)
                            .position(x: w * 0.28, y: h * 0.84)
                    }
                }
                .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
    }
}

private struct ChromaCardSurfaceModifier: ViewModifier {
    let theme: ReaderTheme
    let cornerRadius: CGFloat
    let isSelected: Bool

    @Environment(\.chromaSurfaceStyle) private var surfaceStyle
    @Environment(\.chromaAccent) private var accent
    @Environment(\.colorScheme) private var systemColorScheme

    private var isDark: Bool {
        theme == .dark || (theme == .system && systemColorScheme == .dark)
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        switch surfaceStyle {
        case .solid:
            content
                .background(isSelected ? accent.color.opacity(0.10) : theme.surfaceColor, in: shape)
                .overlay(
                    shape.strokeBorder(isSelected ? accent.color.opacity(0.65) : theme.borderColor,
                                       lineWidth: isSelected ? 1.5 : 1)
                )
                .shadow(color: Color.black.opacity(isDark ? 0.25 : 0.045), radius: 8, y: 3)

        case .frostedGlass:
            content
                .background(.regularMaterial, in: shape)
                .background(
                    (isSelected ? accent.color.opacity(0.12) : theme.surfaceColor.opacity(isDark ? 0.24 : 0.32)),
                    in: shape
                )
                .overlay(
                    shape.strokeBorder(
                        isSelected
                            ? AnyShapeStyle(accent.color.opacity(0.75))
                            : AnyShapeStyle(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(isDark ? 0.28 : 0.65),
                                        Color.white.opacity(isDark ? 0.06 : 0.16)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            ),
                        lineWidth: isSelected ? 1.5 : 1
                    )
                )
                .shadow(color: Color.black.opacity(isDark ? 0.30 : 0.06), radius: 10, y: 4)

        case .liquidGlass:
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay {
                    shape.fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(isDark ? 0.11 : 0.42),
                                (isSelected ? accent.color.opacity(0.16) : accent.color.opacity(0.05)),
                                Color.clear
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .allowsHitTesting(false)
                }
                .overlay(
                    shape.strokeBorder(
                        isSelected
                            ? AnyShapeStyle(accent.color.opacity(0.85))
                            : AnyShapeStyle(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(isDark ? 0.48 : 0.88),
                                        accent.color.opacity(0.32),
                                        Color.white.opacity(isDark ? 0.12 : 0.28)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            ),
                        lineWidth: isSelected ? 1.6 : 1.2
                    )
                )
                .shadow(color: Color.black.opacity(isDark ? 0.36 : 0.08), radius: 14, y: 6)
        }
    }
}

private struct ChromaPillSurfaceModifier: ViewModifier {
    let theme: ReaderTheme
    let isSelected: Bool

    @Environment(\.chromaSurfaceStyle) private var surfaceStyle
    @Environment(\.chromaAccent) private var accent
    @Environment(\.colorScheme) private var systemColorScheme

    private var isDark: Bool {
        theme == .dark || (theme == .system && systemColorScheme == .dark)
    }

    func body(content: Content) -> some View {
        if isSelected {
            content
                .foregroundStyle(.white)
                .background(accent.color.gradient, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color.white.opacity(surfaceStyle == .solid ? 0 : 0.32), lineWidth: 1)
                )
                .shadow(color: accent.color.opacity(surfaceStyle == .solid ? 0.18 : 0.32), radius: 6, y: 2)
        } else if surfaceStyle == .solid {
            content
                .foregroundStyle(.primary)
                .background(theme.surfaceColor, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(theme.borderColor, lineWidth: 1)
                )
        } else {
            content
                .foregroundStyle(.primary)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(isDark ? 0.36 : 0.78),
                                    Color.white.opacity(isDark ? 0.08 : 0.20)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                )
        }
    }
}

extension View {
    func chromaCanvasBackground() -> some View {
        background { ChromaCanvasBackground() }
    }

    func chromaCardSurface(theme: ReaderTheme, cornerRadius: CGFloat = ChromaRadius.l, isSelected: Bool = false) -> some View {
        modifier(ChromaCardSurfaceModifier(theme: theme, cornerRadius: cornerRadius, isSelected: isSelected))
    }

    func chromaPillSurface(theme: ReaderTheme, isSelected: Bool) -> some View {
        modifier(ChromaPillSurfaceModifier(theme: theme, isSelected: isSelected))
    }
}
