import CryptoKit
import Foundation
import Network
import NovrinKit
import os

/// The meeting point two computers call when they are not in the same network. What it passes on is encrypted between them.
public struct MeetingPoint: Sendable, Equatable {
    /// Used while the owner did not type another one. Empty: there is none.
    public static let builtIn = ""
    /// `wss://name`, without anything secret.
    public let relay: String
    /// Only hosts say it, and only to the meeting point.
    let key: String?
    /// What people type: `wss://name` or `name`, with `#key` behind it when it wants one.
    public init?(typed: String) {
        let parts = typed.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let first = parts.first, let relay = Self.sound(first.contains("://") ? first : "wss://\(first)") else { return nil }
        let key = parts.count > 1 && !parts[1].isEmpty ? parts[1] : nil
        guard key.map({ $0.utf8.count <= 200 && $0.utf8.allSatisfy { (0x21...0x7e).contains($0) } }) ?? true else { return nil }
        (self.relay, self.key) = (relay, key)
    }
    public var typed: String { relay + (key.map { "#\($0)" } ?? "") }
    /// The address in its usual form, or nil: only `wss://` (`ws://` only on this Mac), no user, password, query or fragment.
    static func sound(_ text: String) -> String? {
        guard text.utf8.count <= 200, text.utf8.allSatisfy({ (0x21...0x7e).contains($0) }), !text.contains("@"), let c = URLComponents(string: text), let scheme = c.scheme?.lowercased(), let host = c.host?.lowercased(), !host.isEmpty,
              scheme == "wss" || (scheme == "ws" && host == "127.0.0.1"), c.user == nil, c.password == nil, c.query == nil, c.fragment == nil, c.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        var path = c.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        let clean = "\(scheme)://\(host)\(c.port.map { ":\($0)" } ?? "")\(path)"
        return URL(string: clean) == nil ? nil : clean
    }
}

/// Where a paired computer waits for calls.
public struct Anywhere: Codable, Sendable, Equatable {
    let relay, room: String
    init?(relay: String, room: String) {
        guard let r = MeetingPoint.sound(relay), room.utf8.count == 64, Secret.isHex(room) else { return nil }
        (self.relay, self.room) = (r, room)
    }
    public init(from d: any Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        guard let a = Self(relay: try c.decode(String.self, forKey: .relay), room: try c.decode(String.self, forKey: .room)) else { throw Problem.badMeetingPoint }
        self = a
    }
    /// What a host said about itself. No field, or one that is of no use: it stays as it was.
    static func newest(_ m: Message, _ old: Anywhere?) -> Anywhere? {
        switch m["anywhere"] {
        case nil: old
        case .null?: nil
        case let a?: a["relay"]?.text.flatMap { r in a["room"]?.text.flatMap { Anywhere(relay: r, room: $0) } } ?? old
        }
    }
    var json: Json { .object(["relay": .text(relay), "room": .text(room)]) }
}

/// Proves that a room is one's own. The name of the room says nothing about it.
struct Secret: Codable, Sendable, Equatable {
    let secret: String
    var room: String { sha256(Data(secret.utf8)) }
    static func isHex(_ s: String) -> Bool { s.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) } }
    /// The room for as long as this code is shown.
    init(code: String) { self.init(key: code, "novrin-remote-meet-v1") }
    /// The room of one paired device. The device learns the room, never this.
    init(of host: Secret, device id: String) { self.init(key: host.secret, "novrin-remote-device-v1|\(id)") }
    private init(key: String, _ text: String) { secret = Token.text(Data(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: Data(key.utf8))))) }
    private init(_ s: String) { secret = s }
    /// The host's own, from which those of the devices come: made once, kept beside the certificate.
    static func own(in folder: AppFolder) throws -> Secret {
        let store = JSONStore<Secret>(folder: folder, name: "room.json")
        if case .value(let s) = try store.load(), s.secret.utf8.count == 43, Token.isSound(s.secret) { return s }
        let new = Secret(Token.make())
        try store.save(new)
        return new
    }
}

