import Foundation
import NovrinKit
import Observation
import os
import Security

/// A computer (or waker) this Mac is paired with. Its token is not here but in the `TokenStore`.
public struct Computer: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var name: String
    /// Nil: only through the meeting point.
    public var address: Address?
    /// Where it waits for calls from other places, as it said last.
    public var anywhere: Anywhere?
    public let fingerprint: String
    /// `mac`, `windows`, `linux` or `waker`.
    public var system: String
    /// Hardware addresses, needed to wake it.
    public var macs: [String]
    public var isWaker: Bool { system == "waker" }
}

public protocol TokenStore: Sendable {
    func token(for computer: UUID) throws -> String?
    func save(_ token: String, for computer: UUID) throws
    func remove(for computer: UUID) throws
}

public final class MemoryTokens: TokenStore {
    private let all = OSAllocatedUnfairLock<[UUID: String]>(initialState: [:])
    public init() {}
    var count: Int { all.withLock { $0.count } }
    public func token(for computer: UUID) -> String? { all.withLock { $0[computer] } }
    public func save(_ token: String, for computer: UUID) { all.withLock { $0[computer] = token } }
    public func remove(for computer: UUID) { all.withLock { $0[computer] = nil } }
}

/// The login keychain. The newer "data protection" one needs a team's signature, which this app does not have.
public struct KeychainTokens: TokenStore {
    public init() {}
    private func item(_ id: UUID) -> [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: "org.novrin.remote.mac", kSecAttrAccount: id.uuidString] }
    public func token(for computer: UUID) throws -> String? {
        var found: CFTypeRef?
        let result = SecItemCopyMatching(item(computer).merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { $1 } as CFDictionary, &found)
        if result == errSecItemNotFound { return nil }
        guard result == errSecSuccess, let data = found as? Data else { throw Problem.keychain }
        return String(decoding: data, as: UTF8.self)
    }
    public func save(_ token: String, for computer: UUID) throws {
        try remove(for: computer)
        let new = item(computer).merging([kSecAttrLabel: "Novrin Remote", kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly, kSecAttrSynchronizable: false, kSecValueData: Data(token.utf8)]) { $1 }
        guard SecItemAdd(new as CFDictionary, nil) == errSecSuccess else { throw Problem.keychain }
    }
    public func remove(for computer: UUID) throws {
        guard [errSecSuccess, errSecItemNotFound].contains(SecItemDelete(item(computer) as CFDictionary)) else { throw Problem.keychain }
    }
}

/// The computers this Mac is paired with.
@MainActor @Observable public final class Computers {
    public private(set) var list: [Computer] = []
    /// What is wrong with the list itself, in words.
    public private(set) var trouble: String?
    /// Computers that need pairing again: `tokenRefused` (it forgot this Mac) or `otherCertificate`.
    public private(set) var problems: [UUID: Problem] = [:]
    /// Where to meet computers that are elsewhere. This Mac waits there too when it may be reached from anywhere.
    public private(set) var meeting: MeetingPoint?
    private struct Place: Codable, Sendable { let address: String }
    private let places: JSONStore<Place>
    private let store: JSONStore<[Computer]>, tokens: any TokenStore, name: String
    let timing: Timing
    /// When the meeting point was called for a computer last, and what came of it.
    private let calls = OSAllocatedUnfairLock<[UUID: (at: ContinuousClock.Instant, answer: Problem?)]>(initialState: [:])
    /// A list that is there but cannot be read must not be written over.
    @ObservationIgnored private var readable = true

