// The local API: parsing, the router's checks and answers, the token file. Keys here are the public RFC 6238 test
// secret or random dummies; the API token is a made-up value.
import XCTest
@testable import TwoFACore

private let rfcKey = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ" // "12345678901234567890"
private let token = String(repeating: "ab", count: 32)
/// RFC 6238 appendix B: at 59 s the SHA1 code is 94287082, so 287082 with 6 digits; 1 second left.
private let at59 = Date(timeIntervalSince1970: 59)
private func randomKey() -> String { Base32.encode(Data((0..<20).map { _ in UInt8.random(in: 0...255) })) }

private func request(_ target: String, method: String = "GET", host: String? = "127.0.0.1:47321",
                     auth: String? = "Bearer \(token)", extra: [String] = []) -> HTTPRequest {
    var lines = ["\(method) \(target) HTTP/1.1"]
    if let host { lines.append("Host: \(host)") }
    if let auth { lines.append("Authorization: \(auth)") }
    lines += extra
    let raw = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    guard case .complete(let parsed) = HTTPRequest.parse(raw) else { fatalError("test request did not parse") }
    return parsed
}

private func json(_ response: HTTPResponse) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] ?? [:]
}

final class HTTPRequestParseTests: XCTestCase {
    func testParsesTheRequestLineAndHeaders() throws {
        let raw = Data("GET /v1/code?account=alex%40example.com HTTP/1.1\r\nHost: 127.0.0.1:47321\r\nX-Two:  b c \r\n\r\n".utf8)
        guard case .complete(let r) = HTTPRequest.parse(raw) else { return XCTFail("not complete") }
        XCTAssertEqual(r.method, "GET")
        XCTAssertEqual(r.path, "/v1/code")
        XCTAssertEqual(r.query, "account=alex%40example.com")
        XCTAssertEqual(r.values("host"), ["127.0.0.1:47321"], "header names ignore case")
        XCTAssertEqual(r.values("X-TWO"), ["b c"], "values are trimmed")
        XCTAssertEqual(r.queryItems?.first?.value, "alex@example.com")
    }

    func testWaitsForTheEndOfTheHead() {
        XCTAssertEqual(HTTPRequest.parse(Data("GET / HTTP/1.1\r\nHost: x\r\n".utf8)), .incomplete)
        XCTAssertEqual(HTTPRequest.parse(Data()), .incomplete)
    }

    func testRejectsMalformedRequests() {
        for raw in ["GET /\r\n\r\n", "GET / HTTP/2\r\n\r\n", "GET  / HTTP/1.1\r\n\r\n", "GET http://evil/ HTTP/1.1\r\n\r\n",
                    "G@T / HTTP/1.1\r\n\r\n", "GET / HTTP/1.1\r\nNoColon\r\n\r\n", "GET / HTTP/1.1\r\nBad Name: x\r\n\r\n",
                    "GET / HTTP/1.1\r\nHost: a\r\n folded\r\n\r\n", "GET / HTTP/1.1\r\nHost: a\nX: b\r\n\r\n",
                    "GET /a\u{7f} HTTP/1.1\r\n\r\n"] {
            XCTAssertEqual(HTTPRequest.parse(Data(raw.utf8)), .invalid, raw.debugDescription)
        }
        XCTAssertEqual(HTTPRequest.parse(Data([0x47, 0x45, 0x54, 0x20, 0x2f, 0xff, 0x20]) + Data(" HTTP/1.1\r\n\r\n".utf8)), .invalid)
    }

    func testCapsTheRequestSize() {
        let long = "GET / HTTP/1.1\r\nX-Pad: " + String(repeating: "a", count: LocalAPI.maxRequestBytes) + "\r\n\r\n"
        XCTAssertEqual(HTTPRequest.parse(Data(long.utf8)), .tooLarge)
        XCTAssertEqual(HTTPRequest.parse(Data(String(repeating: "a", count: LocalAPI.maxRequestBytes).utf8)), .tooLarge,
                       "no end of head within the cap")
        let many = "GET / HTTP/1.1\r\n" + (0...LocalAPI.maxHeaders).map { "X-\($0): 1\r\n" }.joined() + "\r\n"
        XCTAssertEqual(HTTPRequest.parse(Data(many.utf8)), .tooLarge)
    }

