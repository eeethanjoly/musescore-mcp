import Foundation

/// Lecture minimale d'une requête HTTP/1.1, pour le dépôt de fichiers en Wi-Fi.
struct HTTPRequest: Equatable, Sendable {
    var method: String
    var path: String
    var query: [String: String]
    var headers: [String: String]

    var contentLength: Int { headers["content-length"].flatMap { Int($0) } ?? 0 }

    enum Parsed: Equatable {
        case incomplete
        case invalid
        /// La requête, et le nombre d'octets de l'en-tête (le corps commence après).
        case request(HTTPRequest, headerLength: Int)
    }

    static let maxHeader = 16 * 1024

    static func parse(_ data: Data) -> Parsed {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return data.count > maxHeader ? .invalid : .incomplete }
        guard let text = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else { return .invalid }
        var lines = text.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count == 3, first[2].hasPrefix("HTTP/1.") else { return .invalid }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return .invalid }
            headers[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        guard let parts = URLComponents(string: String(first[1])) else { return .invalid }
        var query: [String: String] = [:]
        for item in parts.queryItems ?? [] { query[item.name] = item.value ?? "" }
        let request = HTTPRequest(method: String(first[0]), path: parts.path, query: query, headers: headers)
        guard request.contentLength >= 0 else { return .invalid }
        return .request(request, headerLength: data.distance(from: data.startIndex, to: end.upperBound))
    }

    static func response(_ status: Int, _ body: String, type: String = "text/plain; charset=utf-8") -> Data {
        let reason = [200: "OK", 400: "Bad Request", 401: "Unauthorized", 404: "Not Found", 413: "Payload Too Large", 415: "Unsupported Media Type", 429: "Too Many Requests"][status] ?? "Error"
        let payload = Data(body.utf8)
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(payload.count)\r\nCache-Control: no-store\r\nX-Frame-Options: DENY\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + payload
    }
}
