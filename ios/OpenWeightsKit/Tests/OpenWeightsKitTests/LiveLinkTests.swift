import Foundation
import Testing
@testable import OpenWeightsKit

/// A scripted connection: refused, or open with messages queued and then either dropped
/// or held open (answering pings or not) until closed.
final class FakeLiveSocket: LiveSocket, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [String]
    private var waiter: CheckedContinuation<String?, Never>?
    private var isClosed = false
    private var sentLog: [String] = []
    let refusedStatus: Int?
    let retryAfter: Double?
    let holdsOpen: Bool
    let answersPings: Bool

    init(refused: Int? = nil, retryAfter: Double? = nil, messages: [String] = [], holdsOpen: Bool = false, answersPings: Bool = true) {
        refusedStatus = refused; self.retryAfter = retryAfter; queue = messages
        self.holdsOpen = holdsOpen; self.answersPings = answersPings
    }

    static func hello(_ pending: Int = 0) -> String { #"{"t":"hello","pending":\#(pending)}"# }
    static let sync = #"{"t":"sync"}"#

    var sent: [String] { lock.withLock { sentLog } }
    var closed: Bool { lock.withLock { isClosed } }

    func receive() async throws -> String {
        let next: String? = await withCheckedContinuation { c in
            lock.withLock {
                if !queue.isEmpty { c.resume(returning: queue.removeFirst()) }
                else if isClosed || !holdsOpen || refusedStatus != nil { c.resume(returning: nil) }
                else { waiter = c }
            }
        }
        guard let next else { throw URLError(.networkConnectionLost) }
        return next
    }

    func push(_ message: String) {
        let w: CheckedContinuation<String?, Never>? = lock.withLock {
            if let w = waiter { waiter = nil; return w }
            queue.append(message); return nil
        }
        w?.resume(returning: message)
    }

    func send(_ text: String) async throws {
        lock.withLock { sentLog.append(text) }
        if text == "ping", answersPings { push("pong") }
    }

    func close() {
        let w: CheckedContinuation<String?, Never>? = lock.withLock { isClosed = true; defer { waiter = nil }; return waiter }
        w?.resume(returning: nil)
    }
}

/// Hands out the scripted sockets in order; past the end, refuses with 401 so `run` stops.
final class SocketScript: @unchecked Sendable {
    private let lock = NSLock()
    private var sockets: [FakeLiveSocket]
    private var opened: [FakeLiveSocket] = []
    private(set) var requests: [URLRequest] = []
    private var times: [ContinuousClock.Instant] = []

    init(_ sockets: [FakeLiveSocket]) { self.sockets = sockets }

    var all: [FakeLiveSocket] { lock.withLock { opened } }
    var openTimes: [ContinuousClock.Instant] { lock.withLock { times } }

    func open(_ request: URLRequest) -> LiveSocket {
        lock.withLock {
            requests.append(request)
            times.append(.now)
            let s = sockets.isEmpty ? FakeLiveSocket(refused: 401) : sockets.removeFirst()
            opened.append(s)
            return s
        }
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    var value: Int { lock.withLock { n } }
    func bump() { lock.withLock { n += 1 } }
}

/// Waits up to 5 s for `condition` (the suite shares the machine with every other test).
func eventually(_ condition: () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !(await condition()), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
}

@Suite(.serialized) struct LiveLinkTests {
    static let token = AccountToken.generate().string

    /// Milliseconds instead of seconds, so the tests run in well under a second each.
    static func fast() -> LiveLink.Timing {
        var t = LiveLink.Timing()
        t.helloWait = 0.1; t.pingEvery = 0.05; t.pongWait = 0.05; t.healthyAfter = 0.2
        t.backoff = LiveBackoff(base: 0.005, cap: 0.02)
        return t
    }

    static func link(_ script: SocketScript, timing: LiveLink.Timing = fast(), synced: Bool = true) throws -> LiveLink {
        let db = try AppDatabase.inMemory()
        var account = AccountSettings(token: token, server: URL(string: "https://openweights.example")!)
        if synced { account.lastSyncAt = .now }
        try db.setSetting(.account, account)
        return LiveLink(db: db, timing: timing, open: { script.open($0) })
    }

