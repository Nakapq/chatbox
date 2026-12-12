import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct APIClient: ChatService {
    public let baseURL: URL

    public init(baseURL: URL) {
        self.baseURL = baseURL
    }

    public func signIn(username: String, password: String, registering: Bool) async throws -> ChatSession {
        try await request(registering ? ["auth", "register"] : ["auth", "login"], method: "POST",
                          body: Credentials(username: username, password: password))
    }

    public func account(token: String) async throws -> Account {
        try await request(["me"], token: token)
    }

    public func signOut(token: String) async throws {
        let _: Acknowledgement = try await request(["auth", "session"], method: "DELETE", token: token)
    }

    public func findPeople(username: String, token: String) async throws -> [Account] {
        try await request(["people"], query: [URLQueryItem(name: "username", value: username)], token: token)
    }

    public func conversations(token: String) async throws -> [Conversation] {
        try await request(["conversations"], token: token)
    }

    public func createConversation(kind: Conversation.Kind, name: String?, participantIds: [String], token: String) async throws -> Conversation {
        try await request(["conversations"], method: "POST", token: token,
                          body: NewConversation(kind: kind, name: name, participantIds: participantIds))
    }

    public func servers(token: String) async throws -> [ChatServer] {
        try await request(["servers"], token: token)
    }

    public func createServer(name: String, token: String) async throws -> ChatServer {
        try await request(["servers"], method: "POST", token: token, body: ["name": name])
    }

    public func joinServer(code: String, token: String) async throws -> ChatServer {
        try await request(["servers", "join"], method: "POST", token: token, body: ["code": code])
    }

    public func channels(serverId: String, token: String) async throws -> [Conversation] {
        try await request(["servers", serverId, "channels"], token: token)
    }

    public func createChannel(name: String, serverId: String, token: String) async throws -> Conversation {
        try await request(["servers", serverId, "channels"], method: "POST", token: token, body: ["name": name])
    }

    public func messages(conversationId: String, cursor: MessageCursor?, token: String) async throws -> MessagePage {
        let query: [URLQueryItem]
        switch cursor {
        case .before(let id): query = [URLQueryItem(name: "before", value: String(id))]
        case .after(let id): query = [URLQueryItem(name: "after", value: String(id))]
        case nil: query = []
        }
        return try await request(["conversations", conversationId, "messages"], query: query, token: token)
    }

    public func uploadAttachment(data: Data, name: String, mediaType: String, conversationId: String,
                                 token: String) async throws -> ChatAttachment {
        let endpoint = ["conversations", conversationId, "attachments"].reduce(baseURL) {
            $0.appendingPathComponent($1)
        }
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw ChatError(status: 0, message: "Check the Chatbox server address.")
        }
        components.queryItems = [URLQueryItem(name: "filename", value: name)]
        guard let url = components.url else {
            throw ChatError(status: 0, message: "The attachment name is invalid.")
        }
        var upload = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        upload.httpMethod = "POST"
        upload.setValue("application/json", forHTTPHeaderField: "Accept")
        upload.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        upload.setValue(mediaType, forHTTPHeaderField: "Content-Type")
        upload.setValue(String(data.count), forHTTPHeaderField: "Content-Length")
        let (responseData, response) = try await URLSession.shared.upload(for: upload, from: data)
        return try decodeResponse(ChatAttachment.self, data: responseData, response: response)
    }

    public func attachmentData(id: String, token: String) async throws -> Data {
        let url = ["attachments", id].reduce(baseURL) { $0.appendingPathComponent($1) }
        var download = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 60)
        download.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: download)
        guard let http = response as? HTTPURLResponse else {
            throw ChatError(status: 0, message: "Chatbox received an unexpected response.")
        }
        guard (200..<300).contains(http.statusCode) else {
            let detail = try? JSONDecoder().decode(Failure.self, from: data)
            throw ChatError(status: http.statusCode,
                            message: detail?.error ?? "Chatbox could not download this attachment.")
        }
        return data
    }

    public func sendMessage(body: String, attachmentIds: [String] = [], conversationId: String,
                            requestId: UUID = UUID(), token: String) async throws -> ChatMessage {
        try await request(["conversations", conversationId, "messages"], method: "POST", token: token,
                          body: NewMessage(body: body, requestId: requestId, attachmentIds: attachmentIds))
    }

    private func request<Response: Decodable>(
        _ path: [String], method: String = "GET", query: [URLQueryItem] = [],
        token: String? = nil, body: (any Encodable)? = nil
    ) async throws -> Response {
        let endpoint = path.reduce(baseURL) { $0.appendingPathComponent($1) }
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw ChatError(status: 0, message: "Check the Chatbox server address.")
        }
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else {
            throw ChatError(status: 0, message: "Check the Chatbox server address.")
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }

        let (data, response) = try await URLSession.shared.data(for: request)
        return try decodeResponse(Response.self, data: data, response: response)
    }

    private func decodeResponse<Response: Decodable>(_ type: Response.Type, data: Data,
                                                       response: URLResponse) throws -> Response {
        guard let http = response as? HTTPURLResponse else {
            throw ChatError(status: 0, message: "Chatbox received an unexpected response.")
        }
        let decoder = JSONDecoder()
        guard (200..<300).contains(http.statusCode) else {
            let detail = try? decoder.decode(Failure.self, from: data)
            throw ChatError(status: http.statusCode, message: detail?.error ?? "Chatbox could not complete this request.")
        }
        do {
            return try decoder.decode(Response.self, from: data)
        } catch {
            throw ChatError(status: 0, message: "Chatbox received an unreadable response.")
        }
    }

    private struct Credentials: Encodable {
        let username: String
        let password: String
    }

    private struct NewConversation: Encodable {
        let kind: Conversation.Kind
        let name: String?
        let participantIds: [String]
    }

    private struct NewMessage: Encodable {
        let body: String
        let requestId: UUID
        let attachmentIds: [String]
    }

    private struct Failure: Decodable { let error: String }
    private struct Acknowledgement: Decodable { let status: String }
}
