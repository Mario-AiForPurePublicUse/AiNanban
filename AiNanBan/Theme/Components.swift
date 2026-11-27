import SwiftUI

extension Theme {
    static let field = Color(light: 0xF3EDE4, dark: 0x2A231E)
    static let danger = Color(light: 0xB3261E, dark: 0xFF8A80)
}

/// A titled card that groups related controls. Used the same way in onboarding and Settings.
struct SetupCard<Content: View>: View {
    let title: String?
    let footer: String?
    @ViewBuilder let content: Content

    init(title: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Eyebrow(title).padding(.horizontal, 4)
            }
            VStack(alignment: .leading, spacing: 16) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .cardSurface()
            if let footer {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct FieldBox<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
            content
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.field, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}

struct TextInput: View {
    let title: String
    @Binding var text: String
    var prompt = ""
    var multiline = false

    var body: some View {
        FieldBox(title: title) {
            if multiline {
                TextField(prompt, text: $text, axis: .vertical)
                    .lineLimit(3...8)
            } else {
                TextField(prompt, text: $text)
            }
        }
    }
}

/// A row in a single- or multi-select list.
struct OptionRow: View {
    let title: String
    var subtitle: String?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                    if let subtitle {
                        Text(subtitle)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Theme.accent : Color.secondary.opacity(0.5))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct ToggleRow: View {
    let title: String
    var subtitle: String?
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body)
                if let subtitle {
                    Text(subtitle).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .tint(Theme.accent)
    }
}

struct StatusBadge: View {
    let text: String
    let color: Color

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(color.opacity(0.14), in: Capsule())
    }
}

struct InlineMessage: View {
    enum Kind { case error, info }

    let text: String
    var kind: Kind = .error

    var body: some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: kind == .error ? "exclamationmark.circle.fill" : "info.circle.fill")
        }
        .font(.footnote)
        .foregroundStyle(kind == .error ? Theme.danger : Color.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var fill: Color = Theme.accentFill

    func makeBody(configuration: Configuration) -> some View {
        PrimaryButtonBody(configuration: configuration, fill: fill)
    }

    private struct PrimaryButtonBody: View {
        let configuration: ButtonStyleConfiguration
        let fill: Color
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.headline)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(fill, in: Capsule())
                .opacity(isEnabled ? 1 : 0.4)
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
                .animation(.spring(duration: 0.25), value: configuration.isPressed)
        }
    }
}

struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.tint)
            .frame(minHeight: 44)
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

extension Theme {
    /// Fill behind white button text; darker than `accent` in dark mode so the text stays readable.
    static let accentFill = Color(light: 0xB4532A, dark: 0xB4532A)
    /// Fill behind white text on destructive buttons.
    static let dangerFill = Color(light: 0xB3261E, dark: 0xB3261E)
}

/// Title block used at the top of every onboarding step and sign-in screen.
struct ConversationalHeader: View {
    let title: String
    var subtitle: String?
    var orbMood: CompanionOrb.Mood = .calm
    /// The orb, title and subtitle arrive one after another instead of all at once.
    var animatesIn = false
    /// Seconds to wait before the first item appears, so a leaving screen can clear first.
    var animationDelay = 0.0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            CompanionOrb(mood: orbMood, size: 56)
                .frame(width: 70, height: 70, alignment: .leading)
                .staggeredAppear(0, after: animationDelay, from: 0.7, enabled: animatesIn)
            Text(title)
                .font(.system(.largeTitle, design: .serif, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
                .staggeredAppear(1, after: animationDelay, enabled: animatesIn)
            if let subtitle {
                Text(subtitle)
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .staggeredAppear(2, after: animationDelay, enabled: animatesIn)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Screen scaffold: scrolling content with a pinned action area at the bottom.
struct PinnedActionScreen<Content: View, Actions: View>: View {
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    var body: some View {
        ScrollView {
            content
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollIndicators(.hidden)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 4) {
                actions
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .padding(.bottom, 8)
            .background(.regularMaterial)
        }
    }
}
