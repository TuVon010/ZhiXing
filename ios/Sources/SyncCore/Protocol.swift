import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum ItemKind: String, Codable { case todo, event, waiting }
public enum ItemStatus: String, Codable { case open, done, waiting, review, received, cancelled }
public enum MailPriority: String, Codable, CaseIterable { case high, normal, low }
public enum Action: String, Codable {
    case create, complete, reopen, reschedule, cancel, receive
    case acceptMove = "accept_move", ignoreMove = "ignore_move", rejectCandidate = "reject_candidate"
}

public struct Item: Codable, Identifiable, Hashable {
    public var id: String = UUID().uuidString
    public var kind: ItemKind
    public var title: String
    public var status: ItemStatus
    public var startsAt: Date?
    public var endsAt: Date?
    public var dueAt: Date?
    public var location = ""
    public var person = ""
    public var mailboxId: String?
    public var sourceId: String?
    public var threadId: String?
    public var candidateId: String?
    public var proposedStart: Date?
    public var revision = 0

    public init(kind: ItemKind, title: String, status: ItemStatus) {
        self.kind = kind; self.title = title; self.status = status
    }
}

public struct Clip: Codable, Identifiable, Hashable {
    public var id: String
    public var mailboxId: String
    public var threadId: String
    public var subject: String
    public var sender: String
    public var excerpt: String
    public var summary: String?
    public var perceptionReason: String?
    public var perceptionStatus: String?
    public var category: String
    public var priority: MailPriority?
    public var needsReply: Bool
    public var read: Bool
    public var receivedAt: Date
    public var score: Int { (priority == .high ? 50 : priority == .low ? -10 : 0) + (needsReply ? 30 : 0) + (read ? 0 : 5) }
}

public enum MailProvider: String, Codable, CaseIterable {
    case qq, netease = "163", imap
    public var label: String { switch self { case .qq: "QQ 邮箱"; case .netease: "163 邮箱"; case .imap: "通用 IMAP" } }
}
public enum MailTLS: String, Codable, CaseIterable {
    case tls, starttls
    public var label: String { self == .tls ? "TLS" : "STARTTLS" }
}
public struct MailboxConfig: Codable, Identifiable, Hashable {
    public var id: String?
    public var address = ""
    public var provider: MailProvider = .imap
    public var imapHost = ""
    public var imapPort = 993
    public var imapTls: MailTLS = .tls
    public var smtpHost = ""
    public var smtpPort = 465
    public var smtpTls: MailTLS = .tls
    public var revision = 0

    public init() {}
    public mutating func preset(_ provider: MailProvider) {
        self.provider = provider
        let domain = provider == .qq ? "qq.com" : provider == .netease ? "163.com" : ""
        imapHost = domain.isEmpty ? "" : "imap.\(domain)"
        smtpHost = domain.isEmpty ? "" : "smtp.\(domain)"
        imapPort = 993; smtpPort = 465; imapTls = .tls; smtpTls = .tls
    }
}

public struct SyncOperation: Codable, Identifiable, Equatable {
    public var operationId = UUID().uuidString
    public var itemId: String
    public var baseRevision: Int
    public var action: Action
    public var item: Item?
    public var startsAt: Date?
    public var endsAt: Date?
    public var id: String { operationId }

    public init(_ action: Action, for item: Item, start: Date? = nil, end: Date? = nil) {
        self.action = action; self.itemId = item.id; self.baseRevision = item.revision
        self.item = action == .create ? item : nil; self.startsAt = start; self.endsAt = end
    }

    public func overlay(_ current: Item?) -> Item? {
        if action == .create { return item }
        guard var result = current else { return nil }
        switch action {
        case .create: break
        case .complete: result.status = .done
        case .reopen: result.status = .open
        case .receive: result.status = .received
        case .cancel: result.status = .cancelled; result.proposedStart = nil; result.candidateId = nil
        case .rejectCandidate: result.status = .waiting; result.candidateId = nil
        case .reschedule: result.startsAt = startsAt; result.endsAt = endsAt; result.proposedStart = nil
        case .acceptMove:
            guard let new = result.proposedStart, let old = result.startsAt else { return result }
            result.endsAt = result.endsAt.map { new.addingTimeInterval($0.timeIntervalSince(old)) }
            result.startsAt = new; result.proposedStart = nil
        case .ignoreMove: result.proposedStart = nil
        }
        return result
    }
}

