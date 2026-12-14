// A tiny HTTP/1.1 server for LocalAPIRouter, bound to 127.0.0.1 only (never 0.0.0.0 or ::). One request per
// connection, a capped request head and a read timeout. It never logs: the owner passes a log closure that gets
// only the method, path (no query), account label and status.
import Foundation
import Network

public final class LocalAPIServer: @unchecked Sendable {
    public struct Snapshot: Sendable {
        public let accounts: [Account]
        public let locked: Bool
        public init(accounts: [Account], locked: Bool) {
            self.accounts = accounts
            self.locked = locked
        }
    }

    public enum State: Equatable, Sendable {
        case ready(port: UInt16)
        case failed(String)
        case stopped
    }

    /// One line per request; never the token, the code or a key.
    public struct LogEntry: Sendable {
        public let method: String
        public let path: String
        public let account: String?
        public let status: Int
    }

    public static let maxConnections = 8

    private let token: String
    private let port: UInt16
    private let readTimeout: TimeInterval
    private let snapshot: @Sendable () async -> Snapshot
    private let log: @Sendable (LogEntry) -> Void
    private let queue = DispatchQueue(label: "LocalAPIServer")
    private var listener: NWListener?
    private var boundPort: UInt16 = 0
    private var openConnections = 0

    /// `port` 0 picks a free port (tests); the app passes LocalAPI.port.
    public init(token: String, port: UInt16 = LocalAPI.port, readTimeout: TimeInterval = LocalAPI.readTimeout,
                snapshot: @escaping @Sendable () async -> Snapshot, log: @escaping @Sendable (LogEntry) -> Void = { _ in }) {
        self.token = token
        self.port = port
        self.readTimeout = readTimeout
        self.snapshot = snapshot
        self.log = log
    }

    public func start(onState: @escaping @Sendable (State) -> Void) throws {
        let parameters = NWParameters.tcp
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        parameters.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host("127.0.0.1"),
                                                     port: NWEndpoint.Port(rawValue: port) ?? .any)
        parameters.acceptLocalOnly = true
        parameters.includePeerToPeer = false
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            switch state {
            case .ready:
                let bound = listener?.port?.rawValue ?? 0
                self?.boundPort = bound
                onState(.ready(port: bound))
            case .failed(let error):
                listener?.cancel()
                onState(.failed(Self.describe(error)))
            case .cancelled:
                onState(.stopped)
            default:
                break
            }
        }
        queue.sync { self.listener = listener }
        listener.start(queue: queue)
    }

    public func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
        }
    }

    private static func describe(_ error: NWError) -> String {
        if case .posix(let code) = error, code == .EADDRINUSE { return "address in use" }
        return "\(error)"
    }

    // MARK: connections (all on `queue`)

    private func accept(_ connection: NWConnection) {
        guard openConnections < Self.maxConnections else {
            connection.cancel()
            return
        }
        openConnections += 1
        var finished = false
        let timeout = DispatchWorkItem { [weak connection] in connection?.cancel() }
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                guard !finished else { return }
                finished = true
                timeout.cancel()
                self?.openConnections -= 1
            default:
                break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + readTimeout, execute: timeout)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: LocalAPI.maxRequestBytes) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            switch HTTPRequest.parse(buffer) {
            case .incomplete:
                if isComplete || error != nil { connection.cancel() } else { self.receive(on: connection, buffer: buffer) }
            case .invalid:
                self.finish(connection, LocalAPIRouter.badRequest, LogEntry(method: "-", path: "-", account: nil, status: 400))
            case .tooLarge:
                self.finish(connection, LocalAPIRouter.tooLarge, LogEntry(method: "-", path: "-", account: nil, status: 413))
            case .complete(let request):
                self.answer(request, on: connection)
            }
        }
    }

    private func answer(_ request: HTTPRequest, on connection: NWConnection) {
        let router = LocalAPIRouter(token: token, port: boundPort)
        let snapshot = self.snapshot
        Task {
            let state = await snapshot()
            let outcome = router.handle(request, accounts: state.accounts, locked: state.locked, now: Date())
            let entry = LogEntry(method: String(request.method.prefix(16)), path: String(request.path.prefix(64)),
                                 account: outcome.account, status: outcome.response.status)
            self.queue.async { self.finish(connection, outcome.response, entry) }
        }
    }

    private func finish(_ connection: NWConnection, _ response: HTTPResponse, _ entry: LogEntry) {
        log(entry)
        connection.send(content: response.serialized(), contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { _ in connection.cancel() })
    }
}
