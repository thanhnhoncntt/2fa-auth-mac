// The local API's pure parts: HTTP request parsing, the router and the JSON responses. A test tool on this Mac asks
// for the current code of accounts the user opted in. Never put a key or the API token in a response, an error or a
// log; the only secret-derived value that leaves is the current code, in the body of a 200 for /v1/code.
import Foundation

public enum LocalAPI {
    /// The fixed port; the app only ever listens on 127.0.0.1.
    public static let port: UInt16 = 47321
    /// The whole request head (request line + headers) must fit in this.
    public static let maxRequestBytes = 8 * 1024
    /// A connection that has not sent a whole request head by then is closed.
    public static let readTimeout: TimeInterval = 5
    public static let maxHeaders = 64
}

// MARK: request

public struct HTTPHeader: Equatable, Sendable {
    public let name: String
    public let value: String
    public init(_ name: String, _ value: String) {
        self.name = name
        self.value = value
    }
}

public struct HTTPRequest: Equatable, Sendable {
    public let method: String
    /// The request target as sent: "/v1/code?account=alex%40example.com".
    public let target: String
    public let headers: [HTTPHeader]

    public enum Parse: Equatable, Sendable {
        /// The head has not ended yet: read more.
        case incomplete
        case complete(HTTPRequest)
        case invalid
        case tooLarge
    }

    /// The path, without the query: "/v1/code".
    public var path: String { target.firstIndex(of: "?").map { String(target[..<$0]) } ?? target }

    /// The raw query after "?", if any.
    public var query: String? { target.firstIndex(of: "?").map { String(target[target.index(after: $0)...]) } }

    /// Every value of a header, matched without regard to case.
    public func values(_ name: String) -> [String] {
        headers.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map(\.value)
    }

    /// The query's name/value pairs, decoded as an HTML form does ("+" is a space, then percent-decoding), so
    /// "alex+qa@example.com" must be sent as "alex%2Bqa%40example.com". Nil when an escape is broken.
    public var queryItems: [(name: String, value: String)]? {
        guard let query, !query.isEmpty else { return [] }
        var items: [(name: String, value: String)] = []
        for pair in query.split(separator: "&", omittingEmptySubsequences: true) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let name = Self.formDecode(parts[0]),
                  let value = parts.count > 1 ? Self.formDecode(parts[1]) : "" else { return nil }
            items.append((name, value))
        }
        return items
    }

    private static func formDecode(_ s: Substring) -> String? {
        s.replacingOccurrences(of: "+", with: " ").removingPercentEncoding
    }

    private static let terminator = Data("\r\n\r\n".utf8)
    private static let tokenChars = Set("!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")

    /// Parses the request head from the bytes read so far. A body, if any, is ignored: only GET is served.
    public static func parse(_ data: Data, maxBytes: Int = LocalAPI.maxRequestBytes) -> Parse {
        guard let end = data.range(of: terminator) else {
            return data.count >= maxBytes ? .tooLarge : .incomplete
        }
        let headCount = end.upperBound - data.startIndex
        if headCount > maxBytes { return .tooLarge }
        guard let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else { return .invalid }
        let lines = head.components(separatedBy: "\r\n")
        let requestLine = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard requestLine.count == 3 else { return .invalid }
        let method = String(requestLine[0]), target = String(requestLine[1]), version = requestLine[2]
        guard !method.isEmpty, method.allSatisfy(tokenChars.contains),
              target.hasPrefix("/"), !target.contains(where: isControl),
              version == "HTTP/1.1" || version == "HTTP/1.0" else { return .invalid }
        let headerLines = lines.dropFirst()
        guard headerLines.count <= LocalAPI.maxHeaders else { return .tooLarge }
        var headers: [HTTPHeader] = []
        for line in headerLines {
            // No obsolete line folding, no space before the colon, no control characters.
            guard let colon = line.firstIndex(of: ":") else { return .invalid }
            let name = line[..<colon]
            guard !name.isEmpty, name.allSatisfy(tokenChars.contains) else { return .invalid }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            guard !value.contains(where: isControl) else { return .invalid }
            headers.append(HTTPHeader(String(name), value))
        }
        return .complete(HTTPRequest(method: method, target: target, headers: headers))
    }

    private static func isControl(_ c: Character) -> Bool {
        c.unicodeScalars.contains { ($0.value < 0x20 && $0 != "\t") || $0.value == 0x7f }
    }
}

// MARK: response

public struct HTTPResponse: Equatable, Sendable {
    public let status: Int
    public let headers: [HTTPHeader]
    public let body: Data

    public init(status: Int, headers: [HTTPHeader] = [], body: Data) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    public static func json<T: Encodable>(_ status: Int, _ value: T, headers: [HTTPHeader] = []) -> HTTPResponse {
        HTTPResponse(status: status, headers: headers, body: (try? encoder.encode(value)) ?? Data("{}".utf8))
    }

    public static func error(_ status: Int, _ code: String, headers: [HTTPHeader] = []) -> HTTPResponse {
        json(status, ["error": code], headers: headers)
    }

