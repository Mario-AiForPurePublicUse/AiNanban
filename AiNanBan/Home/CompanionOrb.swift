import SwiftUI

/// The assistant's presence: a slowly shifting warm gradient sphere that breathes.
/// `mood` changes how it looks (ripples while on a call, muted on standby);
/// the motion itself is continuous and stops entirely under Reduce Motion.
struct CompanionOrb: View {
    enum Mood: Equatable {
        case calm, active, resting
    }

    let mood: Mood
    var size: CGFloat = 200

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            let t = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
            ZStack {
                halo(t: t)
                if mood == .active { ripples(t: t) }
                core(t: t)
            }
            .frame(width: size * 1.6, height: size * 1.6)
        }
        .frame(width: size * 1.2, height: size * 1.2)
        .saturation(mood == .resting ? 0.2 : 1)
        .opacity(mood == .resting ? 0.7 : 1)
        .animation(.smooth(duration: 0.8), value: mood)
        .accessibilityHidden(true)
    }

    private func halo(t: TimeInterval) -> some View {
        Circle()
            .fill(RadialGradient(
                colors: [Theme.accent.opacity(0.28), Theme.accent.opacity(0)],
                center: .center,
                startRadius: size * 0.35,
                endRadius: size * 0.8
            ))
            .frame(width: size * 1.6, height: size * 1.6)
            .scaleEffect(1 + 0.05 * sin(t * 2 * .pi / 6))
    }

    private func ripples(t: TimeInterval) -> some View {
        ZStack {
            ForEach(0..<2, id: \.self) { index in
                let phase = ((t / 2.8) + Double(index) * 0.5).truncatingRemainder(dividingBy: 1)
                Circle()
                    .strokeBorder(Theme.accent.opacity(0.35 * (1 - phase)), lineWidth: 1.5)
                    .frame(width: size, height: size)
                    .scaleEffect(1 + 0.45 * phase)
            }
        }
        .transition(.opacity)
    }

    private func core(t: TimeInterval) -> some View {
        let breathe: Double = 1 + 0.025 * sin(t * 2 * Double.pi / 5)
        let shadowRadius: CGFloat = size * 0.14
        let shadowOffset: CGFloat = size * 0.07
        let rim = Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 1)

        let sphere = MeshGradient(width: 3, height: 3, points: meshPoints(t: t), colors: Self.meshColors)
            .frame(width: size, height: size)
            .clipShape(Circle())

        return sphere
            .overlay(highlight)
            .overlay(rim)
            .shadow(color: Theme.accent.opacity(0.35), radius: shadowRadius, y: shadowOffset)
            .scaleEffect(breathe)
    }

    private var highlight: some View {
        Circle()
            .fill(RadialGradient(
                colors: [.white.opacity(0.5), .white.opacity(0)],
                center: .center,
                startRadius: 0,
                endRadius: size * 0.3
            ))
            .frame(width: size * 0.6, height: size * 0.6)
            .offset(x: -size * 0.2, y: -size * 0.24)
            .blur(radius: 6)
    }

    /// Corners stay fixed, edge points slide along their edge, the center drifts freely.
    private func meshPoints(t: TimeInterval) -> [SIMD2<Float>] {
        func wave(_ speed: Double, _ phase: Double, _ amplitude: Double) -> Float {
            Float(amplitude * sin(t * speed + phase))
        }
        let topMid = SIMD2<Float>(0.5 + wave(0.9, 0.0, 0.10), 0)
        let leftMid = SIMD2<Float>(0, 0.5 + wave(0.7, 1.3, 0.08))
        let center = SIMD2<Float>(0.5 + wave(0.6, 2.1, 0.14), 0.5 + wave(0.8, 0.4, 0.14))
        let rightMid = SIMD2<Float>(1, 0.5 + wave(0.5, 3.0, 0.08))
        let bottomMid = SIMD2<Float>(0.5 + wave(0.8, 4.2, 0.10), 1)

        return [
            SIMD2<Float>(0, 0), topMid, SIMD2<Float>(1, 0),
            leftMid, center, rightMid,
            SIMD2<Float>(0, 1), bottomMid, SIMD2<Float>(1, 1),
        ]
    }

    private static let meshColors: [Color] = [
        Color(hex: 0xFFE2C4), Color(hex: 0xFFC9A0), Color(hex: 0xF8B08A),
        Color(hex: 0xFFCDA8), Color(hex: 0xF59E7C), Color(hex: 0xE9808A),
        Color(hex: 0xF7A98C), Color(hex: 0xE4788A), Color(hex: 0xC65F8C),
    ]
}

/// The orb as a tappable control with its caption.
struct CompanionSection: View {
    let mood: CompanionOrb.Mood
    let assistantName: String
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 4) {
                CompanionOrb(mood: mood)
                Label("Tap to talk to \(assistantName)", systemImage: "waveform")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(OrbPressStyle())
        .accessibilityLabel("Talk to \(assistantName)")
        .accessibilityHint("Starts a conversation")
    }
}

private struct OrbPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(duration: 0.3), value: configuration.isPressed)
    }
}
