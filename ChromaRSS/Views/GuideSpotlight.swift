import SwiftUI

/// Only the current action contributes an anchor. The real control continues to handle
/// input, including selection handles, long presses and the drawer's drag gestures.
private struct GuideAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        if let next = nextValue() { value = next }
    }
}

struct GuideCue {
    var message: String
    var symbol = "hand.tap"
    var detail: String?
    var shade = 0.6
    var prefersAbove = false
    var emphasized = false
    var alternative: String?
    var perform: (() -> Void)?
}

extension View {
    func guideFocus(_ active: Bool, outline: Bool = true) -> some View {
        anchorPreference(key: GuideAnchor.self, value: .bounds) { active ? $0 : nil }
            // Keep a local outline in sheets and drawer even without a spotlight host.
            .overlay {
                if active && outline {
                    RoundedRectangle(cornerRadius: ChromaRadius.m)
                        .stroke(Color.accentColor, lineWidth: 2)
                        .padding(-2)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }
            }
            .accessibilitySortPriority(active ? 1 : 0)
    }

    func guideSpotlight(_ cue: GuideCue?) -> some View {
        overlayPreferenceValue(GuideAnchor.self) { anchor in
            if let anchor, let cue {
                GeometryReader { geo in
                    let target = geo[anchor]
                    let visible = target.intersection(CGRect(origin: .zero, size: geo.size))
                    if visible.width > 1, visible.height > 1 {
                        GuideSpotlight(cue: cue, target: visible, size: geo.size)
                    }
                }
            }
        }
    }
}

private struct GuideSpotlight: View {
    let cue: GuideCue
    let target: CGRect
    let size: CGSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var ripple = false

    private var accent: Color { Color(red: 0.23, green: 0.32, blue: 0.84) }
    private var ink: Color { Color(red: 0.08, green: 0.12, blue: 0.26) }
    private var bubbleColor: Color { cue.emphasized ? accent : ink }

    var body: some View {
        let rect = target.insetBy(dx: -3, dy: -3)
        let radius = min(18, rect.height * 0.5)
        let hole = Path(roundedRect: rect, cornerRadius: radius)
        ZStack(alignment: .topLeading) {
            Path { path in
                path.addRect(CGRect(origin: .zero, size: size))
                path.addPath(hole)
            }
            .fill(Color(red: 0.03, green: 0.07, blue: 0.18).opacity(cue.shade),
                  style: FillStyle(eoFill: true))
            .allowsHitTesting(false)

            Group {
                hole.stroke(accent.opacity(0.26), lineWidth: 10)
                hole.stroke(cue.shade > 0.45 ? Color(red: 0.58, green: 0.69, blue: 1) : accent, lineWidth: 5)
                hole.stroke(.white, lineWidth: 2)
                if cue.emphasized && !reduceMotion {
                    Path(roundedRect: rect.insetBy(dx: -6, dy: -6), cornerRadius: radius + 5)
                        .stroke(Color.white.opacity(ripple ? 0 : 0.75), lineWidth: 3)
                        .animation(.easeOut(duration: 1.4).repeatCount(3, autoreverses: false), value: ripple)
                        .onAppear { ripple = true }
                }
            }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
            if !cue.message.isEmpty { callout(rect) }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    @ViewBuilder private func callout(_ rect: CGRect) -> some View {
        let spaceBelow = size.height - rect.maxY
        let minRoom: CGFloat = typeSize.isAccessibilitySize ? 180 : (cue.alternative != nil ? 110 : 88)
        let above = (cue.prefersAbove && rect.minY > minRoom)
            || (spaceBelow < minRoom && rect.minY > spaceBelow)
        let width = max(1, min(size.width - 24, typeSize.isAccessibilitySize ? size.width : 272))
        let x = max(12, min(rect.midX - width / 2, size.width - width - 12))
        let y = above ? rect.minY - 18 : rect.maxY + 18
        let point = max(x + 17, min(x + width - 17, rect.midX))

        Path { path in
            path.move(to: CGPoint(x: point - 10, y: y + (above ? -1 : 1)))
            path.addLine(to: CGPoint(x: point, y: y + (above ? 9 : -9)))
            path.addLine(to: CGPoint(x: point + 10, y: y + (above ? -1 : 1)))
            path.closeSubpath()
        }
        .fill(bubbleColor)
        .allowsHitTesting(false)

        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: cue.symbol).accessibilityHidden(true)
                Text(cue.message)
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .allowsHitTesting(false)
            if let detail = cue.detail {
                Text(detail).font(.caption).padding(.leading, 28)
                    .allowsHitTesting(false)
            }
            if let title = cue.alternative, let action = cue.perform {
                Button(action: action) {
                    Text(title).underline()
                        .font(.footnote.weight(.medium))
                        .padding(.leading, 28)
                        .frame(minHeight: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilitySortPriority(1)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 15)
        .padding(.top, 13)
        .padding(.bottom, cue.alternative == nil ? 13 : 5)
        .frame(width: width)
        .fixedSize(horizontal: false, vertical: true)
        .background(bubbleColor, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.14), radius: 9, y: 3)
        .allowsHitTesting(cue.perform != nil)
        .frame(width: size.width, height: size.height, alignment: above ? .bottomLeading : .topLeading)
        .offset(x: x, y: above ? y - size.height : y)
    }
}
