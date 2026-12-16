import Foundation

/// Live updates while the app is open (server/src/live.ts): a WebSocket to the account's
/// object on the server, kept only while the app is in the foreground. When the assistant
/// queues a change the server sends `sync`, and the app syncs at once instead of on its next
/// open. Messages carry no data; the sync itself goes through `SyncEngine` as always.
///
/// The connection drops for ordinary reasons (every server deploy, the gym's Wi-Fi, iOS
/// suspending the app), so reconnecting is the normal path: quick after a connection that
/// was up a while, backing off with jitter while the server can't be reached, at once when
/// the network comes back (`nudge`). A ping every 25 s, answered by the server without
/// waking anything, catches a connection that died silently.
public enum LiveMessage: Equatable, Sendable {
    /// The server accepted the socket; `pending` items are already waiting.
    case hello(pending: Int)
    /// The assistant queued something.
    case sync
    case pong
    /// From a newer server: ignored.
    case other

    public static let ping = "ping"

    public static func parse(_ text: String) -> LiveMessage {
        if text == "pong" { return .pong }
        struct Wire: Decodable { var t: String; var pending: Int? }
        guard let w = try? JSONDecoder().decode(Wire.self, from: Data(text.utf8)) else { return .other }
        switch w.t {
        case "hello": return .hello(pending: max(0, w.pending ?? 0))
        case "sync": return .sync
        default: return .other
        }
    }
}

/// Seconds to wait before the next attempt: doubling from `base` to `cap`, each scaled by a
/// random 0.5–1 so phones dropped by the same deploy don't come back in step.
public struct LiveBackoff: Sendable, Equatable {
    public var base: Double
    public var cap: Double
    public private(set) var attempt = 0

    public init(base: Double = 0.5, cap: Double = 30) { self.base = base; self.cap = cap }

    public mutating func next(random: Double = .random(in: 0...1)) -> Double {
        let full = min(cap, base * pow(2, Double(attempt)))
        attempt += 1
        return full * (0.5 + 0.5 * min(1, max(0, random)))
    }

    public mutating func reset() { attempt = 0 }
}

/// One WebSocket connection, as `LiveLink` uses it (a fake in tests).
public protocol LiveSocket: AnyObject, Sendable {
    /// The next text message; throws once the connection is gone.
    func receive() async throws -> String
    func send(_ text: String) async throws
    /// Closes it; a waiting `receive` throws.
    func close()
    /// The HTTP status when the server refused the upgrade (401, 409, 429…), else nil.
    var refusedStatus: Int? { get }
    /// The refusal's Retry-After, in seconds.
    var retryAfter: Double? { get }
}