    @Test func readsTheServersMessages() {
        #expect(LiveMessage.parse(#"{"t":"hello","pending":3}"#) == .hello(pending: 3))
        #expect(LiveMessage.parse(#"{"t":"hello"}"#) == .hello(pending: 0))
        #expect(LiveMessage.parse(#"{"t":"sync"}"#) == .sync)
        #expect(LiveMessage.parse("pong") == .pong)
        #expect(LiveMessage.parse(#"{"t":"something_new","x":1}"#) == .other)
        #expect(LiveMessage.parse("not json") == .other)
    }

    @Test func backsOffWithJitterUpToACap() {
        var b = LiveBackoff(base: 0.5, cap: 30)
        #expect((0..<8).map { _ in b.next(random: 1) } == [0.5, 1, 2, 4, 8, 16, 30, 30])
        b.reset()
        #expect(b.next(random: 0) == 0.25) // half, at the least
        #expect(b.next(random: 0.5) == 0.75)
    }

    @Test func socketRequestUsesTheAccountsServerAndToken() throws {
        let https = try #require(LiveLink.request(AccountSettings(token: Self.token, server: URL(string: "https://ow.example")!)))
        #expect(https.url?.absoluteString == "wss://ow.example/api/live/socket")
        #expect(https.value(forHTTPHeaderField: "Authorization") == "Bearer \(Self.token)")
        let local = try #require(LiveLink.request(AccountSettings(token: Self.token, server: URL(string: "http://127.0.0.1:8787")!)))
        #expect(local.url?.absoluteString == "ws://127.0.0.1:8787/api/live/socket")
        #expect(LiveLink.request(AccountSettings(token: "short", server: URL(string: "https://ow.example")!)) == nil)
    }