public struct Session: Codable { public let token: String; public let workspace: String; public let deviceId: String }
public struct Device: Codable, Identifiable { public let deviceId: String; public let deviceName: String; public var id: String { deviceId } }
public struct Snapshot: Decodable { public let workspace: String; public let cursor: Int; public let epoch: String; public let items: [Item]; public let clips: [Clip]; public let mailboxes: [MailboxConfig]? }
public struct Receipt: Decodable { public let item: Item; public let cursor: Int }
public struct ChangePage: Decodable { public let cursor: Int; public let epoch: String; public let hasMore: Bool; public let changes: [Change] }
public enum Change: Decodable {
    case item(Item), clip(Clip), mailbox(MailboxConfig)
    enum Keys: String, CodingKey { case entity, value }
    public init(from decoder: Decoder) throws {
        let wire = try decoder.container(keyedBy: Keys.self)
        switch try wire.decode(String.self, forKey: .entity) {
        case "item": self = .item(try wire.decode(Item.self, forKey: .value))
        case "clip": self = .clip(try wire.decode(Clip.self, forKey: .value))
        case "mailbox": self = .mailbox(try wire.decode(MailboxConfig.self, forKey: .value))
        default: throw DecodingError.dataCorruptedError(forKey: .entity, in: wire, debugDescription: "unsupported sync entity")
        }
    }
}
public enum Wire {
    public static func encoder() -> JSONEncoder {
        let codec = JSONEncoder(); codec.keyEncodingStrategy = .convertToSnakeCase; codec.dateEncodingStrategy = .iso8601
        return codec
    }
    public static func decoder() -> JSONDecoder {
        let codec = JSONDecoder(); codec.keyDecodingStrategy = .convertFromSnakeCase
        codec.dateDecodingStrategy = .custom {
            let value = try $0.singleValueContainer(); let text = try value.decode(String.self)
            let parser = ISO8601DateFormatter(); parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = parser.date(from: text) ?? ISO8601DateFormatter().date(from: text) { return date }
            throw DecodingError.dataCorruptedError(in: value, debugDescription: "expected date with timezone")
        }; return codec
    }
}

public struct SyncFailure: Error, LocalizedError {
    public let status: Int; public let detail: String; public let current: Item?
    public var errorDescription: String? { "HTTP \(status) · \(detail)" }
}
final class RejectRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public struct SyncClient {
    private static let network = URLSession(configuration: .ephemeral, delegate: RejectRedirect(), delegateQueue: nil)
    public let root: URL
    public let token: String?
    public init(root: URL, token: String? = nil) { self.root = root; self.token = token }
    public static func endpoint(_ text: String) -> URL? {
        guard let parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = parts.host, parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              (parts.scheme == "https" || (parts.scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)))
        else { return nil }; return parts.url
    }
    private struct Issue: Decodable { let detail: String; let current: Item? }
    private struct Pairing: Encodable { let pairingCode: String; let deviceName: String }
    func request(_ path: String, method: String = "GET", data: Data? = nil, query: [URLQueryItem] = []) async throws -> Data {
        guard var parts = URLComponents(url: root.appendingPathComponent(path), resolvingAgainstBaseURL: false) else { throw URLError(.badURL) }
        if !query.isEmpty { parts.queryItems = query }
        guard let url = parts.url else { throw URLError(.badURL) }
        var req = URLRequest(url: url); req.httpMethod = method; req.httpBody = data; req.timeoutInterval = 10
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if data != nil { req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (reply, response) = try await Self.network.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(http.statusCode) else {
            let issue = try? Wire.decoder().decode(Issue.self, from: reply)
            throw SyncFailure(status: http.statusCode, detail: issue?.detail ?? "请求未被接受", current: issue?.current)
        }; return reply
    }
    public func pair(code: String, device: String) async throws -> Session {
        let body = try Wire.encoder().encode(Pairing(pairingCode: code, deviceName: device))
        return try await Wire.decoder().decode(Session.self, from: request("v1/session", method: "POST", data: body))
    }
    public func snapshot() async throws -> Snapshot { try await Wire.decoder().decode(Snapshot.self, from: request("v1/snapshot")) }
    public func changes(epoch: String, after: Int) async throws -> ChangePage {
        try await Wire.decoder().decode(ChangePage.self, from: request("v1/changes", query: [.init(name: "epoch", value: epoch), .init(name: "after", value: String(after))]))
    }
    public func submit(_ op: SyncOperation) async throws -> Receipt {
        try await Wire.decoder().decode(Receipt.self, from: request("v1/operations", method: "POST", data: Wire.encoder().encode(op)))
    }
    public func shareHeaders(_ clips: [Clip]) async throws {
        struct Header: Encodable {
            let id: String; let mailboxId: String; let threadId: String
            let subject: String; let sender: String; let receivedAt: Date
        }
        struct Batch: Encodable { let messages: [Header] }
        let batch = Batch(messages: clips.map { .init(id: $0.id, mailboxId: $0.mailboxId, threadId: $0.threadId, subject: $0.subject, sender: $0.sender, receivedAt: $0.receivedAt) })
        _ = try await request("v1/mail/headers", method: "POST", data: Wire.encoder().encode(batch))
    }
    public func saveMailbox(_ config: MailboxConfig) async throws -> MailboxConfig {
        try await Wire.decoder().decode(MailboxConfig.self, from: request("v1/mailboxes", method: "PUT", data: Wire.encoder().encode(config)))
    }
    public func devices() async throws -> [Device] { try await Wire.decoder().decode([Device].self, from: request("v1/devices")) }
    public func revoke(_ id: String) async throws { _ = try await request("v1/devices/\(id)", method: "DELETE") }
}
