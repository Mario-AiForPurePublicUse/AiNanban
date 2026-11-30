import SwiftUI

/// One message. Bubbles are solid so the text is always readable; glass is only used for the controls
/// that float above them.
struct MessageBubble: View {
    let message: ChatMessage
    let isLastAssistant: Bool
    let isReadingAloud: Bool
    let onRetry: () -> Void
    let onRegenerate: () -> Void
    let onReadAloud: () -> Void

    var body: some View {
        switch message.role {
        case .user: userBubble
        case .assistant: assistantBubble
        case .error: errorBubble
        case .notice: notice
        }
    }

    // MARK: Roles

    private var userBubble: some View {
        HStack {
            Spacer(minLength: 56)
            Text(message.text)
                .font(.body)
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Theme.accentFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .textSelection(.enabled)
                .contextMenu { copyButton }
                .accessibilityLabel("You said: \(message.text)")
        }
    }

    @ViewBuilder
    private var assistantBubble: some View {
        // A reply that was only a tool call has no words: its action card is the reply.
        if message.isStreaming || !message.text.isEmpty {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    if message.source == .demonstration {
                        Label("Demonstration", systemImage: "theatermasks")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    if message.isStreaming && message.text.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Thinking…").font(.subheadline).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .accessibilityLabel("The assistant is thinking")
                    } else {
                        Text(message.text)
                            .font(.body)
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.primary.opacity(0.06)) }
                            .textSelection(.enabled)
                            // While words are arriving, do not let VoiceOver chase every update.
                            .accessibilityLabel(message.isStreaming ? "The assistant is writing a reply" : "Assistant: \(message.text)")
                            .accessibilityValue(message.isStreaming ? "" : "")
                    }
                    if message.wasStopped {
                        Label("Stopped", systemImage: "stop.circle").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .contextMenu {
                    copyButton
                    if !message.isStreaming {
                        Button(isReadingAloud ? "Stop reading aloud" : "Read aloud", systemImage: isReadingAloud ? "speaker.slash" : "speaker.wave.2", action: onReadAloud)
                    }
                    if isLastAssistant && !message.isStreaming {
                        Button("Regenerate", systemImage: "arrow.clockwise", action: onRegenerate)
                    }
                }
                Spacer(minLength: 28)
            }
        }
    }

    private var errorBubble: some View {
        HStack {
            VStack(alignment: .leading, spacing: 8) {
                Label(message.text, systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try again", action: onRetry)
                    .buttonStyle(.bordered)
                    .tint(Theme.danger)
            }
            .padding(12)
            .background(Theme.danger.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            Spacer(minLength: 28)
        }
    }

    private var notice: some View {
        Text(message.text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
    }

    private var copyButton: some View {
        Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = message.text }
    }
}
