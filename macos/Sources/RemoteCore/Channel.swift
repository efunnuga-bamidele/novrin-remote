import Foundation
import Network
import os
@preconcurrency import Security

/// The times of the protocol, in seconds. Only tests change them.
public struct Timing: Sendable {
    var beforeWelcome = 10.0, ping = 5.0, dead = 15.0, codeLives = 600.0, localWins = 1.0
    var connect = 8.0, reconnect = 60.0, again = 0.5, wake = 90.0, wakePause = 1.0, look = 1.0
    var moves = 0.008, mend = 1.0, helper = 5.0
    /// `capture`: how long starting and stopping the pictures may take. `typingPause`: what ends a gap in the typing. `closing`: how long the lock or sleep of this computer may take to show.
    var capture = 3.0, typingPause = 1.0, closing = 3.0
    /// The pauses before listening is tried again; the last one repeats.
    var listenAgain = [1.0, 2, 5, 15, 30]
    /// The meeting point: how long joining may take, how often to say something, when it counts as gone, the pauses before calling again, and how long the address at home is tried alone.
    /// `far`: how long one try through it may take in all, and how long a host waits for who came that way; lines from far away can be slow.
    var far = 25.0, meet = 20.0, meetPing = 30.0, meetDead = 75.0, meetAgain = [1.0, 2, 5, 15, 30, 60], homeFirst = 1.5
    /// It is not asked all the time: how long the list, and waking, leave it alone after each call for the same computer.
    /// `callAgain`: the same for a line that broke and is tried again.
    var lookAway = 60.0, wakeAway = 10.0, callAgain = 3.0
    public init() {}
}

func seconds(since t: ContinuousClock.Instant) -> Double { (ContinuousClock.now - t) / .seconds(1) }

struct TimedOut: Error {}
/// Waits for this, but not longer. What takes longer goes on by itself, and nobody hears how it ended.
func within(_ s: Double, _ work: @escaping @Sendable () async throws -> Void) async throws {
    try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
        let waiting = OSAllocatedUnfairLock<CheckedContinuation<Void, any Error>?>(initialState: c)
        @Sendable func answer(_ e: (any Error)?) {
            let c = waiting.withLock { w in defer { w = nil }; return w }
            if let e { c?.resume(throwing: e) } else { c?.resume() }
        }
        let late = Task { try? await Task.sleep(for: .seconds(s)); answer(TimedOut()) }
        Task {
            do { try await work(); answer(nil) } catch { answer(error) }
            late.cancel()
        }
    }
}