/// One call to a meeting point.
final class Socket: Sendable {
    enum End: Int { case nobody = 4001, refused = 4002, busy = 4003, replaced = 4004 }
    /// A meeting point has no reason to send anybody elsewhere.
    private final class Stay: NSObject, URLSessionTaskDelegate {
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
    }
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        (c.httpCookieStorage, c.urlCache, c.urlCredentialStorage, c.httpShouldSetCookies, c.httpCookieAcceptPolicy, c.requestCachePolicy) = (nil, nil, nil, false, .never, .reloadIgnoringLocalCacheData)
        c.timeoutIntervalForRequest = 100
        return URLSession(configuration: c, delegate: Stay(), delegateQueue: nil)
    }()
    private let task: URLSessionWebSocketTask

    init(_ relay: String, _ path: String) {
        task = Self.session.webSocketTask(with: URL(string: "\(relay)/v1/\(path)")!)
        task.maximumMessageSize = 128 * 1024
        task.resume()
    }
    var end: End? { End(rawValue: task.closeCode.rawValue) }
    /// Whether a meeting point answered at all.
    var wasThere: Bool { end != nil || (task.response as? HTTPURLResponse)?.statusCode == 101 }
    func close() { task.cancel(with: .normalClosure, reason: nil) }
    func close(after s: Double) -> Task<Void, Never> { Task { try? await Task.sleep(for: .seconds(s)); if !Task.isCancelled { self.close() } } }
    func send(_ m: URLSessionWebSocketTask.Message) async throws { try await task.send(m) }
    func receive() async throws -> URLSessionWebSocketTask.Message { try await task.receive() }
    /// Returns when both sides are there.
    func opened(within s: Double) async throws {
        let late = close(after: s)
        defer { late.cancel() }
        guard case .string(let t) = try await receive(), (try? Message(json: Data(t.utf8)))?.t == "open" else { throw Problem.meetingAway }
    }
}

extension NWConnection {
    /// To this Mac itself.
    static func here(_ port: Int) -> NWConnection { NWConnection(host: "127.0.0.1", port: .init(rawValue: UInt16(port))!, using: NWParameters(tls: nil, tcp: Channel.tcp())) }
    /// Nil at the end.
    func piece(_ most: Int = Basket.full) async -> Data? {
        await withCheckedContinuation { c in receive(minimumIncompleteLength: 1, maximumLength: most) { d, _, _, _ in c.resume(returning: d.flatMap { $0.isEmpty ? nil : $0 }) } }
    }
    func put(_ d: Data) async -> Bool {
        await withCheckedContinuation { c in send(content: d, completion: .contentProcessed { c.resume(returning: $0 == nil) }) }
    }
}

/// Gathers what goes into a call, because every message counts against the daily limit of the meeting point.
/// Never holds more than one full message.
actor Basket {
    static let full = 65_536, patience = Duration.milliseconds(10)
    private var bytes = Data(), first = ContinuousClock.now, isOver = false, waiting: [CheckedContinuation<Void, Never>] = []
    private func change() async { await withCheckedContinuation { waiting.append($0) } }
    private func changed() { let all = waiting; waiting = []; all.forEach { $0.resume() } }

    /// How much more fits, as soon as something does. Nil when it is over.
    func space() async -> Int? {
        while bytes.count >= Self.full, !isOver { await change() }
        return isOver ? nil : Self.full - bytes.count
    }
    func add(_ d: Data) { if bytes.isEmpty { first = .now }; bytes += d; changed() }
    /// What is in it is still handed out.
    func finish() { isOver = true; changed() }
    /// The next message: full, or what came within a moment after its first bytes. Nil at the end.
    func next() async -> Data? {
        while bytes.isEmpty { if isOver { return nil }; await change() }
        let until = first + Self.patience
        let bell = Task { try? await Task.sleep(until: until, tolerance: .milliseconds(1), clock: .continuous); changed() }
        while bytes.count < Self.full, !isOver, .now < until { await change() }
        bell.cancel()
        defer { bytes = Data(); changed() }
        return bytes
    }
}

/// Passes bytes on between a call and a connection of this Mac, until one of them ends. In each direction no more than
/// one message is on its way and one is gathered, so nothing piles up.
func bridge(_ s: Socket, _ c: NWConnection) async {
    c.stateUpdateHandler = { [weak c] state in if case .waiting = state { c?.cancel() } }
    c.start(queue: DispatchQueue(label: "org.novrin.remote.bridge"))
    @Sendable func end() { s.close(); c.cancel() }
    await withTaskCancellationHandler {
        await withTaskGroup(of: Void.self) { g in
            g.addTask {
                let basket = Basket()
                Task {
                    while let n = await basket.space(), let d = await c.piece(n) { await basket.add(d) }
                    await basket.finish()
                }
                while let d = await basket.next(), (try? await s.send(.data(d))) != nil {}
                await basket.finish()
            }
            g.addTask { while case .data(let d)? = try? await s.receive(), await c.put(d) {} }
            await g.next()
            end()
        }
    } onCancel: { end() }
}

