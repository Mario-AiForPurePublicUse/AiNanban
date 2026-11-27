import SwiftUI

struct ChatView: View {
    let chat: ChatStore
    @State private var draft = ""
    @Environment(\.dismiss) private var dismiss

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !chat.isReplying
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(chat.messages) { message in
                            MessageRow(message: message)
                                .id(message.id)
                        }
                    }
                    .padding()
                }
                .onChange(of: chat.messages.count) {
                    guard let last = chat.messages.last else { return }
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
            .background(Theme.background)
            .safeAreaInset(edge: .bottom) { composer }
            .navigationTitle("AiNanBan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message", text: $draft, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.roundedBorder)

            Button(action: send) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title)
            }
            .disabled(!canSend)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func send() {
        let text = draft
        draft = ""
        Task { await chat.send(text) }
    }
}

private struct MessageRow: View {
    let message: ChatMessage

    var body: some View {
        HStack {
            if message.role == .user { Spacer(minLength: 40) }
            Text(message.text)
                .padding(10)
                .foregroundStyle(foreground)
                .background(background, in: RoundedRectangle(cornerRadius: 14))
            if message.role != .user { Spacer(minLength: 40) }
        }
    }

    private var foreground: Color {
        switch message.role {
        case .user: .white
        case .assistant: .primary
        case .error: .red
        }
    }

    private var background: Color {
        switch message.role {
        case .user: .accentColor
        case .assistant: Theme.card
        case .error: Color.red.opacity(0.12)
        }
    }
}

#Preview {
    ChatView(chat: ChatStore(driver: LocallyAIDriver()))
}
