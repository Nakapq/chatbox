import ChatboxCore
import SwiftUI

struct ChatsScreen: View {
    let state: AppState
    @State private var chats: [Conversation] = []
    @State private var path: [Conversation] = []
    @State private var showingNew = false
    @State private var showingAccount = false
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let error { ErrorNotice(message: error) }
                if loading && chats.isEmpty {
                    ProgressView("Loading chats")
                } else if chats.isEmpty && error == nil {
                    ContentUnavailableView("No conversations", systemImage: "bubble.left.and.bubble.right",
                                           description: Text("Tap + to start a direct message or a group chat."))
                }
                chatSection("Direct messages", kind: .direct)
                chatSection("Group chats", kind: .group)
            }
            .navigationTitle("Chats")
            .navigationDestination(for: Conversation.self) { ThreadScreen(state: state, conversation: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New conversation", systemImage: "square.and.pencil") { showingNew = true }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Account", systemImage: "person.crop.circle") { showingAccount = true }
                }
            }
            .task { await reload() }
            .refreshable { await reload() }
            .sheet(isPresented: $showingNew) {
                NewConversationScreen(state: state) { conversation in
                    if !chats.contains(where: { $0.id == conversation.id }) { chats.insert(conversation, at: 0) }
                    showingNew = false
                    path.append(conversation)
                }
            }
            .sheet(isPresented: $showingAccount) { AccountScreen(state: state) }
        }
    }

    @ViewBuilder
    private func chatSection(_ title: String, kind: Conversation.Kind) -> some View {
        let conversations = chats.filter { $0.kind == kind }
        if !conversations.isEmpty {
            Section(title) {
                ForEach(conversations) { chat in
                    NavigationLink(value: chat) {
                        Label(chat.name, systemImage: kind == .direct ? "person.crop.circle" : "person.2.circle")
                    }
                }
            }
        }
    }

    private func reload() async {
        defer { loading = false }
        do {
            chats = try await state.request { service, token in try await service.conversations(token: token) }
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = chatErrorText(error)
        }
    }
}

private struct AccountScreen: View {
    let state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var signingOut = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                if let user = state.session?.user {
                    LabeledContent("Username", value: "@\(user.username)")
                }
                if state.isDemo { Text("Demo session") }
                if let error { ErrorNotice(message: error) }
                Button(state.isDemo ? "Exit demo" : "Sign out", role: .destructive) {
                    signingOut = true
                    Task {
                        defer { signingOut = false }
                        do {
                            try await state.signOut()
                            dismiss()
                        } catch {
                            self.error = chatErrorText(error)
                        }
                    }
                }
                .disabled(signingOut)
            }
            .navigationTitle("Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

private struct NewConversationScreen: View {
    let state: AppState
    let onCreate: (Conversation) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var kind = Conversation.Kind.direct
    @State private var name = ""
    @State private var query = ""
    @State private var results: [Account] = []
    @State private var selected: [Account] = []
    @State private var status: String?
    @State private var error: String?
    @State private var searching = false
    @State private var saving = false

    private var canSearch: Bool {
        !searching && query.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3
    }

    private var canCreate: Bool {
        if saving { return false }
        if kind == .direct { return selected.count == 1 }
        return (2...20).contains(selected.count) && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Conversation type", selection: $kind) {
                    Text("Direct message").tag(Conversation.Kind.direct)
                    Text("Group chat").tag(Conversation.Kind.group)
                }
                .pickerStyle(.segmented)
                .onChange(of: kind) {
                    if kind == .direct { selected = Array(selected.prefix(1)) }
                    error = nil
                }

                if kind == .group { TextField("Group name", text: $name) }

                Section {
                    HStack {
                        TextField("Exact username", text: $query)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.search)
                            .onSubmit { if canSearch { findPeople() } }
                        Button("Find", action: findPeople).disabled(!canSearch)
                    }
                    if let status { Text(status).foregroundStyle(.secondary) }
                    ForEach(results) { person in
                        Button {
                            if kind == .direct { selected = [person] }
                            else if !selected.contains(person) && selected.count < 20 { selected.append(person) }
                        } label: {
                            HStack {
                                Text("@\(person.username)")
                                Spacer()
                                Image(systemName: selected.contains(person) ? "checkmark.circle.fill" : "plus.circle")
                            }
                        }
                        .accessibilityLabel("Add \(person.username)")
                        .disabled(selected.contains(person))
                    }
                } header: {
                    Text("Find people")
                } footer: {
                    if state.isDemo { Text("Try jules, avery, or rowan.") }
                }

                if !selected.isEmpty {
                    Section("Selected people") {
                        ForEach(selected) { person in
                            HStack {
                                Text("@\(person.username)")
                                Spacer()
                                Button("Remove \(person.username)", systemImage: "minus.circle") {
                                    selected.removeAll { $0.id == person.id }
                                }
                                .labelStyle(.iconOnly)
                            }
                        }
                    }
                }
                if let error { ErrorNotice(message: error) }
            }
            .navigationTitle("New conversation")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(saving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(kind == .direct ? "Open" : "Create", action: create).disabled(!canCreate)
                }
            }
        }
    }

    private func findPeople() {
        guard canSearch else { return }
        let username = query
        searching = true
        error = nil
        status = nil
        results = []
        Task {
            defer { searching = false }
            do {
                results = try await state.request { service, token in try await service.findPeople(username: username, token: token) }
                if results.isEmpty { status = "No person matches that username." }
            } catch {
                self.error = chatErrorText(error)
            }
        }
    }

    private func create() {
        guard canCreate else { return }
        let chosenKind = kind
        let chosenName = chosenKind == .group ? name : nil
        let ids = selected.map(\.id)
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                let conversation = try await state.request { service, token in
                    try await service.createConversation(kind: chosenKind, name: chosenName, participantIds: ids, token: token)
                }
                onCreate(conversation)
            } catch {
                self.error = chatErrorText(error)
            }
        }
    }
}