    func testQueryDecodesLikeAForm() {
        let r = request("/v1/code?account=alex%2Bqa%40example.com&other=a+b%20c&flag")
        let items = try! XCTUnwrap(r.queryItems)
        XCTAssertEqual(items.map(\.name), ["account", "other", "flag"])
        XCTAssertEqual(items.map(\.value), ["alex+qa@example.com", "a b c", ""])
        XCTAssertNil(request("/v1/code?account=%zz").queryItems, "a broken escape is not guessed")
    }
}

final class ConstantTimeTests: XCTestCase {
    func testEquals() {
        XCTAssertTrue(ConstantTime.equals(token, String(repeating: "ab", count: 32)))
        XCTAssertTrue(ConstantTime.equals("", ""))
        XCTAssertFalse(ConstantTime.equals(token, String(repeating: "ab", count: 31) + "ac"))
        XCTAssertFalse(ConstantTime.equals(token, String(token.dropLast())))
        XCTAssertFalse(ConstantTime.equals(token, token + "0"))
        XCTAssertFalse(ConstantTime.equals("", "a"))
    }
}

final class LocalAPIRouterTests: XCTestCase {
    private let router = LocalAPIRouter(token: token)
    private var book: [Account] = []
    private let disabledKey = randomKey()

    override func setUp() {
        book = [
            Account(issuer: "Oxen stg", name: "alex+qa@example.com", secret: rfcKey, apiEnabled: true),
            Account(issuer: "GitHub", name: "", secret: randomKey(), digits: 8, period: 60, apiEnabled: true),
            Account(issuer: "Bank", name: "private@example.com", secret: disabledKey),
            Account(issuer: "A", name: "twin", secret: randomKey(), apiEnabled: true),
            Account(issuer: "B", name: "twin", secret: randomKey(), profile: "Work", apiEnabled: true),
            Account(issuer: "C", name: "twin", secret: randomKey(), profile: "Other"), // not enabled: does not count
            Account(issuer: "Space", name: "two words", secret: randomKey(), apiEnabled: true),
        ]
    }

    private func handle(_ r: HTTPRequest, locked: Bool = false) -> LocalAPIRouter.Outcome {
        router.handle(r, accounts: book, locked: locked, now: at59)
    }

    func testCodeOfAnEnabledAccount() {
        let out = handle(request("/v1/code?account=alex%2Bqa%40example.com"))
        XCTAssertEqual(out.response.status, 200)
        XCTAssertEqual(json(out.response) as NSDictionary,
                       ["account": "alex+qa@example.com", "code": "287082", "expiresIn": 1] as NSDictionary)
        XCTAssertEqual(out.account, "alex+qa@example.com")
        XCTAssertEqual(handle(request("/v1/code?account=two+words")).response.status, 200)
        XCTAssertEqual(handle(request("/v1/code?account=GitHub")).response.status, 200, "no name: known by its issuer")
        XCTAssertEqual((json(handle(request("/v1/code?account=GitHub")).response)["code"] as? String)?.count, 8)
    }

    func testListShowsOnlyEnabledAccounts() {
        let out = handle(request("/v1/accounts"))
        XCTAssertEqual(out.response.status, 200)
        let list = json(out.response)["accounts"] as? [[String: Any]] ?? []
        XCTAssertEqual(list.map { $0["account"] as? String }, ["alex+qa@example.com", "GitHub", "twin", "twin", "two words"])
        XCTAssertEqual(list[0] as NSDictionary, ["account": "alex+qa@example.com", "issuer": "Oxen stg", "digits": 6, "period": 30] as NSDictionary)
        XCTAssertEqual(list[1] as NSDictionary, ["account": "GitHub", "issuer": "GitHub", "digits": 8, "period": 60] as NSDictionary)
        XCTAssertEqual(Set(list.flatMap(\.keys)), ["account", "issuer", "digits", "period"])
    }

    func testUnknownDisabledAndAmbiguousAccounts() {
        let unknown = handle(request("/v1/code?account=nobody"))
        XCTAssertEqual(unknown.response.status, 404)
        XCTAssertEqual(json(unknown.response) as NSDictionary, ["error": "not_found"] as NSDictionary)
        XCTAssertEqual(handle(request("/v1/code?account=private%40example.com")).response.status, 404, "not opted in")
        XCTAssertEqual(handle(request("/v1/code?account=Alex%2Bqa%40example.com")).response.status, 404, "exact match")
        let twin = handle(request("/v1/code?account=twin"))
        XCTAssertEqual(twin.response.status, 409, "two enabled entries, in different profiles")
        XCTAssertEqual(json(twin.response) as NSDictionary, ["error": "ambiguous"] as NSDictionary)
    }