    @Test func syncsOnWaitingItemsAndOnEveryNudgeAndReconnectsAfterDrops() async throws {
        let script = SocketScript([
            FakeLiveSocket(refused: 503), // a deploy in progress
            FakeLiveSocket(), // opened, then dropped before hello (gym Wi-Fi)
            FakeLiveSocket(messages: [FakeLiveSocket.hello(2), FakeLiveSocket.sync, #"{"t":"later"}"#, FakeLiveSocket.sync]),
            FakeLiveSocket(messages: [FakeLiveSocket.hello(0)]), // nothing waiting: no sync
        ])
        let syncs = Counter()
        let stop = try await Self.link(script).run { syncs.bump() }
        #expect(stop == .unauthorized) // the script's end
        #expect(script.all.count == 5)
        #expect(syncs.value == 3)
        #expect(script.requests.allSatisfy { $0.url?.path == "/api/live/socket" })
    }

    @Test func givesUpWhenThereIsNoPointRetrying() async throws {
        for (status, expected) in [(409, LiveLink.Stop.noAccount), (501, .unsupported), (404, .unsupported), (403, .unauthorized)] {
            let script = SocketScript([FakeLiveSocket(refused: status)])
            #expect(try await Self.link(script).run {} == expected)
            #expect(script.all.count == 1)
        }
        let script = SocketScript([])
        #expect(try await Self.link(script, synced: false).run {} == .noAccount) // the first sync makes the account
        #expect(script.all.isEmpty)
    }

    @Test func pingsAndDropsAConnectionThatStopsAnswering() async throws {
        let silent = FakeLiveSocket(messages: [FakeLiveSocket.hello()], holdsOpen: true, answersPings: false)
        let noHello = FakeLiveSocket(holdsOpen: true)
        let fine = FakeLiveSocket(messages: [FakeLiveSocket.hello()], holdsOpen: true)
        let script = SocketScript([silent, noHello, fine])
        let link = try Self.link(script)
        let run = Task { await link.run {} }
        // Waits for the outcome rather than a fixed time: the whole suite runs in parallel.
        let deadline = ContinuousClock.now + .seconds(10)
        while fine.sent.count < 3, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(silent.closed && silent.sent == ["ping"]) // one ping, no pong: replaced
        #expect(noHello.closed && noHello.sent.isEmpty) // never said hello: replaced
        #expect(!fine.closed) // kept,
        #expect(fine.sent.count >= 3) // pinged all along
        #expect(await link.connected)
        run.cancel()
        #expect(await run.value == .cancelled)
        #expect(fine.closed)
        #expect(script.all.count == 3)
    }

    @Test func respectsRetryAfter() async throws {
        let script = SocketScript([FakeLiveSocket(refused: 429, retryAfter: 0.15)])
        _ = try await Self.link(script).run {}
        let times = script.openTimes
        #expect(times.count == 2 && times[1] - times[0] >= .milliseconds(150))
    }

    @Test func aNudgeReconnectsAtOnce() async throws {
        var slow = Self.fast()
        slow.backoff = LiveBackoff(base: 20, cap: 20) // would wait 10–20 s
        let held = { FakeLiveSocket(messages: [FakeLiveSocket.hello()], holdsOpen: true) }
        let script = SocketScript([FakeLiveSocket(refused: 503), held(), held()])
        let link = try Self.link(script, timing: slow)
        let run = Task { await link.run {} }
        try await Task.sleep(for: .milliseconds(50))
        #expect(script.all.count == 1) // waiting 10–20 s
        await link.nudge()
        try await eventually { await link.connected }
        #expect(script.all.count == 2)
        // While connected, a nudge replaces the connection (it may be on the old network).
        await link.nudge()
        try await eventually { script.all.count == 3 }
        #expect(script.all[1].closed)
        run.cancel()
        #expect(await run.value == .cancelled)
    }

    @Test func cancellingWhileWaitingStopsAtOnce() async throws {
        var slow = Self.fast()
        slow.backoff = LiveBackoff(base: 20, cap: 20)
        let script = SocketScript([FakeLiveSocket(refused: 503)])
        let link = try Self.link(script, timing: slow)
        let run = Task { await link.run {} }
        try await Task.sleep(for: .milliseconds(50))
        let cancelled = ContinuousClock.now
        run.cancel()
        #expect(await run.value == .cancelled)
        #expect(ContinuousClock.now - cancelled < .seconds(1))
    }
}

/// Against a real server (`npx wrangler dev` in server/), like LiveServerTests:
/// OPENWEIGHTS_LIVE_SERVER=http://127.0.0.1:8787 swift test --filter LiveSocketServerTests
struct LiveSocketServerTests {
    @Test(.enabled(if: LiveServerTests.server != nil)) func assistantChangeReachesTheOpenApp() async throws {
        let server = LiveServerTests.server!
        let f = try Fixture()
        let engine = SyncEngine(db: f.db, builder: SnapshotBuilder(appVersion: "live-test"), timeZone: Fixture.tz)
        let account = try await engine.account(server: server)

        // Before the first sync the server has no account: the link stops and waits.
        var unsynced = account
        unsynced.lastSyncAt = .now
        let early = try AppDatabase.inMemory()
        try early.setSetting(.account, unsynced)
        #expect(await LiveLink(db: early).run {} == .noAccount)

        _ = try await engine.sync()
        let syncs = Counter()
        let link = LiveLink(db: f.db)
        let run = Task { await link.run { syncs.bump() } }
        for _ in 0..<50 { if await link.connected { break }; try await Task.sleep(for: .milliseconds(100)) }
        #expect(await link.connected)

        let assistant = LiveServerTests.Assistant(url: AccountToken(account.token)!.connectorURL(server: server))
        let saved = ContinuousClock.now
        _ = try await assistant.call("save_note", ["text": "Live test note", "tags": []])
        for _ in 0..<50 where syncs.value == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(syncs.value == 1)
        #expect(ContinuousClock.now - saved < .seconds(1))

        run.cancel()
        #expect(await run.value == .cancelled)
        _ = try await engine.sync()
        try await engine.deleteServerData()
    }
}
