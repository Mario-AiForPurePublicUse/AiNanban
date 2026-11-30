import SwiftUI

/// Review and delete saved conversations.
struct ConversationListView: View {
    let chat: ChatStore
    @Environment(ConversationStore.self) private var conversations
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDeleteAll = false

    var body: some View {
        NavigationStack {
            Group {
                if conversations.conversations.isEmpty {
                    ContentUnavailableView("No saved conversations", systemImage: "bubble.left.and.bubble.right",
                                           description: Text("Conversations you have with the assistant are kept here on this iPhone, according to your Privacy and data settings."))
                } else {
                    List {
                        ForEach(conversations.conversations) { conversation in
                            Button {
                                chat.open(conversation)
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(conversation.title).font(.body).foregroundStyle(.primary).lineLimit(1)
                                    Text("\(conversation.messages.count) messages · \(conversation.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                .frame(minHeight: 44, alignment: .leading)
                            }
                            .listRowBackground(Theme.card)
                            .swipeActions {
                                Button("Delete", role: .destructive) { chat.deleteConversation(conversation.id) }
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(Theme.background)
            .navigationTitle("Conversations")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !conversations.conversations.isEmpty {
                        Button("Delete all", role: .destructive) { confirmDeleteAll = true }
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .confirmationDialog("Delete every saved conversation?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
                Button("Delete all", role: .destructive) {
                    chat.newConversation()
                    conversations.deleteAll()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This can't be undone. Your memory and the Activity Center are not affected.")
            }
        }
    }
}
