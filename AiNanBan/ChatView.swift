import SwiftUI

/// The text conversation with the assistant. Controls and navigation float on glass; messages stay
/// on solid, readable surfaces.
struct ChatView: View {
    let chat: ChatStore

    @Environment(IntelligenceStore.self) private var intelligence
    @Environment(AssistantStore.self) private var assistant
    @Environment(SecretaryStore.self) private var secretary
    @Environment(VoiceConversation.self) private var voice
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var position = ScrollPosition(edge: .bottom)
    @State private var isNearBottom = true
    @State private var showsHistory = false
    @FocusState private var composerFocused: Bool

    private var assistantName: String {
        let name = assistant.value.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "AiNanBan" : name
    }

    private var canSend: Bool {
        intelligence.canConverse && !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !chat.isReplying
    }

    var body: some View {
        NavigationStack {
            transcript
                .background(Theme.background)
                .safeAreaInset(edge: .top, spacing: 0) { banner }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if voice.showsPanel { VoicePanel(voice: voice) } else { composer }
                }
                .overlay(alignment: .bottomTrailing) { scrollToLatest }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
        }
        .sheet(isPresented: $showsHistory) { ConversationListView(chat: chat) }
        .onAppear { chat.restoreLatest() }
        // The microphone and the voice never outlive the conversation screen.
        .onDisappear {
            voice.end()
            voice.stopReadingAloud()
        }
    }

    // MARK: Transcript

    private var transcript: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if chat.messages.isEmpty {
                    EmptyConversation(assistantName: assistantName, isAvailable: intelligence.canConverse, onSuggest: { chat.draft = $0; composerFocused = true })
                }
                ForEach(Array(chat.messages.enumerated()), id: \.element.id) { index, message in
                    if showsTimestamp(before: index) {
                        Text(chat.messages[index].createdAt.formatted(.relative(presentation: .named, unitsStyle: .wide)).capitalizedFirst)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 14)
                            .padding(.bottom, 6)
                            .accessibilityHidden(true)
                    }
                    MessageBubble(
                        message: message,
                        isLastAssistant: index == chat.messages.lastIndex(where: { $0.role == .assistant }),
                        isReadingAloud: voice.isReadingAloud,
                        onRetry: chat.retry, onRegenerate: chat.regenerate,
                        onReadAloud: { voice.isReadingAloud ? voice.stopReadingAloud() : voice.readAloud(message.text) }
                    )
                    .padding(.top, isGrouped(index) ? 4 : 12)
                    .id(message.id)
                    ForEach(message.actionIDs, id: \.self) { actionID in
                        ActionCardView(actionID: actionID) { chat.draft = $0; composerFocused = true }
                            .padding(.top, 6)
                            .padding(.trailing, 28)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom)
        .scrollDismissesKeyboard(.interactively)
        // Follow a streaming answer only while the owner is already reading the end of it.
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentSize.height - geometry.visibleRect.maxY < 120
        } action: { _, nearBottom in
            isNearBottom = nearBottom
        }
        .onChange(of: chat.messages.last?.text) { followIfNearBottom() }
        .onChange(of: chat.messages.last?.actionIDs.count) { followIfNearBottom() }
        .onChange(of: chat.messages.count) { _, _ in
            if chat.messages.last?.role == .user { scrollToEnd() } else { followIfNearBottom() }
        }
    }

    private func followIfNearBottom() {
        if isNearBottom { position.scrollTo(edge: .bottom) }
    }

    private func scrollToEnd() {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { position.scrollTo(edge: .bottom) }
    }

    private func showsTimestamp(before index: Int) -> Bool {
        guard index > 0 else { return false }
        return chat.messages[index].createdAt.timeIntervalSince(chat.messages[index - 1].createdAt) > 20 * 60
    }

    private func isGrouped(_ index: Int) -> Bool {
        guard index > 0, !showsTimestamp(before: index) else { return false }
        return chat.messages[index].role == chat.messages[index - 1].role && chat.messages[index - 1].actionIDs.isEmpty
    }

    // MARK: Controls

    @ViewBuilder
    private var scrollToLatest: some View {
        if !isNearBottom, !chat.messages.isEmpty {
            FloatingIconButton(systemName: "arrow.down", label: "Scroll to the latest message", action: scrollToEnd)
                .padding(.trailing, 16)
                .padding(.bottom, 84)
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
        }
    }

    private var composer: some View {
        GlassGroup(spacing: 10) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField(dynamicTypeSize.isAccessibilitySize ? "Message" : "Message \(assistantName)", text: Bindable(chat).draft, axis: .vertical)
                    .lineLimit(1...6)
                    .focused($composerFocused)
                    .padding(.vertical, 12)
                    .padding(.leading, 6)
                    .accessibilityLabel("Message")

                if chat.isReplying {
                    Button(action: chat.stop) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(Theme.accentFill, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop generating")
                } else if chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button(action: voice.begin) {
                        Image(systemName: "waveform")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(intelligence.canConverse ? Theme.accentFill : Theme.standby.opacity(0.5), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!intelligence.canConverse)
                    .accessibilityLabel("Talk with \(assistantName)")
                    .accessibilityHint("Starts a voice conversation. The microphone is on only until you end it.")
                } else {
                    Button(action: send) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(canSend ? Theme.accentFill : Theme.standby.opacity(0.5), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSend)
                    .accessibilityLabel("Send")
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 5)
            .padding(.vertical, 5)
            .floatingSurface(in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private var banner: some View {
        if case .demonstration = intelligence.phase {
            // Always visible, so it must not grow with the text size until it covers the conversation.
            Label("Demonstration: scripted replies, sample data", systemImage: "theatermasks")
                .font(.footnote)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Theme.card)
                .accessibilityLabel("Demonstration mode: replies are scripted, not from a language model, and actions use sample data")
        } else if !intelligence.canConverse {
            IntelligenceStatusBanner()
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Theme.card)
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            HStack(spacing: 8) {
                CompanionOrb(mood: chat.isReplying ? .active : .calm, size: 24)
                    .frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 0) {
                    Text(assistantName).font(.subheadline.weight(.semibold))
                    Text(statusText).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(assistantName), \(statusText)")
        }
        ToolbarItem(placement: .topBarLeading) {
            Menu {
                Button("New conversation", systemImage: "square.and.pencil") { chat.newConversation() }
                Button("Conversations", systemImage: "clock.arrow.circlepath") { showsHistory = true }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("Conversations")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button("Done") { dismiss() }
        }
    }

    private var statusText: String {
        if chat.isReplying { return "Writing…" }
        switch intelligence.phase {
        case .ready: return "On this iPhone"
        case .demonstration: return "Demonstration mode"
        case .checking, .verifying, .loading, .testing: return "Getting ready…"
        case .downloading, .waitingForWiFi, .paused: return "Setting up"
        case .runtimeUnavailable, .unsupported: return "Not available"
        case .needsConfirmation: return "Not installed"
        case .failed: return "Needs attention"
        }
    }

    private func send() {
        let text = chat.draft
        chat.draft = ""
        isNearBottom = true
        chat.send(text)
    }
}

// MARK: - Empty state

private struct EmptyConversation: View {
    let assistantName: String
    let isAvailable: Bool
    let onSuggest: (String) -> Void

    private let suggestions = [
        "What's on my calendar tomorrow?",
        "Find a free 30 minutes this week",
        "Remind me to call the bank at 9",
    ]

    var body: some View {
        VStack(spacing: 16) {
            CompanionOrb(mood: .calm, size: 90)
                .frame(width: 108, height: 108)
            Text(isAvailable ? "How can I help?" : "\(assistantName) isn't ready yet")
                .font(.title3.weight(.semibold))
            if isAvailable {
                VStack(spacing: 8) {
                    ForEach(suggestions, id: \.self) { suggestion in
                        Button { onSuggest(suggestion) } label: {
                            Text(suggestion)
                                .font(.subheadline)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .padding(.horizontal, 12)
                                .background(Theme.card, in: Capsule())
                                .overlay { Capsule().strokeBorder(Color.primary.opacity(0.08)) }
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                Text("Open Settings → Local Intelligence to see what's needed.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.top, 48)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity)
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