public actor LiveLink {
    public struct Timing: Sendable {
        /// How long the server has to say hello after the socket opens.
        public var helloWait: Double = 10
        public var pingEvery: Double = 25
        public var pongWait: Double = 10
        /// A connection up this long counts as healthy: the next attempt starts the backoff over.
        public var healthyAfter: Double = 20
        public var backoff = LiveBackoff()
        public init() {}
    }

    /// Why `run` gave up (until the app calls it again).
    public enum Stop: Equatable, Sendable {
        case cancelled
        /// No account on the phone, or the server doesn't have it yet (the first sync makes it).
        case noAccount
        /// The server doesn't know this token any more.
        case unauthorized
        /// A server without live updates (older or self-hosted): the other sync moments still work.
        case unsupported
    }

    let db: AppDatabase
    let open: @Sendable (URLRequest) -> LiveSocket
    var timing: Timing

    /// Whether the server has said hello on the current connection.
    public private(set) var connected = false
    private var socket: LiveSocket?
    private var nudged = false
    private var heardPong = false
    private var wake: CheckedContinuation<Void, Never>?
    private var pauseTimer: Task<Void, Never>?

    public init(db: AppDatabase, timing: Timing = Timing(), open: @escaping @Sendable (URLRequest) -> LiveSocket = URLSessionLiveSocket.open) {
        self.db = db; self.timing = timing; self.open = open
    }

    /// The socket request for an account: its server with ws(s), and the phone's token.
    public static func request(_ account: AccountSettings) -> URLRequest? {
        guard var parts = URLComponents(url: account.server.appending(path: "api/live/socket"), resolvingAgainstBaseURL: false) else { return nil }
        switch parts.scheme {
        case "https": parts.scheme = "wss"
        case "http": parts.scheme = "ws"
        default: return nil
        }
        guard let url = parts.url, AccountToken(account.token) != nil else { return nil }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(account.token)", forHTTPHeaderField: "Authorization")
        return req
    }

    /// Connects and keeps reconnecting until cancelled (the app left the foreground) or the
    /// server says there's no point. `onSync` is called when there's something to fetch.
    public func run(onSync: @escaping @Sendable () -> Void) async -> Stop {
        var backoff = timing.backoff
        while !Task.isCancelled {
            guard let account = try? db.setting(.account, as: AccountSettings.self),
                  account.lastSyncAt != nil, let request = Self.request(account) else { return .noAccount }
            let socket = open(request)
            let started = ContinuousClock.now
            let healthy = await session(socket, onSync: onSync)
            if Task.isCancelled { break }

            var delay: Double
            switch socket.refusedStatus {
            case 401?, 403?: return .unauthorized
            case 404?, 426?, 501?: return .unsupported
            case 409?: return .noAccount
            case 429?: delay = max(socket.retryAfter ?? 60, backoff.next())
            default:
                if nudged || (healthy && ContinuousClock.now - started >= .seconds(timing.healthyAfter)) { backoff.reset() }
                delay = backoff.next()
            }
            if nudged { nudged = false; delay = 0 }
            if delay > 0 { await pause(delay) }
            nudged = false
        }
        return .cancelled
    }

    /// The network changed (back from no signal, Wi-Fi to cellular): stop waiting and
    /// reconnect now; an open connection may be dead, so it's replaced too.
    public func nudge() {
        nudged = true
        socket?.close()
        wakeUp()
    }

    // MARK: one connection

    /// Runs one connection until it drops or goes quiet. True if the server said hello.
    private func session(_ socket: LiveSocket, onSync: @escaping @Sendable () -> Void) async -> Bool {
        self.socket = socket
        connected = false
        heardPong = false
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.read(socket, onSync: onSync) }
            group.addTask { await self.watch(socket) }
            await group.next() // the connection dropped, or the watchdog gave up on it
            group.cancelAll()
            socket.close()
        }
        let hello = connected
        connected = false
        self.socket = nil
        return hello
    }

    private func read(_ socket: LiveSocket, onSync: @Sendable () -> Void) async {
        while !Task.isCancelled {
            guard let text = try? await socket.receive() else { return }
            switch LiveMessage.parse(text) {
            case .hello(let pending):
                connected = true
                if pending > 0 { onSync() } // waiting since before this connection
            case .sync: onSync()
            case .pong: heardPong = true
            case .other: break
            }
        }
    }

    /// Returns when the connection should be given up: no hello in time, or a ping unanswered.
    private func watch(_ socket: LiveSocket) async {
        guard await sleep(timing.helloWait), connected else { return }
        while true {
            guard await sleep(timing.pingEvery) else { return }
            heardPong = false
            do { try await socket.send(LiveMessage.ping) } catch { return }
            guard await sleep(timing.pongWait), heardPong else { return }
        }
    }

    /// False if cancelled.
    private func sleep(_ seconds: Double) async -> Bool {
        (try? await Task.sleep(for: .seconds(seconds))) != nil
    }

    // MARK: waiting between attempts

    private func pause(_ seconds: Double) async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                if Task.isCancelled || nudged { return c.resume() }
                wake = c
                pauseTimer = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(seconds))
                    await self?.wakeUp()
                }
            }
        } onCancel: {
            Task { await self.wakeUp() }
        }
    }

    private func wakeUp() {
        pauseTimer?.cancel()
        pauseTimer = nil
        wake?.resume()
        wake = nil
    }
}

/// `LiveSocket` over URLSession.
public final class URLSessionLiveSocket: LiveSocket, @unchecked Sendable {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15 // the handshake; the open socket is watched by pings
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    public static let open: @Sendable (URLRequest) -> LiveSocket = { URLSessionLiveSocket($0) }

    private let task: URLSessionWebSocketTask

    public init(_ request: URLRequest) {
        task = Self.session.webSocketTask(with: request)
        task.maximumMessageSize = 64 * 1024
        task.resume()
    }

    public func receive() async throws -> String {
        switch try await task.receive() {
        case .string(let s): return s
        case .data(let d): return String(decoding: d, as: UTF8.self)
        @unknown default: return ""
        }
    }

    public func send(_ text: String) async throws { try await task.send(.string(text)) }

    public func close() { task.cancel(with: .normalClosure, reason: nil) }

    public var refusedStatus: Int? {
        guard let r = task.response as? HTTPURLResponse, r.statusCode != 101 else { return nil }
        return r.statusCode
    }

    public var retryAfter: Double? {
        (task.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
    }
}