    func testMissingOrBrokenAccountParameter() {
        for target in ["/v1/code", "/v1/code?account=", "/v1/code?other=1", "/v1/code?account=a&account=b", "/v1/code?account=%zz"] {
            let out = handle(request(target))
            XCTAssertEqual(out.response.status, 400, target)
            XCTAssertEqual(json(out.response) as NSDictionary, ["error": "bad_request"] as NSDictionary)
        }
    }

    func testLockedAppAnswersNothing() {
        for target in ["/v1/accounts", "/v1/code?account=alex%2Bqa%40example.com", "/v1/code?account=nobody", "/v1/code?account=twin"] {
            let out = handle(request(target), locked: true)
            XCTAssertEqual(out.response.status, 423, target)
            XCTAssertEqual(json(out.response) as NSDictionary, ["error": "locked"] as NSDictionary)
            XCTAssertNil(out.account)
        }
    }

    func testBrowserRequestsAreRefused() {
        let out = handle(request("/v1/accounts", extra: ["Origin: http://127.0.0.1:47321"]))
        XCTAssertEqual(out.response.status, 403)
        XCTAssertEqual(json(out.response) as NSDictionary, ["error": "forbidden"] as NSDictionary)
        XCTAssertEqual(handle(request("/v1/accounts", extra: ["origin: null"])).response.status, 403)
        XCTAssertEqual(handle(request("/v1/accounts", auth: nil, extra: ["Origin: https://evil.example"])).response.status, 403,
                       "Origin is checked before the token")
    }

    func testHostMustBeLoopbackOnThisPort() {
        XCTAssertEqual(handle(request("/v1/accounts", host: "localhost:47321")).response.status, 200)
        XCTAssertEqual(handle(request("/v1/accounts", host: "LOCALHOST:47321")).response.status, 200)
        for host in ["evil.example:47321", "127.0.0.1", "localhost", "127.0.0.1:80", "127.0.0.2:47321", "[::1]:47321", ""] {
            XCTAssertEqual(handle(request("/v1/accounts", host: host)).response.status, 403, host)
        }
        XCTAssertEqual(handle(request("/v1/accounts", host: nil)).response.status, 403, "no Host")
        XCTAssertEqual(handle(request("/v1/accounts", extra: ["Host: 127.0.0.1:47321"])).response.status, 403, "two Hosts")
        XCTAssertEqual(handle(request("/v1/accounts", host: nil, auth: nil)).response.status, 403, "Host before the token")
        let otherPort = LocalAPIRouter(token: token, port: 5000)
        XCTAssertEqual(otherPort.handle(request("/v1/accounts", host: "127.0.0.1:5000"), accounts: book, locked: false, now: at59).response.status, 200)
    }

    func testOnlyGet() {
        for method in ["POST", "PUT", "DELETE", "HEAD", "OPTIONS", "get"] {
            let out = handle(request("/v1/accounts", method: method))
            XCTAssertEqual(out.response.status, 405, method)
            XCTAssertEqual(out.response.headers, [HTTPHeader("Allow", "GET")])
            XCTAssertEqual(json(out.response) as NSDictionary, ["error": "method_not_allowed"] as NSDictionary)
        }
    }

    func testTokenIsRequired() {
        let wrong = String(repeating: "ab", count: 31) + "ac"
        for auth in [nil, "", "Bearer", "Bearer ", "Bearer \(wrong)", "Basic \(token)", "Bearer \(token)x", "\(token)",
                     "Bearer \(token.uppercased())"] as [String?] {
            let out = handle(request("/v1/accounts", auth: auth))
            XCTAssertEqual(out.response.status, 401, auth ?? "nil")
            XCTAssertEqual(json(out.response) as NSDictionary, ["error": "unauthorized"] as NSDictionary)
        }
        XCTAssertEqual(handle(request("/v1/accounts", extra: ["Authorization: Bearer \(token)"])).response.status, 401, "two tokens")
        XCTAssertEqual(handle(request("/v1/accounts", auth: "bearer \(token)")).response.status, 200, "scheme ignores case")
        XCTAssertEqual(handle(request("/v1/code?account=nobody", auth: nil)).response.status, 401, "token before lookup")
        XCTAssertEqual(LocalAPIRouter(token: "").handle(request("/v1/accounts", auth: "Bearer "), accounts: book, locked: false, now: at59)
            .response.status, 401, "an empty token never matches")
    }