/// A port of this Mac that takes exactly one connection and passes it to the call.
final class Door: Sendable {
    private let listener: NWListener
    let port: Int
    init(to s: Socket) async throws {
        let p = NWParameters(tls: nil, tcp: Channel.tcp()), used = OSAllocatedUnfairLock(initialState: false)
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let l = try NWListener(using: p)
        l.newConnectionHandler = { [weak l] c in
            guard used.withLock({ u in defer { u = true }; return !u }) else { return c.cancel() }
            l?.cancel()
            Task { await bridge(s, c) }
        }
        let (states, say) = AsyncStream<Bool>.makeStream()
        l.stateUpdateHandler = { state in switch state { case .ready: say.yield(true); case .failed, .waiting, .cancelled: say.yield(false); default: break } }
        l.start(queue: DispatchQueue(label: "org.novrin.remote.door"))
        for await ready in states { if !ready { l.cancel(); throw Problem.notReached }; break }
        // cancelled meanwhile, the loop above ends at once, and the port is still 0
        guard !Task.isCancelled, let port = l.port?.rawValue, port != 0 else { l.cancel(); throw Problem.notReached }
        (listener, self.port) = (l, Int(port))
    }
    func close() { listener.cancel() }
}

extension Channel {
    typealias Reached = (channel: Channel, fingerprint: String)

    /// Through the meeting point, with the same check of the certificate as at home.
    private static func call(_ a: Anywhere, pin: String?, within: Double, timing: Timing, reader: FrameReader, calling: @Sendable () -> Void) async throws -> Reached {
        calling()
        let begun = ContinuousClock.now, all = min(timing.far, within)
        let s = Socket(a.relay, "call/\(a.room)")
        return try await withTaskCancellationHandler {
            do {
                do { try await s.opened(within: min(timing.meet, all)) } catch { throw s.wasThere ? Problem.notReached : .meetingAway }
                let door = try await Door(to: s)
                defer { door.close() }
                guard let here = Address(host: "127.0.0.1", port: door.port) else { throw Problem.notReached }
                return try await dial(here, pin: pin, timeout: max(all - seconds(since: begun), 0.1), reader: reader)
            } catch { s.close(); try Task.checkCancellation(); throw error }
        } onCancel: { s.close() }
    }

    /// The one way to a computer: at home first, and through the meeting point as well when that takes too long or fails.
    /// The first line with the right certificate wins. `within`: what is left for a try through the meeting point. `calling`: the meeting point is called now.
    static func reach(_ home: Address?, _ away: Anywhere?, pin: String?, timeout: Double, within: Double = .infinity, timing: Timing, reader: FrameReader = FrameReader(), calling: @escaping @Sendable () -> Void = {}) async throws -> Reached {
        guard let away else {
            guard let home else { throw Problem.notReached }
            return try await dial(home, pin: pin, timeout: timeout, reader: reader)
        }
        guard let home else { return try await call(away, pin: pin, within: within, timing: timing, reader: reader, calling: calling) }
        enum Step: Sendable { case late, came(Reached), failed(Problem, atHome: Bool) }
        @Sendable func step(atHome: Bool, _ work: () async throws -> Reached) async -> Step {
            do { return .came(try await work()) } catch { return .failed(error as? Problem ?? .notReached, atHome: atHome) }
        }
        let won: Result<Reached, Problem> = await withTaskGroup(of: Step.self) { g in
            var called = false, problems: [Problem] = []
            func callToo() {
                guard !called else { return }
                called = true
                g.addTask { await step(atHome: false) { try await call(away, pin: pin, within: within, timing: timing, reader: reader, calling: calling) } }
            }
            g.addTask { await step(atHome: true) { try await dial(home, pin: pin, timeout: timeout, reader: reader) } }
            g.addTask { try? await Task.sleep(for: .seconds(timing.homeFirst)); return .late }
            while let s = await g.next() {
                switch s {
                case .late: if !Task.isCancelled { callToo() }
                case .came(let r):
                    g.cancelAll()
                    for await other in g { if case .came(let o) = other { o.channel.cancel() } }
                    return .success(r)
                case .failed(let p, let atHome):
                    problems.append(p)
                    if atHome, !Task.isCancelled { callToo() }
                    if problems.count == 2 { g.cancelAll() }
                }
            }
            // what the user can do something about comes first
            return .failure(problems.first { [.otherCertificate, .localNetworkRefused].contains($0) } ?? problems.last { $0 != .notReached } ?? .notReached)
        }
        try Task.checkCancellation()
        return try won.get()
    }
}

// MARK: the host's side

/// The calls a host has taken. They outlive the room they came through: the answer to a code ends its room.
final class Lines: Sendable {
    static let most = 8, mostJoining = 3, perMinute = 30
    private struct Line { let room: String, task: Task<Void, Never>; var isJoined = false }
    /// `closed`: rooms of devices that were removed. `answered`: when, in each room, during the last minute.
    private struct S { var all: [UUID: Line] = [:], over = false, closed: Set<String> = [], answered: [String: [ContinuousClock.Instant]] = [:] }
    private let state = OSAllocatedUnfairLock(initialState: S())
    var count: Int { state.withLock { $0.all.count } }

