import ChatboxCore
import SwiftUI

struct ServersScreen: View {
    let state: AppState
    @State private var servers: [ChatServer] = []
    @State private var path: [ChatServer] = []
    @State private var showingServerForm = false
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let error { ErrorNotice(message: error) }
                if loading && servers.isEmpty {
                    ProgressView("Loading servers")
                } else if servers.isEmpty && error == nil {
                    ContentUnavailableView("No servers", systemImage: "square.stack.3d.up",
                                           description: Text("Tap + to create a server or join with a code."))
                }
                ForEach(servers) { server in
                    NavigationLink(value: server) {
                        Label(server.name, systemImage: "square.grid.2x2")
                    }
                }
            }
            .navigationTitle("Servers")
            .navigationDestination(for: ChatServer.self) { ChannelList(state: state, server: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Create or join server", systemImage: "plus") { showingServerForm = true }
                }
            }
            .task { await reload() }
            .refreshable { await reload() }
            .sheet(isPresented: $showingServerForm) {
                ServerForm(state: state) { server in
                    if !servers.contains(where: { $0.id == server.id }) { servers.append(server) }
                    showingServerForm = false
                    path.append(server)
                }
            }
        }
    }

    private func reload() async {
        defer { loading = false }
        do {
            servers = try await state.request { service, token in try await service.servers(token: token) }
            error = nil
        } catch is CancellationError {
        } catch {
            self.error = chatErrorText(error)
        }
    }
}

private struct ServerForm: View {
    let state: AppState
    let onSave: (ChatServer) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var joining = false
    @State private var name = ""
    @State private var code = ""
    @State private var saving = false
    @State private var error: String?

    private var input: String { (joining ? code : name).trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Server action", selection: $joining) {
                    Text("Create server").tag(false)
                    Text("Join server").tag(true)
                }
                .pickerStyle(.segmented)
                .onChange(of: joining) { error = nil }

                if joining {
                    Section {
                        TextField("Join code", text: $code)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .font(.body.monospaced())
                    } footer: {
                        Text(state.isDemo ? "Try the demo code B017CAFE12345678." : "Ask the server owner for their 16-character code.")
                    }
                } else {
                    TextField("Server name", text: $name)
                }
                if let error { ErrorNotice(message: error) }
            }
            .navigationTitle("Add server")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(saving)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(joining ? "Join" : "Create", action: save)
                        .disabled(input.isEmpty || saving)
                }
            }
        }
    }

    private func save() {
        let value = input
        let joiningServer = joining
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                let server = try await state.request { service, token in
                    if joiningServer { return try await service.joinServer(code: value, token: token) }
                    return try await service.createServer(name: value, token: token)
                }
                onSave(server)
            } catch {
                self.error = chatErrorText(error)
            }
        }
    }
}

private struct ChannelList: View {
    let state: AppState
    let server: ChatServer
    @State private var channels: [Conversation] = []
    @State private var showingNewChannel = false
    @State private var channelName = ""
    @State private var saving = false
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        List {
            if let invite = server.inviteCode {
                Section("Join code") {
                    ShareLink(item: invite) {
                        HStack {
                            Text(invite).font(.callout.monospaced())
                            Spacer()
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                    .accessibilityLabel("Share join code \(invite)")
                }
            }
            Section("Text channels") {
                if loading && channels.isEmpty { ProgressView("Loading channels") }
                ForEach(channels) { channel in
                    NavigationLink {
                        ThreadScreen(state: state, conversation: channel)
                    } label: {
                        Label(channel.name, systemImage: "number")
                    }
                }
            }
        }
        .navigationTitle(server.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if server.isOwner {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Add channel", systemImage: "plus") {
                        channelName = ""
                        showingNewChannel = true
                    }
                    .disabled(saving)
                }
            }
        }
        .task { await reload() }
        .refreshable { await reload() }
        .alert("New text channel", isPresented: $showingNewChannel) {
            TextField("Channel name", text: $channelName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Add", action: addChannel).disabled(channelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("Use letters, numbers, and hyphens between words.")
        }
        .chatAlert($error)
    }

    private func reload() async {
        defer { loading = false }
        do {
            channels = try await state.request { service, token in try await service.channels(serverId: server.id, token: token) }
        } catch is CancellationError {
        } catch {
            self.error = chatErrorText(error)
        }
    }

    private func addChannel() {
        let name = channelName
        saving = true
        Task {
            defer { saving = false }
            do {
                let channel = try await state.request { service, token in
                    try await service.createChannel(name: name, serverId: server.id, token: token)
                }
                if !channels.contains(channel) { channels.append(channel) }
            } catch {
                self.error = chatErrorText(error)
            }
        }
    }
}
