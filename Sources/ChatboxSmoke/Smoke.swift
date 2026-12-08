import ChatboxCore
import Foundation
#if canImport(ucrt)
import ucrt
#elseif canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@main
struct ChatboxSmoke {
    static func main() async {
        do {
            try await run()
        } catch {
            FileHandle.standardError.write(Data("Chatbox smoke failed: \(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func run() async throws {
        let address = CommandLine.arguments.dropFirst().first ?? "http://localhost:8080"
        let client = APIClient(baseURL: try require(URL(string: address), "Invalid API address"))
        let suffix = UUID().uuidString.prefix(8).lowercased()
        let password = "sample-password-123"
        let alex = try await client.signIn(username: "alex_\(suffix)", password: password, registering: true)
        let sam = try await client.signIn(username: "sam_\(suffix)", password: password, registering: true)
        let priya = try await client.signIn(username: "priya_\(suffix)", password: password, registering: true)
        let recipients = try await client.findPeople(username: sam.user.username, token: alex.token)
        try check(recipients == [sam.user], "Username lookup")

        let dm = try await client.createConversation(kind: .direct, name: nil, participantIds: [sam.user.id], token: alex.token)
        let replyDM = try await client.createConversation(kind: .direct, name: nil, participantIds: [alex.user.id], token: sam.token)
        try check(dm.id == replyDM.id, "Same DM exists for both people")
        let sent = try await client.sendMessage(body: "Hello from Swift", conversationId: dm.id, token: alex.token)
        let inbox = try await client.messages(conversationId: dm.id, cursor: nil, token: sam.token)
        try check(inbox.messages == [sent], "DM reached the second client")
        try check(sent.sentDate != nil, "Could not parse message date \(sent.sentAt)")

        let group = try await client.createConversation(kind: .group, name: "Project team", participantIds: [sam.user.id, priya.user.id], token: alex.token)
        let groupMessage = try await client.sendMessage(body: "Meet in the lab", conversationId: group.id, token: sam.token)
        let groupPage = try await client.messages(conversationId: group.id, cursor: .after(0), token: priya.token)
        try check(groupPage.messages == [groupMessage], "Group history reached a third client")

        let server = try await client.createServer(name: "Campus Makers", token: alex.token)
        let code = try require(server.inviteCode, "Owner invite code")
        let joined = try await client.joinServer(code: code, token: sam.token)
        try check(joined.id == server.id && !joined.isOwner && joined.inviteCode == nil, "Server membership and ownership")
        let channel = try await client.createChannel(name: "project-help", serverId: server.id, token: alex.token)
        let channels = try await client.channels(serverId: server.id, token: sam.token)
        try check(channels.contains(channel) && channels.contains { $0.name == "general" }, "Default and custom channels")
        let channelMessage = try await client.sendMessage(body: "Anyone have a spare cable?", conversationId: channel.id, token: sam.token)
        let channelPage = try await client.messages(conversationId: channel.id, cursor: .after(0), token: alex.token)
        try check(channelPage.messages == [channelMessage], "Channel message reached the owner")

        try await client.signOut(token: alex.token)
        do {
            _ = try await client.account(token: alex.token)
            throw CheckFailure(message: "Signed-out session was still valid")
        } catch let error as ChatError where error.status == 401 {}
        let signedBackIn = try await client.signIn(username: alex.user.username, password: password, registering: false)
        try check(signedBackIn.user == alex.user, "Sign-in restores existing account")
        try await client.signOut(token: signedBackIn.token)
        try await client.signOut(token: sam.token)
        try await client.signOut(token: priya.token)
        print("Chatbox smoke passed: accounts, DMs, groups, servers, channels, and messages.")
    }

    private static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw CheckFailure(message: message) }
    }

    private static func require<Value>(_ value: Value?, _ message: String) throws -> Value {
        guard let value else { throw CheckFailure(message: message) }
        return value
    }

    private struct CheckFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
}