    func testUnknownPaths() {
        for target in ["/", "/v1", "/v1/accounts/", "/v1/codes", "/v2/code", "/V1/accounts"] {
            let out = handle(request(target))
            XCTAssertEqual(out.response.status, 404, target)
            XCTAssertEqual(json(out.response) as NSDictionary, ["error": "not_found"] as NSDictionary)
        }
    }

    /// Every answer, on the wire: JSON, closes, no CORS, and never a key or the token.
    func testNoSecretInAnyResponse() {
        let targets = ["/v1/accounts", "/v1/code?account=alex%2Bqa%40example.com", "/v1/code?account=GitHub",
                       "/v1/code?account=private%40example.com", "/v1/code?account=twin", "/v1/code", "/nope"]
        var responses: [HTTPResponse] = []
        for target in targets {
            for locked in [false, true] {
                responses.append(handle(request(target), locked: locked).response)
                responses.append(handle(request(target, auth: "Bearer wrong"), locked: locked).response)
                responses.append(handle(request(target, method: "POST"), locked: locked).response)
                responses.append(handle(request(target, extra: ["Origin: http://x"]), locked: locked).response)
                responses.append(handle(request(target, host: "evil:47321"), locked: locked).response)
            }
        }
        responses += [LocalAPIRouter.badRequest, LocalAPIRouter.tooLarge]
        let secrets = book.map(\.secret) + [token]
        for response in responses {
            let wire = String(decoding: response.serialized(), as: UTF8.self)
            for secret in secrets {
                XCTAssertFalse(wire.localizedCaseInsensitiveContains(secret), "secret in a \(response.status) response")
            }
            XCTAssertFalse(wire.localizedCaseInsensitiveContains("Access-Control"))
            XCTAssertTrue(wire.contains("Content-Type: application/json\r\n"))
            XCTAssertTrue(wire.contains("Connection: close\r\n"))
            XCTAssertTrue(wire.contains("Content-Length: \(response.body.count)\r\n"))
            XCTAssertNotNil(try? JSONSerialization.jsonObject(with: response.body), "body is JSON")
        }
    }

    func testWireFormat() {
        let wire = String(decoding: HTTPResponse.error(423, "locked").serialized(), as: UTF8.self)
        XCTAssertTrue(wire.hasPrefix("HTTP/1.1 423 Locked\r\n"))
        XCTAssertTrue(wire.hasSuffix("\r\n\r\n{\"error\":\"locked\"}"))
    }
}

final class APITokenTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("2fa-api-\(UUID().uuidString)/2fa-auth")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir.deletingLastPathComponent())
    }

    private func mode(_ url: URL) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    func testCreatesOnceThenReuses() throws {
        let first = try APIToken.loadOrCreate(in: dir)
        XCTAssertTrue(APIToken.isValid(first))
        XCTAssertEqual(first.count, 64)
        let file = dir.appendingPathComponent(APIToken.fileName)
        XCTAssertEqual(try mode(dir), 0o700)
        XCTAssertEqual(try mode(file), 0o600)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), first)
        XCTAssertEqual(try APIToken.loadOrCreate(in: dir), first)
        XCTAssertNotEqual(try APIToken.loadOrCreate(in: dir.appendingPathExtension("2")), first, "random per file")
    }

    func testReadsATokenWithANewlineAndTightensPermissions() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let file = dir.appendingPathComponent(APIToken.fileName)
        try Data((token + "\n").utf8).write(to: file)
        chmod(file.path, 0o644)
        XCTAssertEqual(try APIToken.loadOrCreate(in: dir), token)
        XCTAssertEqual(try mode(dir), 0o700)
        XCTAssertEqual(try mode(file), 0o600)
    }

    func testReplacesADamagedToken() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(APIToken.fileName)
        try Data("short".utf8).write(to: file)
        let replaced = try APIToken.loadOrCreate(in: dir)
        XCTAssertTrue(APIToken.isValid(replaced))
        XCTAssertEqual(try mode(file), 0o600)
    }

    func testRefusesASymlink() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent("elsewhere")
        try Data(token.utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent(APIToken.fileName), withDestinationURL: target)
        XCTAssertThrowsError(try APIToken.loadOrCreate(in: dir))
    }

    func testValidity() {
        XCTAssertTrue(APIToken.isValid(token))
        XCTAssertFalse(APIToken.isValid(token.uppercased()))
        XCTAssertFalse(APIToken.isValid(String(token.dropLast())))
        XCTAssertFalse(APIToken.isValid(String(repeating: "g", count: 64)))
    }
}

