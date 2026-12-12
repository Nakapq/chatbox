import Foundation

public struct Account: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let username: String

    public init(id: String, username: String) {
        self.id = id
        self.username = username
    }
}

public struct ChatSession: Codable, Sendable {
    public let user: Account
    public let token: String

    public init(user: Account, token: String) {
        self.user = user
        self.token = token
    }
}

public struct Conversation: Codable, Identifiable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case direct, group, channel
    }

    public let id: String
    public let kind: Kind
    public let name: String

    public init(id: String, kind: Kind, name: String) {
        self.id = id
        self.kind = kind
        self.name = name
    }
}

public struct ChatServer: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let isOwner: Bool
    public let inviteCode: String?

    public init(id: String, name: String, isOwner: Bool, inviteCode: String?) {
        self.id = id
        self.name = name
        self.isOwner = isOwner
        self.inviteCode = inviteCode
    }
}

public struct ChatAttachment: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let mediaType: String
    public let byteCount: Int

    public init(id: String, name: String, mediaType: String, byteCount: Int) {
        self.id = id
        self.name = name
        self.mediaType = mediaType
        self.byteCount = byteCount
    }
}

public struct ChatMessage: Codable, Identifiable, Hashable, Sendable {
    public let id: Int
    public let authorId: String
    public let authorUsername: String
    public let body: String
    public let sentAt: String
    public let attachments: [ChatAttachment]

    public init(id: Int, authorId: String, authorUsername: String, body: String, sentAt: String,
                attachments: [ChatAttachment] = []) {
        self.id = id
        self.authorId = authorId
        self.authorUsername = authorUsername
        self.body = body
        self.sentAt = sentAt
        self.attachments = attachments
    }

    public var sentDate: Date? {
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return try? format.parse(sentAt)
    }

    private enum CodingKeys: String, CodingKey {
        case id, authorId, authorUsername, body, sentAt, attachments
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(Int.self, forKey: .id)
        authorId = try values.decode(String.self, forKey: .authorId)
        authorUsername = try values.decode(String.self, forKey: .authorUsername)
        body = try values.decode(String.self, forKey: .body)
        sentAt = try values.decode(String.self, forKey: .sentAt)
        attachments = try values.decodeIfPresent([ChatAttachment].self, forKey: .attachments) ?? []
    }
}

public struct MessagePage: Codable, Sendable {
    public let messages: [ChatMessage]
    public let hasMore: Bool

    public init(messages: [ChatMessage], hasMore: Bool) {
        self.messages = messages
        self.hasMore = hasMore
    }
}

public enum MessageCursor: Sendable {
    case before(Int)
    case after(Int)
}

public struct ChatError: LocalizedError, Sendable {
    public let status: Int
    public let message: String

    public init(status: Int, message: String) {
        self.status = status
        self.message = message
    }

    public var errorDescription: String? { message }
}