    public static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 409: "Conflict"
        case 413: "Content Too Large"
        case 423: "Locked"
        default: "Internal Server Error"
        }
    }

    /// The bytes on the wire. Always JSON, never cached, one request per connection, no CORS headers.
    public func serialized() -> Data {
        var head = "HTTP/1.1 \(status) \(Self.reason(status))\r\n"
        head += "Content-Type: application/json\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "X-Content-Type-Options: nosniff\r\n"
        head += "Connection: close\r\n"
        for header in headers { head += "\(header.name): \(header.value)\r\n" }
        head += "\r\n"
        return Data(head.utf8) + body
    }
}

// MARK: constant-time compare

public enum ConstantTime {
    /// True when both strings have the same bytes. The time taken depends only on the lengths, not on where they differ.
    public static func equals(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var diff = UInt(bitPattern: x.count ^ y.count)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0
            let q = i < y.count ? y[i] : 0
            diff |= UInt(p ^ q)
        }
        return diff == 0
    }
}

// MARK: router

/// Decides the answer to one request. Checks run in this order: Origin, Host, method, token, path, lock, account.
public struct LocalAPIRouter: Sendable {
    public let token: String
    public let port: UInt16

    public init(token: String, port: UInt16 = LocalAPI.port) {
        self.token = token
        self.port = port
    }

    public struct Outcome: Equatable, Sendable {
        public let response: HTTPResponse
        /// The account label the request was about, for the log; nil when none was looked up.
        public let account: String?
    }

    private struct AccountInfo: Encodable {
        let account: String
        let issuer: String
        let digits: Int
        let period: Int
    }

    private struct AccountList: Encodable { let accounts: [AccountInfo] }

    private struct CodeAnswer: Encodable {
        let account: String
        let code: String
        let expiresIn: Int
    }

    public static let badRequest = HTTPResponse.error(400, "bad_request")
    public static let tooLarge = HTTPResponse.error(413, "too_large")

    /// The name the API knows an account by: its name, or its issuer when it has no name (as the list shows it).
    public static func apiName(of account: Account) -> String { account.title }

    public func handle(_ request: HTTPRequest, accounts: [Account], locked: Bool, now: Date) -> Outcome {
        func done(_ response: HTTPResponse, _ account: String? = nil) -> Outcome { Outcome(response: response, account: account) }

        // A browser always sends Origin on cross-site requests: no web page gets an answer.
        if !request.values("Origin").isEmpty { return done(.error(403, "forbidden")) }
        // DNS rebinding: a page on evil.example that resolves to 127.0.0.1 still sends its own Host.
        let hosts = request.values("Host")
        guard hosts.count == 1, ["127.0.0.1:\(port)", "localhost:\(port)"].contains(hosts[0].lowercased()) else {
            return done(.error(403, "forbidden"))
        }
        guard request.method == "GET" else {
            return done(.error(405, "method_not_allowed", headers: [HTTPHeader("Allow", "GET")]))
        }
        guard authorized(request) else {
            return done(.error(401, "unauthorized", headers: [HTTPHeader("WWW-Authenticate", "Bearer")]))
        }
        let path = request.path
        guard path == "/v1/accounts" || path == "/v1/code" else { return done(.error(404, "not_found")) }
        // Before any lookup, so a locked app does not even tell which names exist.
        if locked { return done(.error(423, "locked")) }

        let enabled = accounts.filter(\.apiEnabled)
        if path == "/v1/accounts" {
            let list = enabled.map {
                AccountInfo(account: Self.apiName(of: $0), issuer: $0.issuer, digits: $0.digits, period: $0.period)
            }
            return done(.json(200, AccountList(accounts: list)))
        }

        guard let items = request.queryItems else { return done(Self.badRequest) }
        let wanted = items.filter { $0.name == "account" }.map(\.value)
        guard wanted.count == 1, let name = wanted.first, !name.isEmpty else { return done(Self.badRequest) }
        let found = enabled.filter { Self.apiName(of: $0) == name }
        guard !found.isEmpty else { return done(.error(404, "not_found"), name) }
        guard found.count == 1, let account = found.first else { return done(.error(409, "ambiguous"), name) }
        let code = account.code(at: now)
        guard code.allSatisfy(\.isNumber) else { return done(.error(500, "internal"), name) }
        return done(.json(200, CodeAnswer(account: name, code: code, expiresIn: account.secondsRemaining(at: now))), name)
    }

    /// Exactly one `Authorization: Bearer <token>` header with the right token.
    private func authorized(_ request: HTTPRequest) -> Bool {
        let values = request.values("Authorization")
        guard values.count == 1 else { return false }
        let parts = values[0].split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2, parts[0].caseInsensitiveCompare("Bearer") == .orderedSame else { return false }
        let presented = parts[1].trimmingCharacters(in: .whitespaces)
        return !token.isEmpty && ConstantTime.equals(presented, token)
    }
}
