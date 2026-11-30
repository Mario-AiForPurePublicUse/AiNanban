import SwiftUI

/// A text field that edits a local draft and saves it when the owner finishes (presses Return,
/// taps elsewhere or leaves the screen), instead of writing a file on every keystroke.
struct DraftTextInput: View {
    let title: String
    let value: String
    var prompt = ""
    var keyboard = UIKeyboardType.default
    let commit: (String) -> Void

    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        FieldBox(title: title) {
            TextField(prompt, text: $draft)
                .keyboardType(keyboard)
                .focused($isFocused)
                .onSubmit { commit(draft) }
        }
        .onAppear { draft = value }
        .onChange(of: value) { _, newValue in
            if !isFocused { draft = newValue }
        }
        .onChange(of: isFocused) { _, focused in
            if !focused { commit(draft) }
        }
        .onDisappear { commit(draft) }
    }
}

/// The owner's picture, or their initial when there is none.
struct AvatarView: View {
    let image: UIImage?
    let initial: String
    var size: CGFloat = 46

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Text(initial)
                    .font(.system(size: size * 0.42, weight: .semibold, design: .serif))
                    .foregroundStyle(Theme.accent)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Theme.accent.opacity(0.14))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

/// A tappable row inside a card, styled like the Settings list: title, optional icon and a chevron.
struct NavRowLabel: View {
    let title: String
    var symbol: String?

    var body: some View {
        HStack(spacing: 14) {
            if let symbol {
                Image(systemName: symbol).foregroundStyle(Theme.accent).frame(width: 28).accessibilityHidden(true)
            }
            Text(title).foregroundStyle(.primary)
            Spacer()
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}
