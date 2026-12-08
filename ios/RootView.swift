import SwiftUI

struct RootView: View {
    let state: AppState

    var body: some View {
        Group {
            if state.restoring {
                ProgressView("Opening Chatbox")
            } else if let session = state.session {
                TabView {
                    ChatsScreen(state: state)
                        .tabItem { Label("Chats", systemImage: "bubble.left.and.bubble.right") }
                    ServersScreen(state: state)
                        .tabItem { Label("Servers", systemImage: "square.stack.3d.up") }
                }
                .id(session.token)
            } else {
                SignInScreen(state: state)
            }
        }
        .task { await state.restore() }
    }
}

private struct SignInScreen: View {
    let state: AppState
    @State private var registering = false
    @State private var username = ""
    @State private var password = ""
    @State private var submitting = false
    @State private var error: String?
    @State private var showingServerAddress = false
    @State private var serverAddress = ""
    @State private var serverError: String?

    private var canSubmit: Bool {
        !submitting && username.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3 && password.utf16.count >= 8
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    Image(systemName: "bubble.left.and.bubble.right.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(14)
                        .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 16))
                        .accessibilityHidden(true)
                    Text("Chatbox")
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                }

                Picker("Account action", selection: $registering) {
                    Text("Sign in").tag(false)
                    Text("Create account").tag(true)
                }
                .pickerStyle(.segmented)
                .onChange(of: registering) { error = nil }

                VStack(alignment: .leading, spacing: 12) {
                    TextField("Username", text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .signInField()
                    SecureField("Password", text: $password)
                        .textContentType(registering ? .newPassword : .password)
                        .submitLabel(.go)
                        .onSubmit { if canSubmit { submit() } }
                        .signInField()
                    if registering {
                        Text("Username: 3–24 letters, numbers, or underscores. Password: at least 8 characters.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if let error { ErrorNotice(message: error) }
                    Button(action: submit) {
                        Group {
                            if submitting { ProgressView().tint(.white) }
                            else { Text(registering ? "Create account" : "Sign in").fontWeight(.semibold) }
                        }
                        .frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSubmit)
                }

                Button("Try demo") { state.startDemo() }
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .disabled(submitting)

                DisclosureGroup("Server address", isExpanded: $showingServerAddress) {
                    VStack(alignment: .leading, spacing: 10) {
                        TextField("Server URL", text: $serverAddress)
                            .keyboardType(.URL)
                            .textContentType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .signInField()
                        if let serverError { ErrorNotice(message: serverError) }
                        Button("Save address", action: saveAddress)
                            .buttonStyle(.bordered)
                    }
                    .padding(.top, 8)
                }
                .disabled(submitting)
                .onChange(of: showingServerAddress) {
                    if showingServerAddress {
                        serverAddress = state.serverAddress
                        serverError = nil
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 44)
            .frame(maxWidth: 460)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private func submit() {
        guard canSubmit else { return }
        submitting = true
        error = nil
        Task {
            defer { submitting = false }
            do {
                try await state.signIn(username: username, password: password, registering: registering)
                password = ""
            } catch {
                self.error = chatErrorText(error)
            }
        }
    }

    private func saveAddress() {
        do {
            try state.configureServer(serverAddress)
            error = nil
            showingServerAddress = false
        } catch {
            serverError = chatErrorText(error)
        }
    }
}

struct ErrorNotice: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.circle")
            .font(.footnote)
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    fileprivate func signInField() -> some View {
        padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    func chatAlert(_ error: Binding<String?>) -> some View {
        alert("Chatbox", isPresented: Binding(
            get: { error.wrappedValue != nil },
            set: { if !$0 { error.wrappedValue = nil } }
        )) {
            Button("OK", role: .cancel) { error.wrappedValue = nil }
        } message: {
            Text(error.wrappedValue ?? "")
        }
    }
}
