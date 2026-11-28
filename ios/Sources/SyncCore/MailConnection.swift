import CryptoKit
import Foundation
import Network

public enum MailConnectionError: Error, LocalizedError {
    case unsupported, invalidCredentials, refused, malformed, timeout
    public var errorDescription: String? {
        switch self {
        case .unsupported: "当前手机连接仅支持直接 TLS；请查询邮箱服务商提供的 TLS 端口。"
        case .invalidCredentials: "邮箱未接受授权码。请确认已开启 IMAP/SMTP 并使用邮箱授权码。"
        case .refused: "邮箱未接受请求。请核对主机、端口和加密方式。"
        case .malformed: "邮箱返回了无法识别的响应。"
        case .timeout: "邮箱连接超时。请检查网络和服务商配置。"
        }
    }
}

public struct MailImportCheckpoint: Codable, Equatable {
    let startsAt: Date
    let uidValidity: String
    var through: UInt32 = 0
    var inspected: Set<UInt32> = []
    public internal(set) var hasMore = false
}

public struct MailImportBatch {
    public let messages: [Clip]
    public let checkpoint: MailImportCheckpoint
}

public enum MailConnection {
    public static func fetchInbox(config: MailboxConfig, password: String, read: Bool) async throws -> [Clip] {
        guard config.imapTls == .tls else { throw MailConnectionError.unsupported }
        guard let mailbox = config.id else { throw MailConnectionError.malformed }
        let channel = try MailSocket(host: config.imapHost, port: config.imapPort)
        defer { channel.close() }
        let selection = try await examine(config, password: password, channel: channel)
        guard read else { return [] }
        let count = selection.compactMap { row -> Int? in
            let parts = row.line.split(separator: " ")
            return parts.count == 3 && parts[0] == "*" && parts[2].uppercased() == "EXISTS" ? Int(parts[1]) : nil
        }.last ?? 0
        guard count > 0 else { return [] }
        let validity = try uidValidity(selection)
        try await channel.write("Z3 FETCH \(max(1, count - 19)):\(count) (UID FLAGS INTERNALDATE BODY.PEEK[]<0.24576>)")
        return clips(try await channel.imap("Z3"), mailbox: mailbox, validity: validity)
    }

    public static func importInbox(config: MailboxConfig, password: String, startsAt: Date,
                                   checkpoint: MailImportCheckpoint?) async throws -> MailImportBatch {
        guard config.imapTls == .tls else { throw MailConnectionError.unsupported }
        guard let mailbox = config.id else { throw MailConnectionError.malformed }
        let channel = try MailSocket(host: config.imapHost, port: config.imapPort, byteLimit: 2 * 1024 * 1024)
        defer { channel.close() }
        let validity = try uidValidity(await examine(config, password: password, channel: channel))
        var next = checkpoint.flatMap { $0.startsAt == startsAt && $0.uidValidity == validity ? $0 : nil }
            ?? .init(startsAt: startsAt, uidValidity: validity)
        guard next.through < UInt32.max else { return .init(messages: [], checkpoint: next) }
        try Task.checkCancellation()
        // IMAP SINCE compares a calendar date without a time zone. Search one UTC day
        // earlier to cover offsets, then apply the exact device cutoff to INTERNALDATE.
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX"); day.calendar = Calendar(identifier: .gregorian)
        day.timeZone = TimeZone(secondsFromGMT: 0); day.dateFormat = "d-MMM-yyyy"
        let since = day.string(from: startsAt.addingTimeInterval(-86_400))
        try await channel.write("Z3 UID SEARCH UID \(next.through + 1):\(UInt32.max) SINCE \(since)")
        let matches = try searchUIDs(try await channel.imap("Z3"))
        let pending = matches.filter { $0 > next.through && !next.inspected.contains($0) }.sorted(by: >)
        let requested = pending.prefix(20)
        var messages: [Clip] = []
        if !requested.isEmpty {
            let sequence = requested.map(String.init).joined(separator: ",")
            // The selected mailbox is read-only and BODY.PEEK does not mark a message read.
            try await channel.write("Z4 UID FETCH \(sequence) (UID FLAGS INTERNALDATE BODY.PEEK[]<0.24576>)")
            messages = clips(try await channel.imap("Z4"), mailbox: mailbox, validity: validity, wanted: Set(requested))
                .filter { $0.receivedAt >= startsAt }
        }
        try Task.checkCancellation()
        next.hasMore = pending.count > requested.count
        if next.hasMore {
            next.inspected.formUnion(requested)
        } else {
            next.through = max(next.through, matches.max() ?? 0, next.inspected.max() ?? 0)
            next.inspected.removeAll()
        }
        return .init(messages: messages, checkpoint: next)
    }