final class AccountAPIFlagTests: XCTestCase {
    func testOldListsLoadWithTheAPIOff() throws {
        let old = #"{"version":1,"accounts":[{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","issuer":"GitHub","name":"alex","group":"","secret":"\#(rfcKey)","digits":6,"period":30,"algorithm":"SHA1","profile":""}]}"#
        let storage = InMemoryStorage()
        try storage.save(Data(old.utf8))
        let book = try AccountBook(storage: storage)
        XCTAssertEqual(book.accounts.map(\.apiEnabled), [false])
    }

    func testEditSetsTheFlagAndItIsSaved() throws {
        let storage = InMemoryStorage()
        let book = try AccountBook(storage: storage)
        let account = try book.add(AccountDraft(issuer: "GitHub", name: "alex", secret: rfcKey))
        XCTAssertFalse(account.apiEnabled, "new accounts start with the API off")
        try book.update(account.id, issuer: "GitHub", name: "alex", group: "", apiEnabled: true)
        XCTAssertEqual(try AccountBook(storage: storage).accounts.map(\.apiEnabled), [true])
        try book.update(account.id, issuer: "GitHub", name: "alex2", group: "")
        XCTAssertEqual(book.accounts.map(\.apiEnabled), [true], "left alone when not given")
        try book.update(account.id, issuer: "GitHub", name: "alex2", group: "", apiEnabled: false)
        XCTAssertEqual(book.accounts.map(\.apiEnabled), [false])
    }

    func testRestoredBackupsComeBackWithTheAPIOff() throws {
        let file = try Backup.encrypt([Account(issuer: "GitHub", secret: rfcKey, apiEnabled: true)], password: "correct horse", iterations: 1_000)
        let book = try AccountBook(storage: InMemoryStorage())
        _ = try book.importDrafts(try Backup.decrypt(file, password: "correct horse"))
        XCTAssertEqual(book.accounts.map(\.apiEnabled), [false])
    }
}

/// The real listener over TCP, on a free port (never the app's 47321), with an in-memory list.
final class LocalAPIServerTests: XCTestCase {
    private var server: LocalAPIServer!
    private var port: UInt16 = 0
    private var logs: [LocalAPIServer.LogEntry] { logBox.entries }
    private let logBox = LogBox()