/// One TLS connection that carries frames. It answers pings itself. Whoever reads decides how fast more comes in.
final class Channel: Sendable {
    struct Closed: Error {}
    private struct State { var reader: FrameReader, heard = ContinuousClock.now, bytes = 0, pieces = 0, starting: CheckedContinuation<Void, any Error>?, over = false }
    /// More than two of the largest pictures never wait here; who lets more pile up does not read at all.
    static let mostWaiting = (bytes: 40 * 1024 * 1024, pieces: 5000)

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "org.novrin.remote.channel")
    private let state: OSAllocatedUnfairLock<State>

    init(_ connection: NWConnection, _ reader: FrameReader) {
        self.connection = connection
        state = OSAllocatedUnfairLock(initialState: State(reader: reader, starting: nil))
    }

    /// Returns when TLS is ready. A connection that has to wait for something counts as not reached.
    func start() async throws {
        try await withCheckedThrowingContinuation { c in
            state.withLock { $0.starting = c }
            connection.stateUpdateHandler = { [weak self] s in
                switch s {
                case .ready: self?.started(nil)
                case .waiting(let e):
                    self?.started(self?.connection.currentPath?.unsatisfiedReason == .localNetworkDenied ? Problem.localNetworkRefused : e)
                    self?.cancel()
                case .failed(let e): self?.started(e); self?.cancel()
                case .cancelled: self?.started(Closed()); self?.connection.stateUpdateHandler = nil
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }
    private func started(_ e: (any Error)?) {
        let c = state.withLock { s in defer { s.starting = nil }; return s.starting }
        if let e { c?.resume(throwing: e) } else { c?.resume() }
    }
    func cancel() { connection.cancel() }
    func cancel(after s: Double) -> Task<Void, Never> { Task { try? await Task.sleep(for: .seconds(s)); if !Task.isCancelled { self.cancel() } } }
    func reading(_ change: @Sendable (inout FrameReader) -> Void) { state.withLock { change(&$0.reader) } }

    func next() async throws -> Frame {
        while true {
            try Task.checkCancellation()
            guard let f = try state.withLock({ try $0.reader.next() }) else {
                let d = try await receive()
                try state.withLock { $0.heard = .now; try $0.reader.feed(d) }
                continue
            }
            guard case .message(let m) = f else { return f }
            if m.t == "ping" { send(Message("pong", ["n": m["n"] ?? 0])) } else if m.t != "pong" { return f }
        }
    }
    func nextMessage() async throws -> Message {
        while true { if case .message(let m) = try await next() { return m } }
    }
    private func receive() async throws -> Data {
        try await withCheckedThrowingContinuation { c in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { data, _, _, error in
                if let data, !data.isEmpty { c.resume(returning: data) } else { c.resume(throwing: error ?? Closed()) }
            }
        }
    }

    func send(_ m: Message) { send(.message(m)) }
    func send(_ f: Frame) {
        let d = f.bytes
        let fine = state.withLock { s in
            guard !s.over, s.bytes + d.count <= Self.mostWaiting.bytes, s.pieces < Self.mostWaiting.pieces else { return false }
            s.bytes += d.count
            s.pieces += 1
            return true
        }
        guard fine else { return cancel() }
        connection.send(content: d, completion: .contentProcessed { [state] _ in state.withLock { $0.bytes -= d.count; $0.pieces -= 1 } })
    }
    /// A last message, then the end. Waits a moment for the other side to have read it.
    func finish(_ m: Message) async {
        send(m)
        state.withLock { $0.over = true }
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
        let end = cancel(after: 1)
        while (try? await receive()) != nil {}
        end.cancel()
        cancel()
    }
    /// Pings, and returns when nothing was heard for too long.
    func keepAlive(_ timing: Timing) async {
        var n = 0
        while !Task.isCancelled, seconds(since: state.withLock { $0.heard }) < timing.dead {
            if n % 5 == 0 { send(.ping(n / 5 + 1)) }
            n += 1
            try? await Task.sleep(for: .seconds(timing.ping / 5))
        }
    }

    static func tcp() -> NWProtocolTCP.Options {
        let o = NWProtocolTCP.Options()
        o.noDelay = true
        return o
    }

    private static func accepts(_ fingerprint: String, _ pin: String?) -> Bool { pin == nil || pin == fingerprint }

    /// Sends this and waits for that answer. An error of the other side is thrown as a `Problem`.
    func ask(_ m: Message, for t: String, within s: Double) async throws -> Message {
        let late = cancel(after: s)
        defer { late.cancel() }
        return try await withTaskCancellationHandler {
            send(m)
            do {
                while true {
                    let a = try await nextMessage()
                    if a.t == t { return a }
                    if a.t == "error" { throw Problem(code: a["code"]?.text ?? "", words: a["message"]?.text) }
                }
            } catch let p as Problem { throw p } catch is FrameError { throw Problem.badAnswer } catch { try Task.checkCancellation(); throw Problem.notReached }
        } onCancel: { cancel() }
    }

    /// Connects as a viewer. The certificate is judged before anything is sent; without a `pin` it is only noted.
    static func dial(_ address: Address, pin: String?, timeout: Double, reader: FrameReader = FrameReader()) async throws -> (channel: Channel, fingerprint: String) {
        let tls = NWProtocolTLS.Options(), seen = OSAllocatedUnfairLock<String?>(initialState: nil)
        let o = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(o, .TLSv12)
        // a resumed connection would show no certificate
        sec_protocol_options_set_tls_resumption_enabled(o, false)
        sec_protocol_options_set_verify_block(o, { _, trust, answer in
            guard let leaf = (SecTrustCopyCertificateChain(sec_trust_copy_ref(trust).takeRetainedValue()) as? [SecCertificate])?.first else { return answer(false) }
            let f = sha256(SecCertificateCopyData(leaf) as Data)
            seen.withLock { $0 = f }
            answer(accepts(f, pin))
        }, DispatchQueue(label: "org.novrin.remote.pin"))
        let parameters = NWParameters(tls: tls, tcp: tcp())
        parameters.preferNoProxies = true
        let channel = Channel(NWConnection(host: .init(address.host), port: .init(rawValue: UInt16(address.port))!, using: parameters), reader)
        let late = channel.cancel(after: timeout)
        defer { late.cancel() }
        do { try await withTaskCancellationHandler { try await channel.start() } onCancel: { channel.cancel() } } catch {
            try Task.checkCancellation()
            if let f = seen.withLock({ $0 }), !accepts(f, pin) { throw Problem.otherCertificate }
            if let p = error as? Problem { throw p }
            if case .tls = error as? NWError { throw Problem.badAnswer }
            throw Problem.notReached
        }
        guard let f = seen.withLock({ $0 }), accepts(f, pin) else { channel.cancel(); throw Problem.otherCertificate }
        return (channel, f)
    }

    /// What a host listens with.
    static func hosting(_ identity: HostIdentity) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity.identity)
        sec_protocol_options_set_tls_resumption_enabled(tls.securityProtocolOptions, false)
        let p = NWParameters(tls: tls, tcp: tcp())
        p.allowLocalEndpointReuse = true
        return p
    }
}
