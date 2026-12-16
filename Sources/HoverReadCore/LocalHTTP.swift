import Foundation

/// The small HTTP/1.1 subset the local API speaks: one request per connection, JSON in and out.
public enum LocalHTTP {
    public struct Request: Sendable, Equatable {
        public var method: String
        public var path: String
        public var query: [String: String]
        public var headers: [String: String]   // lower-cased names
        public var body: Data

        public init(method: String, path: String, query: [String: String] = [:], headers: [String: String] = [:], body: Data = Data()) {
            self.method = method
            self.path = path
            self.query = query
            self.headers = headers
            self.body = body
        }

        public var json: [String: Any]? { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] }
    }

    public enum Parse: Equatable {
        case complete(Request)
        case needMore
        case invalid
    }

    public static let maxBody = 2_000_000

    /// Parses what has arrived so far.
    public static func parse(_ data: Data) -> Parse {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return data.count > 16_384 ? .invalid : .needMore }
        guard let head = String(data: data[..<end.lowerBound], encoding: .utf8) else { return .invalid }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count == 3, first[2].hasPrefix("HTTP/1."), let target = URLComponents(string: String(first[1])) else { return .invalid }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return .invalid }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? -1
        guard length >= 0, length <= maxBody else { return .invalid }
        let body = data[end.upperBound...]
        guard body.count >= length else { return .needMore }
        var query: [String: String] = [:]
        for item in target.queryItems ?? [] { query[item.name] = item.value ?? "" }
        return .complete(Request(method: String(first[0]).uppercased(), path: target.path, query: query,
                                 headers: headers, body: Data(body.prefix(length))))
    }

    /// Why a request is refused, or nil to let it through. Requests must carry the token, and come
    /// from a local tool rather than a web page (no Origin header, Host is the loopback address), so a
    /// site you visit can't drive HoverRead through your browser.
    public static func refusal(_ r: Request, token: String, port: UInt16) -> (status: Int, message: String)? {
        if r.headers["origin"] != nil { return (403, "Requests from web pages are not accepted") }
        let host = r.headers["host"] ?? ""
        guard ["127.0.0.1:\(port)", "localhost:\(port)", "[::1]:\(port)"].contains(host) else { return (403, "Bad Host header") }
        guard !token.isEmpty, constantTimeEqual(r.headers["authorization"] ?? "", "Bearer " + token) else {
            return (401, "Missing or wrong token (Authorization: Bearer <token>)")
        }
        return nil
    }

    public static func response(_ status: Int, _ object: Any) -> Data {
        let body = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        let reason = [200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden",
                      404: "Not Found", 405: "Method Not Allowed", 422: "Unprocessable Entity", 500: "Internal Server Error"][status] ?? "OK"
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + body
    }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
