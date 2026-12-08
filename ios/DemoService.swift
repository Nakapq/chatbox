import ChatboxCore
import Foundation

actor DemoService: ChatService {
    static let currentUser = Account(id: "demo", username: "casey")
    private static let jules = Account(id: "jules", username: "jules")
    private static let avery = Account(id: "avery", username: "avery")
    private static let rowan = Account(id: "rowan", username: "rowan")

    private var chats = [
        Conversation(id: "direct-jules", kind: .direct, name: "@jules"),
        Conversation(id: "study-group", kind: .group, name: "Weekend study group"),
    ]
    private var spaces = [
        ChatServer(id: "campus", name: "Campus Makers", isOwner: true, inviteCode: "C0FFEE1234567890"),
    ]
    private var serverChannels = [
        "campus": [
            Conversation(id: "campus-general", kind: .channel, name: "general"),
            Conversation(id: "campus-help", kind: .channel, name: "project-help"),
        ],
    ]
    private var histories: [String: [ChatMessage]]
    private var sentRequests: [UUID: ChatMessage] = [:]
    private var nextID = 7

    init() {
        histories = [
            "direct-jules": [
                Self.sample(1, Self.jules, "Can we meet after class to sketch the demo?"),
                Self.sample(2, Self.currentUser, "Yes! I’ll grab a table near the makerspace."),
            ],
            "study-group": [
                Self.sample(3, Self.avery, "I booked a room for Saturday at 11."),
                Self.sample(4, Self.jules, "I’ll bring the practice problems."),
            ],
            "campus-general": [Self.sample(5, Self.rowan, "Open lab is from 2 to 5 today.")],
            "campus-help": [Self.sample(6, Self.avery, "Has anyone tried the new soldering stations?")],
        ]
    }

    func signIn(username: String, password: String, registering: Bool) -> ChatSession {
        ChatSession(user: Self.currentUser, token: "demo")
    }

    func account(token: String) -> Account { Self.currentUser }
    func signOut(token: String) {}

    func findPeople(username: String, token: String) -> [Account] {
        [Self.jules, Self.avery, Self.rowan].filter { $0.username == username.lowercased() }
    }

    func conversations(token: String) -> [Conversation] { chats }

    func createConversation(kind: Conversation.Kind, name: String?, participantIds: [String], token: String) throws -> Conversation {
        let conversation: Conversation
        if kind == .direct, let peer = participantIds.first {
            let id = "direct-\(peer)"
            if let existing = chats.first(where: { $0.id == id }) { return existing }
            conversation = Conversation(id: id, kind: .direct, name: "@\(peer)")
        } else {
            conversation = Conversation(id: UUID().uuidString, kind: .group, name: name ?? "Group")
        }
        chats.insert(conversation, at: 0)
        return conversation
    }

    func servers(token: String) -> [ChatServer] { spaces }

    func createServer(name: String, token: String) -> ChatServer {
        let id = UUID().uuidString
        let code = String(id.replacingOccurrences(of: "-", with: "").prefix(16)).uppercased()
        let server = ChatServer(id: id, name: name, isOwner: true, inviteCode: code)
        spaces.append(server)
        serverChannels[id] = [Conversation(id: UUID().uuidString, kind: .channel, name: "general")]
        return server
    }

    func joinServer(code: String, token: String) throws -> ChatServer {
        if let server = spaces.first(where: { $0.inviteCode == code.uppercased() }) { return server }
        guard code.uppercased() == "B017CAFE12345678" else {
            throw ChatError(status: 404, message: "Try the demo join code B017CAFE12345678.")
        }
        if let existing = spaces.first(where: { $0.id == "robotics" }) { return existing }
        let server = ChatServer(id: "robotics", name: "Robotics Club", isOwner: false, inviteCode: nil)
        spaces.append(server)
        serverChannels[server.id] = [Conversation(id: "robotics-general", kind: .channel, name: "general")]
        return server
    }

    func channels(serverId: String, token: String) -> [Conversation] { serverChannels[serverId] ?? [] }

    func createChannel(name: String, serverId: String, token: String) throws -> Conversation {
        let name = name.lowercased()
        if serverChannels[serverId]?.contains(where: { $0.name == name }) == true {
            throw ChatError(status: 409, message: "That channel name is already in use.")
        }
        let channel = Conversation(id: UUID().uuidString, kind: .channel, name: name)
        serverChannels[serverId, default: []].append(channel)
        return channel
    }

    func messages(conversationId: String, cursor: MessageCursor?, token: String) -> MessagePage {
        let history = histories[conversationId] ?? []
        switch cursor {
        case .after(let id): return MessagePage(messages: history.filter { $0.id > id }, hasMore: false)
        case .before(let id): return MessagePage(messages: history.filter { $0.id < id }, hasMore: false)
        case nil: return MessagePage(messages: history, hasMore: false)
        }
    }

    func sendMessage(body: String, conversationId: String, requestId: UUID, token: String) -> ChatMessage {
        if let existing = sentRequests[requestId] { return existing }
        let message = Self.sample(nextID, Self.currentUser, body)
        nextID += 1
        sentRequests[requestId] = message
        histories[conversationId, default: []].append(message)
        return message
    }

    private static func sample(_ id: Int, _ author: Account, _ body: String) -> ChatMessage {
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return ChatMessage(id: id, authorId: author.id, authorUsername: author.username, body: body,
                           sentAt: Date().formatted(format))
    }
}
