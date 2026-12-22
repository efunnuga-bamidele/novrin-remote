import Foundation
import NovrinKit
import Observation
import os
import Security

/// A computer (or waker) this Mac is paired with. Its token is not here but in the `TokenStore`.
public struct Computer: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var name: String
    public var address: Address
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
    private let store: JSONStore<[Computer]>, tokens: any TokenStore, name: String
    let timing: Timing
    /// A list that is there but cannot be read must not be written over.
    @ObservationIgnored private var readable = true

    /// `name`: how this Mac is called on the other computers.
    public convenience init(folder: AppFolder, tokens: any TokenStore, name: String) { self.init(folder: folder, tokens: tokens, name: name, timing: Timing()) }
    init(folder: AppFolder, tokens: any TokenStore, name: String, timing: Timing) {
        (store, self.tokens, self.name, self.timing) = (JSONStore(folder: folder, name: "computers.json"), tokens, cleaned(name, or: "Mac"), timing)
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
    /// By hand there is nothing to compare the certificate with; the proofs of both sides hold it.
    public func pair(address typed: String, code: String) async throws -> Computer {
        guard let a = Address(typed: typed) else { throw Problem.badAddress }
        guard let c = PairingCode.normalise(code) else { throw Problem.badCode }
        return try await pair(a, pin: nil, code: c)
    }
    private func pair(_ address: Address, pin: String?, code: String) async throws -> Computer {
        guard readable else { throw Problem.notSaved }
        let (channel, seen) = try await Channel.dial(address, pin: pin, timeout: timing.connect)
        defer { channel.cancel() }
        let a = try await channel.ask(Message("pair", ["v": 1, "name": .text(name), "kind": "mac", "proof": .text(Proof.viewer(code: code, fingerprint: seen, name: name))]), for: "paired", within: timing.connect)
        guard let token = a["token"]?.text, Token.isSound(token), let proof = a["proof"]?.text, same(proof, Proof.host(code: code, fingerprint: seen, token: token)) else { throw Problem.notProven }
        let old = list.first { $0.fingerprint == seen }
        let new = Computer(id: UUID(), name: old?.name ?? cleaned(a["host_name"]?.text ?? "", or: address.host), address: address, fingerprint: seen, system: Self.system(a), macs: Self.macs(a))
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
    func greet(_ id: UUID, _ more: KeyValuePairs<String, Json>, timeout: Double, reader: FrameReader = FrameReader()) async throws -> (Channel, Message) {
        do {
            guard let c = self[id] else { throw Problem.tokenRefused }
            let token = try token(for: id), channel = try await Channel.dial(c.address, pin: c.fingerprint, timeout: timeout, reader: reader).channel
            do {
                let w = try await channel.ask(Message("hello", ["v": 1, "token": .text(token)]).adding(more), for: "welcome", within: timeout)
                problems[id] = nil
                let macs = Self.macs(w)
                try? change(id) { $0.system = Self.system(w); if !macs.isEmpty { $0.macs = macs } }
                return (channel, w)
            } catch { channel.cancel(); throw error }
        } catch { note(error, for: id); throw error }
    }
    /// Whether it answers with its own certificate now; nil when it does. Nothing is said to it.
    public func look(_ id: UUID) async -> Problem? {
        guard let c = self[id] else { return .notReached }
        do {
            try await Channel.dial(c.address, pin: c.fingerprint, timeout: timing.helper).channel.cancel()
            if problems[id] == .otherCertificate { problems[id] = nil }
            return nil
        } catch { note(error, for: id); return error as? Problem ?? .notReached }
    }
    func note(_ e: any Error, for id: UUID) { if let p = e as? Problem, [.tokenRefused, .otherCertificate].contains(p), self[id] != nil { problems[id] = p } }
}