    /// `name`: how this Mac is called on the other computers.
    public convenience init(folder: AppFolder, tokens: any TokenStore, name: String) { self.init(folder: folder, tokens: tokens, name: name, timing: Timing()) }
    init(folder: AppFolder, tokens: any TokenStore, name: String, timing: Timing) {
        (store, self.tokens, self.name, self.timing) = (JSONStore(folder: folder, name: "computers.json"), tokens, cleaned(name, or: "Mac"), timing)
        places = JSONStore(folder: folder, name: "meeting.json")
        if case .value(let p)? = try? places.load() { meeting = MeetingPoint(typed: p.address) }
        meeting = meeting ?? MeetingPoint(typed: MeetingPoint.builtIn)
        do {
            switch try store.load() {
            case .value(let l): list = l
            case .missing: break
            case .damaged(let kept): trouble = "The list of your computers was damaged. Pair again; the old list was kept as \(kept.lastPathComponent)."
            }
        } catch { readable = false; trouble = "The list of your computers cannot be read, so nothing can be changed in it." }
    }

    public subscript(id: UUID) -> Computer? { list.first { $0.id == id } }
    public var wakers: [Computer] { list.filter(\.isWaker) }
    /// For `RemoteHost.Parts.known`.
    public var macs: [String] { list.flatMap(\.macs) }
    func token(for id: UUID) throws -> String { if let t = try tokens.token(for: id) { t } else { throw Problem.tokenRefused } }

    private func save(_ new: [Computer]) throws {
        guard readable else { throw Problem.notSaved }
        do { try store.save(new) } catch { throw Problem.notSaved }
        list = new
    }

