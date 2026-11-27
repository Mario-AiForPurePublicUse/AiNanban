import SwiftUI
import UIKit

/// Warm, quiet palette. Every semantic color adapts to light and dark appearance.
enum Theme {
    static let background = Color(light: 0xF8F3EC, dark: 0x14110F)
    static let card = Color(light: 0xFFFFFF, dark: 0x1F1A16)
    static let accent = Color(light: 0xB4532A, dark: 0xF2A07B)
    static let available = Color(light: 0x2F7D5B, dark: 0x6BCB9B)
    static let busy = Color(light: 0xB7791F, dark: 0xF0B45A)
    static let standby = Color(light: 0x7D756C, dark: 0xA39A90)
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }

    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        })
    }
}

private struct CardSurface: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        content
            .background(Theme.card, in: shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.06)))
            .shadow(color: .black.opacity(0.05), radius: 14, y: 6)
    }
}

extension View {
    func cardSurface() -> some View {
        modifier(CardSurface())
    }
}

/// Small uppercase label that introduces a section.
struct Eyebrow: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .tracking(1.2)
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
    }
}
