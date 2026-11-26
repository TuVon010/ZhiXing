import Foundation

// A bounded preview parser. No attachments, HTML rendering or network requests.
enum MailMIME {
    private static let blank = Data([13, 10, 13, 10])
    private static let crlf = Data([13, 10])
    static func split(_ bytes: Data) -> (fields: [String: String], body: Data)? {
        guard let gap = bytes.range(of: blank), gap.lowerBound - bytes.startIndex <= 16 * 1024 else { return nil }
        return (MailConnection.headers(Data(bytes[..<gap.lowerBound])), Data(bytes[gap.upperBound...]))
    }

    static func preview(_ body: Data, fields: [String: String]) -> String {
        var budget = 32
        guard let found = part(body, fields, depth: 0, budget: &budget) else { return "" }
        let cleaned = found.text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) || "\t\n\r".unicodeScalars.contains($0) }
        return String(String(String.UnicodeScalarView(cleaned)).trimmingCharacters(in: .whitespacesAndNewlines).prefix(6_000))
    }

    private struct Preview { let text: String; let plain: Bool }
    private static func part(_ body: Data, _ fields: [String: String], depth: Int, budget: inout Int) -> Preview? {
        guard depth < 6, budget > 0 else { return nil }; budget -= 1
        let rawType = fields["content-type"] ?? "text/plain"
        let type = rawType.split(separator: ";", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        let disposition = fields["content-disposition"] ?? ""
        let inline = disposition.isEmpty || disposition.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased() == "inline"
        guard inline, !hasParameter("filename", in: disposition), !hasParameter("name", in: rawType) else { return nil }
        if type.hasPrefix("multipart/"), let boundary = parameter("boundary", in: rawType), (1...70).contains(boundary.utf8.count),
           boundary.utf8.allSatisfy({ (32...126).contains($0) }) {
            var html: Preview?
            for bytes in parts(body, boundary: boundary) {
                guard budget > 0 else { break }
                guard let mime = split(bytes), let found = part(mime.body, mime.fields, depth: depth + 1, budget: &budget) else { continue }
                if found.plain { return found }
                if html == nil { html = found }
            }
            return html
        }
        guard type == "text/plain" || type == "text/html" else { return nil }
        let payload: Data
        switch fields["content-transfer-encoding"]?.trimmingCharacters(in: .whitespaces).lowercased() ?? "7bit" {
        case "7bit", "8bit", "binary": payload = body
        case "quoted-printable": payload = quotedPrintable(body)
        case "base64":
            let base64 = body.filter { $0 != 9 && $0 != 10 && $0 != 13 && $0 != 32 }
            // A partial fetch may end in the middle of a base64 group.
            guard let decoded = Data(base64Encoded: Data(base64.prefix(base64.count - base64.count % 4))) else { return nil }
            payload = decoded
        default: return nil
        }
        let text: String
        if let charset = parameter("charset", in: rawType), charset.lowercased() != "utf-8" && charset.lowercased() != "utf8" {
            let value = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
            guard value != kCFStringEncodingInvalidId, let decoded = String(data: payload, encoding: .init(rawValue: CFStringConvertEncodingToNSStringEncoding(value))) else { return nil }
            text = decoded
        } else { text = String(decoding: payload, as: UTF8.self) }
        let preview = (type == "text/plain" ? text : visibleHTML(text)).trimmingCharacters(in: .whitespacesAndNewlines)
        return preview.isEmpty ? nil : Preview(text: preview, plain: type == "text/plain")
    }

    private static func quotedPrintable(_ data: Data) -> Data {
        let bytes = Array(data)
        var out = Data(), i = 0
        while i < bytes.count {
            if bytes[i] == 61 {
                guard i + 2 < bytes.count else { break }
                if bytes[i + 1] == 13 && bytes[i + 2] == 10 { i += 3; continue }
                if let decoded = UInt8(String(decoding: bytes[(i+1)...(i+2)], as: UTF8.self), radix: 16) {
                    out.append(decoded); i += 3; continue
                }
            }
            out.append(bytes[i]); i += 1
        }
        return out
    }

    private static func parameter(_ key: String, in value: String) -> String? {
        MailConnection.capture(";[ \\t]*\(key)[ \\t]*=[ \\t]*\"([^\"]+)\"", in: value) ??
        MailConnection.capture(";[ \\t]*\(key)[ \\t]*=[ \\t]*([^\\s;]+)", in: value)
    }
    private static func hasParameter(_ key: String, in value: String) -> Bool {
        value.range(of: ";[ \\t]*\(key)(\\*[^=;]*)?[ \\t]*=", options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func parts(_ body: Data, boundary: String) -> [Data] {
        let token = Data("--\(boundary)".utf8)
        let closing = Data([45, 45])
        var offset = body.startIndex, start: Data.Index?, result: [Data] = []
        while result.count < 32, offset < body.endIndex, let hit = body.range(of: token, in: offset..<body.endIndex) {
            offset = hit.upperBound
            let atStart = hit.lowerBound == body.startIndex
            guard atStart || (hit.lowerBound >= body.startIndex + 2 && body[(hit.lowerBound - 2)..<hit.lowerBound].elementsEqual(crlf)) else { continue }
            let suffix = body[hit.upperBound...]
            let end = suffix.starts(with: closing)
            guard end || suffix.starts(with: crlf) else { continue }
            if let start, hit.lowerBound >= start + 2 { result.append(Data(body[start..<(hit.lowerBound - 2)])) }
            if end { return result }
            start = hit.upperBound + 2
        }
        if let start, start < body.endIndex, result.count < 32 { result.append(Data(body[start...])) }
        return result
    }

    private static func visibleHTML(_ raw: String) -> String {
        var text = raw.replacingOccurrences(of: #"(?is)<(head|script|style|iframe|object|svg)\b[^>]*>.*?(?:</\1\s*>|$)"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?s)<!--.*?(?:-->|$)"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?is)<(?:br\b|/(?:p|div|tr|li)\b)[^>]*>"#, with: "\n", options: .regularExpression)
        text = text.replacingOccurrences(of: #"<[^>]*(?:>|$)"#, with: "", options: .regularExpression)
        let entities = try! NSRegularExpression(pattern: #"&(#x[0-9a-fA-F]{1,6}|#[0-9]{1,7}|amp|lt|gt|quot|apos|nbsp);"#)
        let result = NSMutableString(string: text)
        for match in entities.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            let entity = result.substring(with: match.range(at: 1))
            let values = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " "]
            let scalar = entity.hasPrefix("#x") ? UInt32(entity.dropFirst(2), radix: 16) : UInt32(entity.dropFirst())
            let value = values[entity] ?? scalar.flatMap(Unicode.Scalar.init).map(String.init)
            if let value { result.replaceCharacters(in: match.range, with: value) }
        }
        return (result as String).replacingOccurrences(of: #"[\t ]+"#, with: " ", options: .regularExpression)
    }
}
