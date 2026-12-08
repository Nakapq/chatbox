import ChatboxCore
import SwiftUI

struct ThreadScreen: View {
    let state: AppState
    let conversation: Conversation

    @State private var messages: [ChatMessage] = []
    @State private var draft = ""
    @State private var pendingSend: (body: String, id: UUID)?
    @State private var sending = false
    @State private var syncing = false
    @State private var loadingEarlier = false
    @State private var latestSyncedID: Int?
    @State private var hasEarlier = false
    @State private var syncError: String?
    @State private var actionError: String?

    private var textToSend: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if hasEarlier {
                        Button("Earlier messages") { Task { await loadEarlier() } }
                            .frame(maxWidth: .infinity)
                            .disabled(loadingEarlier)
                    }
                    if messages.isEmpty && latestSyncedID != nil {
                        ContentUnavailableView("No messages", systemImage: "bubble.left",
                                               description: Text("Send the first message to start the conversation."))
                    }
                    if messages.isEmpty && latestSyncedID == nil && syncError == nil {
                        ProgressView("Loading messages").frame(maxWidth: .infinity)
                    }
                    ForEach(messages) { message in
                        MessageRow(message: message, own: message.authorId == state.session?.user.id)
                            .id(message.id)
                    }
                }
                .padding(16)
                .padding(.bottom, 8)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: messages.last?.id) { _, id in
                if let id { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .bottom) } }
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .safeAreaInset(edge: .bottom, spacing: 0) { composer }
        .navigationTitle(conversation.kind == .channel ? "# \(conversation.name)" : conversation.name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await poll() }
        .chatAlert($actionError)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let syncError { ErrorNotice(message: syncError) }
            HStack(alignment: .bottom, spacing: 10) {
                TextField("Message", text: $draft, axis: .vertical)
                    .lineLimit(1...4)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(Color(uiColor: .secondarySystemFill), in: RoundedRectangle(cornerRadius: 14))
                Button(action: send) {
                    if sending {
                        ProgressView().frame(width: 44, height: 44)
                    } else {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 33))
                            .frame(width: 44, height: 44)
                    }
                }
                .accessibilityLabel("Send message")
                .disabled(sending || textToSend.isEmpty || textToSend.utf16.count > 2000)
            }
            if textToSend.utf16.count > 2000 {
                Text("Messages can contain up to 2,000 characters.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 14)
        .background(.regularMaterial)
    }

    private func poll() async {
        while !Task.isCancelled {
            await syncMessages()
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
        }
    }

    private func syncMessages() async {
        guard !syncing else { return }
        syncing = true
        defer { syncing = false }
        do {
            var hasMore = false
            repeat {
                let previous = latestSyncedID
                let cursor = previous.map(MessageCursor.after)
                let page = try await state.request { service, token in
                    try await service.messages(conversationId: conversation.id, cursor: cursor, token: token)
                }
                guard !Task.isCancelled else { return }
                if previous == nil { hasEarlier = page.hasMore }
                merge(page.messages)
                latestSyncedID = page.messages.last?.id ?? previous ?? 0
                hasMore = previous != nil && page.hasMore
            } while hasMore && !Task.isCancelled
            syncError = nil
        } catch {
            if !Task.isCancelled { syncError = chatErrorText(error) }
        }
    }

    private func loadEarlier() async {
        guard let oldest = messages.first?.id, !loadingEarlier else { return }
        loadingEarlier = true
        defer { loadingEarlier = false }
        do {
            let page = try await state.request { service, token in
                try await service.messages(conversationId: conversation.id, cursor: .before(oldest), token: token)
            }
            merge(page.messages)
            hasEarlier = page.hasMore
        } catch {
            actionError = chatErrorText(error)
        }
    }

    private func send() {
        let body = textToSend
        let sentDraft = draft
        let requestId = if let pendingSend, pendingSend.body == body { pendingSend.id } else { UUID() }
        pendingSend = (body, requestId)
        sending = true
        Task {
            defer { sending = false }
            do {
                let message = try await state.request { service, token in
                    try await service.sendMessage(body: body, conversationId: conversation.id, requestId: requestId, token: token)
                }
                pendingSend = nil
                if draft == sentDraft { draft = "" }
                merge([message])
                await syncMessages()
            } catch {
                actionError = chatErrorText(error)
            }
        }
    }

    private func merge(_ incoming: [ChatMessage]) {
        let seen = Set(messages.map(\.id))
        messages.append(contentsOf: incoming.filter { !seen.contains($0.id) })
        messages.sort { $0.id < $1.id }
    }
}

private struct MessageRow: View {
    let message: ChatMessage
    let own: Bool

    var body: some View {
        HStack {
            if own { Spacer(minLength: 28) }
            VStack(alignment: own ? .trailing : .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(own ? "You" : "@\(message.authorUsername)").fontWeight(.semibold)
                    if let date = message.sentDate { Text(date, style: .time) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Text(message.body)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(own ? Color.accentColor.opacity(0.16) : Color(uiColor: .secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 12))
            }
            if !own { Spacer(minLength: 28) }
        }
        .accessibilityElement(children: .combine)
    }
}
