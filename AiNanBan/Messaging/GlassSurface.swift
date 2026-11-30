import SwiftUI

/// A floating control surface: native Liquid Glass on iOS 26 and later, a system material on iOS 18
/// to 25, and a solid, bordered surface when the owner has turned on Reduce Transparency, because
/// translucency can make controls hard to read.
///
/// Used for controls and navigation layers that float above content (the composer, the scroll-to-latest
/// button), never for message bubbles, so what is being read stays readable. Controls that the system
/// already styles, such as navigation bar items, get no extra effect.
struct FloatingSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    let interactive: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let style = FloatingSurfaceStyle.resolve(reduceTransparency: reduceTransparency, glassAvailable: FloatingSurfaceStyle.systemHasGlass)
        if style == .solid {
            content
                .background(Theme.card, in: shape)
                .overlay { shape.strokeBorder(Color.primary.opacity(0.18), lineWidth: 1) }
        } else if #available(iOS 26.0, *), style == .glass {
            content.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .overlay { shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 1) }
        }
    }
}

/// Which look a floating surface gets. Kept apart from the view so the rule can be tested.
enum FloatingSurfaceStyle: Equatable {
    case solid, glass, material

    static var systemHasGlass: Bool {
        if #available(iOS 26.0, *) { true } else { false }
    }

    /// Reduce Transparency always wins: a solid, bordered surface. Otherwise glass where the system has it.
    static func resolve(reduceTransparency: Bool, glassAvailable: Bool) -> FloatingSurfaceStyle {
        if reduceTransparency { return .solid }
        return glassAvailable ? .glass : .material
    }
}

extension View {
    func floatingSurface<S: InsettableShape>(in shape: S, interactive: Bool = false) -> some View {
        modifier(FloatingSurface(shape: shape, interactive: interactive))
    }
}

/// Lets nearby glass elements blend and morph together on iOS 26 and later. A plain container elsewhere.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder let content: Content

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// A round icon button on a floating surface, at least 44 points square.
struct FloatingIconButton: View {
    let systemName: String
    let label: String
    var tint: Color = .primary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.body.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .floatingSurface(in: Circle(), interactive: true)
        .accessibilityLabel(label)
    }
}
