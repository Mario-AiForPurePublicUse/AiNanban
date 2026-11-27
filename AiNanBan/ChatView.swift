import SwiftUI

struct ChatView: View {
    let chat: ChatStore
    @Environment(IntelligenceStore.self) private var intelligence
    @State private var draft = ""
    @Environment(\.dismiss) private var dismiss

    private var canSend: Bool {
        intelligence.isReady && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !chat.isReplying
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
                .onChange(of: chat.messages.count) { scrollToEnd(proxy) }
                .onChange(of: chat.messages.last?.text) { scrollToEnd(proxy) }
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

    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        guard let last = chat.messages.last else { return }
        proxy.scrollTo(last.id, anchor: .bottom)
    }

    private var composer: some View {
        VStack(spacing: 8) {
            if !intelligence.isReady {
                IntelligenceStatusBanner()
            }
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Message", text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)

                if chat.isReplying {
                    Button(action: chat.stop) {
                        Image(systemName: "stop.circle.fill")
                            .font(.title)
                    }
                    .accessibilityLabel("Stop")
                } else {
                    Button(action: send) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title)
                    }
                    .disabled(!canSend)
                    .accessibilityLabel("Send")
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func send() {
        let text = draft
        draft = ""
        chat.send(text)
    }
}

private struct MessageRow: View {
    let message: ChatMessage

    var body: some View {
        HStack {
            if message.role == .user { Spacer(minLength: 40) }
            VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 4) {
                if message.isStreaming && message.text.isEmpty {
                    ProgressView().padding(10)
                } else {
                    Text(message.text)
                        .padding(10)
                        .foregroundStyle(foreground)
                        .background(background, in: RoundedRectangle(cornerRadius: 14))
                }
                if message.wasStopped {
                    Label("Stopped", systemImage: "stop.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if message.role != .user { Spacer(minLength: 40) }
        }
    }

    private var foreground: Color {
        switch message.role {
        case .user: .white
        case .assistant: .primary
        case .error: Theme.danger
        }
    }

    private var background: Color {
        switch message.role {
        case .user: Theme.accentFill
        case .assistant: Theme.card
        case .error: Theme.danger.opacity(0.12)
        }
    }
}