    private typealias Row = (line: String, literal: Data?)

    private static func examine(_ config: MailboxConfig, password: String, channel: MailSocket) async throws -> [Row] {
        try await channel.start()
        guard try await channel.line().uppercased().hasPrefix("* OK") else { throw MailConnectionError.refused }
        let address = try quoted(config.address)
        let credential = try quoted(password)
        try await channel.write("Z1 LOGIN \(address) \(credential)")
        _ = try await channel.imap("Z1", auth: true)
        try await channel.write("Z2 EXAMINE INBOX")
        return try await channel.imap("Z2")
    }

    private static func uidValidity(_ rows: [Row]) throws -> String {
        guard let value = rows.lazy.compactMap({ capture(#"\[UIDVALIDITY (\d+)\]"#, in: $0.line) }).first,
              let raw = UInt32(value), raw > 0 else { throw MailConnectionError.malformed }
        return String(raw)
    }

    private static func searchUIDs(_ rows: [Row]) throws -> Set<UInt32> {
        var matches = Set<UInt32>(), received = false
        for (line, _) in rows {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 2, parts[0] == "*", parts[1].uppercased() == "SEARCH" else { continue }
            received = true
            for token in parts.dropFirst(2) {
                guard let uid = UInt32(token), uid > 0 else { throw MailConnectionError.malformed }
                matches.insert(uid)
            }
        }
        guard received else { throw MailConnectionError.malformed }
        return matches
    }

    private static func clips(_ rows: [Row], mailbox: String, validity: String, wanted: Set<UInt32>? = nil) -> [Clip] {
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX"); date.calendar = Calendar(identifier: .gregorian)
        date.dateFormat = "d-MMM-yyyy HH:mm:ss Z"
        return rows.compactMap { row in
            guard row.line.range(of: #"^\* \d+ FETCH \("#, options: [.regularExpression, .caseInsensitive]) != nil,
                  let bytes = row.literal, let uid = capture(#"\bUID (\d+)\b"#, in: row.line).flatMap(UInt32.init),
                  wanted?.contains(uid) != false else { return nil }
            let message = MailMIME.split(bytes)
            let fields = message?.fields ?? headers(Data(bytes.prefix(16 * 1024)))
            let subject = short(fields["subject"] ?? "", 180).trimmingCharacters(in: .whitespacesAndNewlines)
            let stamp = capture(#"INTERNALDATE "([^"]+)""#, in: row.line)
            let flags = capture(#"\bFLAGS \(([^)]*)\)"#, in: row.line)
            let read = flags?.split(whereSeparator: \.isWhitespace).contains { $0.caseInsensitiveCompare("\\Seen") == .orderedSame } ?? true
            let identity = fields["message-id"].flatMap { capture(#"<[^<>\s]+>"#, in: $0) }
            let thread = [fields["references"], fields["in-reply-to"], identity].compactMap { $0 }
                .compactMap { capture(#"<[^<>\s]+>"#, in: $0) }.first ?? "\(validity):\(uid)"
            return Clip(id: "phone:" + hash("\(mailbox):\(validity):\(uid)"), mailboxId: mailbox,
                        threadId: "thread:" + hash("\(mailbox):\(thread)"), subject: subject.isEmpty ? "（无主题）" : subject,
                        sender: short(fields["from"] ?? "", 180), excerpt: message.map { MailMIME.preview($0.body, fields: fields) } ?? "", summary: nil, perceptionReason: nil,
                        perceptionStatus: "unprocessed", category: "", priority: nil, needsReply: false,
                        read: read, receivedAt: stamp.flatMap { date.date(from: $0.trimmingCharacters(in: .whitespaces)) } ?? .distantPast)
        }
    }

    public static func testSMTP(config: MailboxConfig, password: String) async throws {
        guard config.smtpTls == .tls else { throw MailConnectionError.unsupported }
        _ = try quoted(password)
        let channel = try MailSocket(host: config.smtpHost, port: config.smtpPort)
        defer { channel.close() }
        try await channel.start()
        _ = try await channel.smtp(expected: 220)
        try await channel.write("EHLO zhixing.local")
        let features = try await channel.smtp(expected: 250).map { $0.uppercased() }
        let methods = features.filter { $0.hasPrefix("AUTH ") || $0.hasPrefix("AUTH=") }
            .flatMap { $0.dropFirst(5).split(separator: " ").map(String.init) }
        if methods.contains("PLAIN") {
            let token = Data("\0\(config.address)\0\(password)".utf8).base64EncodedString()
            try await channel.write("AUTH PLAIN \(token)")
        } else if methods.contains("LOGIN") {
            try await channel.write("AUTH LOGIN")
            _ = try await channel.smtp(expected: 334, auth: true)
            try await channel.write(Data(config.address.utf8).base64EncodedString())
            _ = try await channel.smtp(expected: 334, auth: true)
            try await channel.write(Data(password.utf8).base64EncodedString())
        } else { throw MailConnectionError.refused }
        _ = try await channel.smtp(expected: 235, auth: true)
        try? await channel.write("QUIT")
    }

    static func quoted(_ value: String) throws -> String {
        guard !value.isEmpty, value.utf8.count <= 512, value.utf8.allSatisfy({ (32...126).contains($0) }) else { throw MailConnectionError.invalidCredentials }
        return "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
    static func hash(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
    static func capture(_ regex: String, in value: String) -> String? {
        guard let exp = try? NSRegularExpression(pattern: regex, options: .caseInsensitive),
              let match = exp.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let r = Range(match.range(at: match.numberOfRanges > 1 ? 1 : 0), in: value) else { return nil }
        return String(value[r])
    }
    static func short(_ value: String, _ max: Int) -> String {
        let safe = value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        return String(String.UnicodeScalarView(safe.prefix(max)))
    }
    static func headers(_ data: Data) -> [String: String] {
        let text = String(decoding: data, as: UTF8.self)
        let unfolded = text.replacingOccurrences(of: "\r\n[ \\t]+", with: " ", options: .regularExpression)
        var fields: [String: String] = [:]
        for line in unfolded.components(separatedBy: "\r\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if fields[key] == nil { fields[key] = decodeWords(value) }
        }
        return fields
    }
    static func decodeWords(_ text: String) -> String {
        let adjusted = text.replacingOccurrences(of: #"\?=[ \t]+=\?"#, with: "?==?", options: .regularExpression)
        let regex = try! NSRegularExpression(pattern: #"=\?([^?]+)\?([bBqQ])\?([^?]+)\?="#)
        let matches = regex.matches(in: adjusted, range: NSRange(adjusted.startIndex..., in: adjusted))
        let result = NSMutableString(string: adjusted)
        for match in matches.reversed() {
            let parts = (1...3).compactMap { Range(match.range(at: $0), in: adjusted).map { String(adjusted[$0]) } }
            guard parts.count == 3 else { continue }
            let data: Data?
            if parts[1].lowercased() == "b" { data = Data(base64Encoded: parts[2]) }
            else {
                let bytes = Array(parts[2].utf8); var decoded = Data(); var i = 0
                while i < bytes.count {
                    if bytes[i] == 61, i + 2 < bytes.count, let value = UInt8(String(decoding: bytes[(i+1)...(i+2)], as: UTF8.self), radix: 16) {
                        decoded.append(value); i += 3
                    } else { decoded.append(bytes[i] == 95 ? 32 : bytes[i]); i += 1 }
                }
                data = decoded
            }
            let cfEncoding = CFStringConvertIANACharSetNameToEncoding(parts[0] as CFString)
            let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
            if cfEncoding != kCFStringEncodingInvalidId, let data, let decoded = String(data: data, encoding: encoding) { result.replaceCharacters(in: match.range, with: decoded) }
        }
        return result as String
    }
}

private final class MailSocket {
    let connection: NWConnection
    let queue = DispatchQueue(label: "app.zhixing.mail.socket")
    let timer: DispatchWorkItem
    var buffer = Data()
    var total = 0
    let byteLimit: Int
    init(host: String, port: Int, byteLimit: Int = 640 * 1024) throws {
        guard let raw = UInt16(exactly: port), let service = NWEndpoint.Port(rawValue: raw) else { throw MailConnectionError.malformed }
        self.byteLimit = byteLimit
        connection = NWConnection(host: .init(host), port: service, using: .tls)
        timer = DispatchWorkItem { [connection] in connection.cancel() }
    }
    func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { [weak connection] state in
                switch state {
                case .ready: connection?.stateUpdateHandler = nil; continuation.resume()
                case .failed(let error): connection?.stateUpdateHandler = nil; continuation.resume(throwing: error)
                case .cancelled: connection?.stateUpdateHandler = nil; continuation.resume(throwing: MailConnectionError.timeout)
                default: break
                }
            }
            queue.asyncAfter(deadline: .now() + 20, execute: timer)
            connection.start(queue: queue)
        }
    }
    func close() { timer.cancel(); connection.cancel() }
    func write(_ value: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: Data((value + "\r\n").utf8), completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }
    func receive() async throws {
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, error in
                if let data, !data.isEmpty { continuation.resume(returning: data) }
                else if let error { continuation.resume(throwing: error) }
                else { continuation.resume(throwing: MailConnectionError.refused) }
            }
        }
        total += data.count
        guard total <= byteLimit else { throw MailConnectionError.malformed }
        buffer.append(data)
    }
    func line() async throws -> String {
        let delimiter = Data([13, 10])
        while true {
            if let r = buffer.range(of: delimiter) {
                let value = String(decoding: buffer[..<r.lowerBound], as: UTF8.self)
                buffer.removeSubrange(..<r.upperBound); return value
            }
            try await receive()
        }
    }
    func imap(_ tag: String, auth: Bool = false) async throws -> [(line: String, literal: Data?)] {
        var result: [(String, Data?)] = []
        for _ in 0..<400 {
            let row = try await line()
            if (row.uppercased()).hasPrefix(tag + " ") {
                guard row.uppercased().hasPrefix(tag + " OK") else { throw auth ? MailConnectionError.invalidCredentials : MailConnectionError.refused }
                return result
            }
            if let size = MailConnection.capture(#"\{(\d+)\}$"#, in: row).flatMap(Int.init) {
                guard size <= 64 * 1024 else { throw MailConnectionError.malformed }
                while buffer.count < size { try await receive() }
                let literal = Data(buffer.prefix(size)); buffer.removeFirst(size)
                // Servers may place UID and INTERNALDATE after the literal.
                let tail = try await line()
                result.append((row + " " + tail, literal))
            } else { result.append((row, nil)) }
        }
        throw MailConnectionError.malformed
    }
    func smtp(expected: Int, auth: Bool = false) async throws -> [String] {
        var result: [String] = []
        for _ in 0..<60 {
            let row = try await line()
            guard row.hasPrefix(String(expected)) else { throw auth ? MailConnectionError.invalidCredentials : MailConnectionError.refused }
            result.append(String(row.dropFirst(4)))
            if !row.hasPrefix("\(expected)-") { return result }
        }
        throw MailConnectionError.malformed
    }
}