    public func pair(_ link: PairLink) async throws -> Computer { try await pair(link.address, pin: link.fingerprint, code: link.code) }
    /// Nothing typed: the built-in one again.
    public func setMeeting(_ typed: String) throws {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines), new = MeetingPoint(typed: typed.isEmpty ? MeetingPoint.builtIn : typed)
        if !typed.isEmpty, new == nil { throw Problem.badMeetingPoint }
        do { try places.save(Place(address: typed)) } catch { throw Problem.notSaved }
        meeting = new
    }
    /// By hand there is nothing to compare the certificate with; the proofs of both sides hold it.
    public func pair(address typed: String, code: String) async throws -> Computer {
        if typed.allSatisfy(\.isWhitespace) { return try await pair(alone: code) }
        guard let a = Address(typed: typed) else { throw Problem.badAddress }
        guard let c = PairingCode.normalise(code) else { throw Problem.badCode }
        return try await pair(a, pin: nil, code: c)
    }
    /// Through the meeting point: the code says which room the computer waits in.
    private func pair(alone typed: String) async throws -> Computer {
        guard let code = PairingCode.normalise(typed) else { throw Problem.badCode }
        guard PairingCode.worksAlone(code) else { throw Problem.shortCode }
        guard let meeting else { throw Problem.noMeetingPoint }
        do { return try await pair(nil, Anywhere(relay: meeting.relay, room: Secret(code: code).room), pin: nil, code: code) } catch Problem.notReached { throw Problem.nobodyThere }
    }
    private func pair(_ address: Address?, _ away: Anywhere? = nil, pin: String?, code: String) async throws -> Computer {
        guard readable else { throw Problem.notSaved }
        let (channel, seen) = try await Channel.reach(address, away, pin: pin, timeout: timing.connect, timing: timing)
        defer { channel.cancel() }
        let a = try await channel.ask(Message("pair", ["v": 1, "name": .text(name), "kind": "mac", "proof": .text(Proof.viewer(code: code, fingerprint: seen, name: name))]), for: "paired", within: timing.connect)
        guard let token = a["token"]?.text, Token.isSound(token), let proof = a["proof"]?.text, same(proof, Proof.host(code: code, fingerprint: seen, token: token)) else { throw Problem.notProven }
        let old = list.first { $0.fingerprint == seen }
        let new = Computer(id: UUID(), name: old?.name ?? cleaned(a["host_name"]?.text ?? "", or: address?.host ?? "Computer"), address: address ?? old?.address, anywhere: Anywhere.newest(a, old?.anywhere), fingerprint: seen, system: Self.system(a), macs: Self.macs(a))
        try tokens.save(token, for: new.id)
        do { try save(list.filter { $0.fingerprint != seen } + [new]) } catch { try? tokens.remove(for: new.id); throw error }
        if let old { problems[old.id] = nil; try? tokens.remove(for: old.id) }
        return new
    }
    private static func system(_ m: Message) -> String { cleaned(m["system"]?.text ?? "", or: "other") }
    private static func macs(_ m: Message) -> [String] { Array((m["mac"]?.list ?? []).compactMap { $0.text.flatMap(MagicPacket.normalise) }.prefix(8)) }

    public func rename(_ id: UUID, to name: String) throws { try change(id) { $0.name = cleaned(name, or: $0.name) } }
    public func move(_ id: UUID, to typed: String) throws {
        guard let a = Address(typed: typed) else { throw Problem.badAddress }
        try change(id) { $0.address = a }
    }
    public func forget(_ id: UUID) throws {
        try save(list.filter { $0.id != id })
        problems[id] = nil
        try tokens.remove(for: id)
    }
    private func change(_ id: UUID, _ how: (inout Computer) -> Void) throws {
        var new = list
        guard let i = new.firstIndex(where: { $0.id == id }) else { return }
        how(&new[i])
        if new != list { try save(new) }
    }

    /// Dials the pinned computer and says hello. What it says about itself is kept.
    /// `callIn`: seconds in which the meeting point is to be left alone; until then only the address at home is tried, and not much longer.
    func greet(_ id: UUID, _ more: KeyValuePairs<String, Json>, timeout: Double, within: Double = .infinity, callIn: Double = 0, reader: FrameReader = FrameReader(), calling: @escaping @Sendable () -> Void = {}) async throws -> (Channel, Message) {
        do {
            guard let c = self[id] else { throw Problem.tokenRefused }
            let token = try token(for: id), onlyHome = callIn > 0 && c.anywhere != nil
            let channel = try await Channel.reach(c.address, onlyHome ? nil : c.anywhere, pin: c.fingerprint, timeout: onlyHome ? min(timeout, max(callIn, timing.homeFirst)) : timeout, within: within, timing: timing, reader: reader, calling: calling).channel
            do {
                let w = try await channel.ask(Message("hello", ["v": 1, "token": .text(token)]).adding(more), for: "welcome", within: timeout)
                problems[id] = nil
                calls.withLock { $0[id]?.answer = nil }
                let macs = Self.macs(w)
                try? change(id) { $0.system = Self.system(w); $0.anywhere = Anywhere.newest(w, $0.anywhere); if !macs.isEmpty { $0.macs = macs } }
                return (channel, w)
            } catch { channel.cancel(); throw error }
        } catch {
            if callIn <= 0, let p = error as? Problem, [.notReached, .meetingAway].contains(p) { calls.withLock { $0[id]?.answer = p } }
            note(error, for: id)
            throw error
        }
    }
    /// Whether it answers with its own certificate now; nil when it does. Nothing is said to it.
    /// Called again and again, it goes to the meeting point only once a minute; until then the last answer from there holds.
    public func look(_ id: UUID) async -> Problem? {
        guard let c = self[id] else { return .notReached }
        let last = c.anywhere == nil ? nil : calls.withLock { $0[id] }.flatMap { seconds(since: $0.at) < timing.lookAway ? $0 : nil }
        let called = OSAllocatedUnfairLock(initialState: false)
        do {
            try await Channel.reach(c.address, last == nil ? c.anywhere : nil, pin: c.fingerprint, timeout: timing.helper, timing: timing) { [calls] in
                called.withLock { $0 = true }
                calls.withLock { $0[id] = (.now, $0[id]?.answer) }
            }.channel.cancel()
            if called.withLock({ $0 }) { calls.withLock { $0[id]?.answer = nil } }
            if problems[id] == .otherCertificate { problems[id] = nil }
            return nil
        } catch {
            if let last { return last.answer }
            let p = error as? Problem ?? .notReached
            if called.withLock({ $0 }), !Task.isCancelled { calls.withLock { $0[id]?.answer = p } }
            note(p, for: id)
            return p
        }
    }
    func note(_ e: any Error, for id: UUID) { if let p = e as? Problem, [.tokenRefused, .otherCertificate].contains(p), self[id] != nil { problems[id] = p } }
}