    final class LogBox: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [LocalAPIServer.LogEntry] = []
        var entries: [LocalAPIServer.LogEntry] { lock.withLock { stored } }
        func add(_ e: LocalAPIServer.LogEntry) { lock.withLock { stored.append(e) } }
    }

    override func setUpWithError() throws {
        let accounts = [Account(issuer: "Oxen stg", name: "qa@example.com", secret: rfcKey, apiEnabled: true)]
        let box = logBox
        server = LocalAPIServer(token: token, port: 0, readTimeout: 0.5,
                                snapshot: { .init(accounts: accounts, locked: false) }, log: { box.add($0) })
        let ready = expectation(description: "ready")
        let portBox = LogBoxPort()
        try server.start { state in
            if case .ready(let p) = state { portBox.port = p; ready.fulfill() }
        }
        wait(for: [ready], timeout: 5)
        port = portBox.port
        XCTAssertNotEqual(port, 0)
    }

    final class LogBoxPort: @unchecked Sendable { var port: UInt16 = 0 }

    override func tearDown() { server.stop() }

    private func get(_ path: String, headers: [String: String] = ["Authorization": "Bearer \(token)"]) throws -> (Int, [String: Any], HTTPURLResponse) {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let done = expectation(description: path)
        nonisolated(unsafe) var result: (Data?, URLResponse?)
        URLSession(configuration: .ephemeral).dataTask(with: req) { d, r, _ in result = (d, r); done.fulfill() }.resume()
        wait(for: [done], timeout: 5)
        let http = try XCTUnwrap(result.1 as? HTTPURLResponse)
        let body = (try? JSONSerialization.jsonObject(with: result.0 ?? Data())) as? [String: Any] ?? [:]
        return (http.statusCode, body, http)
    }

    func testServesCodesOverTCP() throws {
        let (status, body, http) = try get("/v1/code?account=qa%40example.com")
        XCTAssertEqual(status, 200)
        XCTAssertEqual(body["account"] as? String, "qa@example.com")
        XCTAssertEqual((body["code"] as? String)?.count, 6)
        XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertNil(http.value(forHTTPHeaderField: "Access-Control-Allow-Origin"))
        XCTAssertEqual(try get("/v1/accounts", headers: [:]).0, 401)
        XCTAssertEqual(try get("/v1/accounts", headers: ["Authorization": "Bearer \(token)", "Origin": "http://evil"]).0, 403)
        let entry = try XCTUnwrap(logs.first { $0.status == 200 })
        XCTAssertEqual(entry.method, "GET")
        XCTAssertEqual(entry.path, "/v1/code", "the log has no query")
        XCTAssertEqual(entry.account, "qa@example.com")
    }

    func testListensOnIPv4LoopbackOnly() throws {
        XCTAssertNotNil(rawExchange(host: "127.0.0.1", send: Data()), "connects on 127.0.0.1")
        XCTAssertNil(rawExchange(host: "::1", send: Data()), "nothing on ::1")
        let lsof = Process()
        lsof.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        lsof.arguments = ["-nP", "-a", "-p", "\(getpid())", "-iTCP:\(port)", "-sTCP:LISTEN"]
        let pipe = Pipe()
        lsof.standardOutput = pipe
        try lsof.run()
        lsof.waitUntilExit()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertTrue(out.contains("127.0.0.1:\(port) (LISTEN)"), out)
        XCTAssertFalse(out.contains("*:\(port)"), out)
    }

    func testOversizedAndGarbageRequests() throws {
        let big = Data(("GET / HTTP/1.1\r\nX: " + String(repeating: "a", count: 9000)).utf8)
        let tooLarge = String(decoding: try XCTUnwrap(rawExchange(host: "127.0.0.1", send: big)), as: UTF8.self)
        XCTAssertTrue(tooLarge.hasPrefix("HTTP/1.1 413 "), tooLarge)
        let garbage = String(decoding: try XCTUnwrap(rawExchange(host: "127.0.0.1", send: Data("hello\r\n\r\n".utf8))), as: UTF8.self)
        XCTAssertTrue(garbage.hasPrefix("HTTP/1.1 400 "), garbage)
    }

    func testSlowClientIsDropped() throws {
        let start = Date()
        let answer = try XCTUnwrap(rawExchange(host: "127.0.0.1", send: Data("GET /v1/accounts HTTP/1.1\r\n".utf8)))
        XCTAssertTrue(answer.isEmpty, "closed without an answer")
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    /// Quitting and reopening the app right after a test run must not find the port still taken.
    func testRestartsOnTheSamePortRightAfterServing() throws {
        XCTAssertEqual(try get("/v1/accounts").0, 200)
        XCTAssertEqual(try get("/v1/accounts").0, 200)
        let stopped = expectation(description: "stopped")
        let first = server!
        server = LocalAPIServer(token: token, port: port, snapshot: { .init(accounts: [], locked: false) })
        // Stop the first one and give Network a moment to cancel it.
        first.stop()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { stopped.fulfill() }
        wait(for: [stopped], timeout: 2)
        let again = expectation(description: "ready again")
        nonisolated(unsafe) var outcome: LocalAPIServer.State?
        try server.start { state in
            if outcome == nil, state != .stopped { outcome = state; again.fulfill() }
        }
        wait(for: [again], timeout: 5)
        XCTAssertEqual(outcome, .ready(port: port))
    }

    /// A second listener on a port in use fails (the app then turns the API off with a message), it never shares it.
    func testSecondListenerOnTheSamePortFails() throws {
        let second = LocalAPIServer(token: token, port: port, snapshot: { .init(accounts: [], locked: false) })
        let failed = expectation(description: "failed")
        nonisolated(unsafe) var outcome: LocalAPIServer.State?
        try second.start { state in
            if outcome == nil, state != .stopped { outcome = state; failed.fulfill() }
        }
        wait(for: [failed], timeout: 5)
        second.stop()
        XCTAssertEqual(outcome, .failed("address in use"))
    }

    /// Connects, sends, reads until the server closes. Nil when the connection is refused.
    private func rawExchange(host: String, send: Data) -> Data? {
        let v6 = host.contains(":")
        let fd = socket(v6 ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var tv = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let connected: Int32
        if v6 {
            var addr = sockaddr_in6()
            addr.sin6_family = sa_family_t(AF_INET6)
            addr.sin6_port = port.bigEndian
            inet_pton(AF_INET6, host, &addr.sin6_addr)
            connected = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
        } else {
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            inet_pton(AF_INET, host, &addr.sin_addr)
            connected = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        }
        guard connected == 0 else { return nil }
        if send.isEmpty { return Data() }
        _ = send.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, send.count, 0) }
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = recv(fd, &buffer, buffer.count, 0)
            if n <= 0 { break }
            out.append(contentsOf: buffer[0..<n])
        }
        return out
    }
}