    /// Whoever is one too many is not answered.
    func take(_ relay: String, _ room: String, _ line: String, port: Int, timing: Timing, now: ContinuousClock.Instant = .now) {
        state.withLock { s in
            s.answered = s.answered.compactMapValues { t in let left = t.filter { now - $0 < .seconds(60) }; return left.isEmpty ? nil : left }
            guard !s.over, !s.closed.contains(room), s.all.count < Self.most, s.all.values.count(where: { !$0.isJoined }) < Self.mostJoining, s.answered[room, default: []].count < Self.perMinute else { return }
            s.answered[room, default: []].append(now)
            let id = UUID()
            s.all[id] = Line(room: room, task: Task {
                let call = Socket(relay, "answer/\(room)/\(line)")
                await withTaskCancellationHandler {
                    if (try? await call.opened(within: timing.meet)) != nil, !Task.isCancelled {
                        state.withLock { $0.all[id]?.isJoined = true }
                        await bridge(call, .here(port))
                    }
                    call.close()
                } onCancel: { call.close() }
                state.withLock { $0.all[id] = nil }
            })
        }
    }
    func stop() { state.withLock { s in s.over = true; return s.all.values.map(\.task) }.forEach { $0.cancel() } }
    /// Nobody comes in through this room any more. `joined`: those who already did are cut off too.
    func close(_ room: String, joined: Bool) {
        state.withLock { s in s.closed.insert(room); return s.all.values.filter { $0.room == room && (joined || !$0.isJoined) }.map(\.task) }.forEach { $0.cancel() }
    }
}

/// Waits in one room of the meeting point, again and again, until it is stopped.
final class Waiter: Sendable {
    enum State: Sendable, Equatable { case calling, waiting, trouble(Problem) }
    private let place: MeetingPoint, secret: Secret, port: Int, lines: Lines, timing: Timing, changed: @Sendable () -> Void
    private let now = OSAllocatedUnfairLock(initialState: State.calling), task = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)
    var state: State { now.withLock { $0 } }

    init(_ place: MeetingPoint, _ secret: Secret, port: Int, lines: Lines, timing: Timing, changed: @escaping @Sendable () -> Void = {}) {
        (self.place, self.secret, self.port, self.lines, self.timing, self.changed) = (place, secret, port, lines, timing, changed)
        task.withLock { $0 = Task { await self.run() } }
    }
    func stop() { task.withLock { $0 }?.cancel() }

    /// `by`: 0.8 to 1.2, so that not everybody comes back at the same moment.
    static func pause(_ failures: Int, _ pauses: [Double], by: Double = .random(in: 0.8...1.2)) -> Double { pauses[min(failures, pauses.count - 1)] * by }

    private func run() async {
        var failures = 0
        while !Task.isCancelled {
            let (waited, problem) = await once()
            guard !Task.isCancelled else { return }
            if waited { failures = 0 }
            say(.trouble(problem))
            try? await Task.sleep(for: .seconds(Self.pause(failures, timing.meetAgain)))
            failures += 1
        }
    }
    private func say(_ s: State) { now.withLock { $0 = s }; changed() }

    /// One call, until it ends.
    private func once() async -> (waited: Bool, why: Problem) {
        let s = Socket(place.relay, "wait/\(secret.room)"), heard = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
        return await withTaskCancellationHandler {
            var waited = false
            let late = s.close(after: timing.meet)
            let alive = Task { [timing] in
                var n = 0
                while !Task.isCancelled, seconds(since: heard.withLock { $0 }) < timing.meetDead {
                    try? await Task.sleep(for: .seconds(timing.meetPing / 6))
                    n += 1
                    if n % 6 == 0, !Task.isCancelled { Task { try? await s.send(.string("ping")) } }
                }
                s.close()
            }
            defer { late.cancel(); alive.cancel() }
            do {
                try await s.send(.string(String(decoding: Message("wait", [("secret", .text(secret.secret))] + (place.key.map { [("key", .text($0))] } ?? [])).json, as: UTF8.self)))
                while case .string(let t) = try await s.receive() {
                    heard.withLock { $0 = .now }
                    guard t != "pong", t.utf8.count <= 1024, let m = try? Message(json: Data(t.utf8)) else { continue }
                    if m.t == "waiting" { late.cancel(); waited = true; say(.waiting) }
                    if m.t == "call", waited, let line = m["line"]?.text, line.utf8.count == 32, Secret.isHex(line) { lines.take(place.relay, secret.room, line, port: port, timing: timing) }
                }
            } catch {}
            s.close()
            // with two that take each other's place, each waits longer and longer
            return (waited && s.end != .replaced, s.end == .refused ? .meetingRefused : .meetingAway)
        } onCancel: { s.close() }
    }
}
