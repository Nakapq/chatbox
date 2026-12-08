import Foundation

public protocol ChatService: Sendable {
    func signIn(username: String, password: String, registering: Bool) async throws -> ChatSession
    func account(token: String) async throws -> Account
    func signOut(token: String) async throws
    func findPeople(username: String, token: String) async throws -> [Account]
    func conversations(token: String) async throws -> [Conversation]
    func createConversation(kind: Conversation.Kind, name: String?, participantIds: [String], token: String) async throws -> Conversation
    func servers(token: String) async throws -> [ChatServer]
    func createServer(name: String, token: String) async throws -> ChatServer
    func joinServer(code: String, token: String) async throws -> ChatServer
    func channels(serverId: String, token: String) async throws -> [Conversation]
    func createChannel(name: String, serverId: String, token: String) async throws -> Conversation
    func messages(conversationId: String, cursor: MessageCursor?, token: String) async throws -> MessagePage
    func sendMessage(body: String, conversationId: String, requestId: UUID, token: String) async throws -> ChatMessage
}
