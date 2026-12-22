import Foundation
import Network
import NovrinKit
import os
@testable import RemoteCore
import Testing

/// Something with a certificate that counts what it is sent and answers as told.
final class Stub: Sendable {
    let folder = AppFolder(url: .temporaryDirectory.appendingPathComponent("remote-\(UUID())")), bytes = OSAllocatedUnfairLock(initialState: 0), address: Address, fingerprint: String
    private let listener: NWListener
    init(_ answer: @escaping @Sendable (Message) -> Message?) async throws {
        let me = try HostIdentity.load(from: folder), p = Channel.hosting(me)
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: p)
        fingerprint = me.fingerprint
        listener.newConnectionHandler = { [bytes] c in
            c.start(queue: .global())
            @Sendable func read(_ reader: FrameReader) {
                c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { d, _, _, _ in
                    guard let d, !d.isEmpty else { return c.cancel() }
                    bytes.withLock { $0 += d.count }
                    var reader = reader
                    try? reader.feed(d)
                    while case .message(let m)? = try? reader.next() { if let a = answer(m) { c.send(content: Frame.message(a).bytes, completion: .idempotent) } }
                    read(reader)
                }
            }
            read(FrameReader())
        }
        listener.start(queue: .global())
        let l = listener
        _ = await until { l.port.map { $0.rawValue != 0 } ?? false }
        address = Address(host: "127.0.0.1", port: Int(try #require(l.port).rawValue))!
    }
    deinit { listener.cancel(); try? FileManager.default.removeItem(at: folder.url) }
}
extension Rig {
    /// A viewer of its own, paired with this host.
    @MainActor func viewer(_ name: String = "My Mac", _ change: (inout Timing) -> Void = { _ in }) async throws -> (Computers, Computer) {
        var t = Timing()
        change(&t)
        let all = Computers(folder: folder.folder(name), tokens: MemoryTokens(), name: name, timing: t)
        return (all, try await all.pair(try #require(await host.newCode().links.first)))
    }
}

@Suite(.serialized) @MainActor struct ComputersTests {
    @Test func anotherCertificateGetsNotOneByte() async throws {
        let s = try await Stub { _ in nil }, tokens = MemoryTokens(), all = Computers(folder: s.folder, tokens: tokens, name: "Me")
        let wrong = PairLink(address: s.address, fingerprint: String(repeating: "0", count: 64), code: "ABCDEFGHJK")
        await #expect(throws: Problem.otherCertificate) { _ = try await all.pair(wrong) }
        try await Task.sleep(for: .milliseconds(200))
        #expect(s.bytes.withLock { $0 } == 0 && all.list.isEmpty && tokens.count == 0)
        // the counter does count
        let c = try await Channel.dial(s.address, pin: s.fingerprint, timeout: 5).channel
        c.send(Message("hello"))
        #expect(await until { s.bytes.withLock { $0 } > 0 })
        c.cancel()
    }
    @Test func aWrongProofKeepsNothing() async throws {
        let s = try await Stub { m in m.t == "pair" ? Message("paired", ["token": .text(Token.make()), "host_name": "Trap", "system": "mac", "mac": [], "proof": .text(String(repeating: "0", count: 64))]) : nil }
        let tokens = MemoryTokens(), all = Computers(folder: s.folder, tokens: tokens, name: "Me")
        await #expect(throws: Problem.notProven) { _ = try await all.pair(PairLink(address: s.address, fingerprint: s.fingerprint, code: "ABCDEFGHJK")) }
        await #expect(throws: Problem.notProven) { _ = try await all.pair(address: s.address.label, code: "abcde-fghjk") }
        #expect(all.list.isEmpty && tokens.count == 0 && !FileManager.default.fileExists(atPath: s.folder.file("computers.json").path))
    }
    @Test func pairedByLinkAndAgainByHandThenForgotten() async throws {
        let r = try await Rig(), tokens = MemoryTokens(), folder = r.folder.folder("viewer")
        let all = Computers(folder: folder, tokens: tokens, name: "My Mac")
        await #expect(throws: Problem.badAddress) { _ = try await all.pair(address: "not an address", code: "ABCDEFGHJK") }
        await #expect(throws: Problem.badCode) { _ = try await all.pair(address: "10.0.0.1", code: "short") }
        let first = try await all.pair(try #require(await r.host.newCode().links.first))
        try all.rename(first.id, to: "Desk")
        let code = try await r.host.newCode().shown.lowercased()
        let again = try await all.pair(address: r.address.label, code: code)
        #expect(all.list == [again] && again.name == "Desk" && again.fingerprint == r.fingerprint && tokens.count == 1)
        let token = try all.token(for: again.id)
        #expect(!(try String(contentsOf: folder.file("computers.json"), encoding: .utf8)).contains(token))
        #expect(Computers(folder: folder, tokens: tokens, name: "x").list == [again])
        let (c, _) = try await all.greet(again.id, ["for": "wake"], timeout: 5)
        c.cancel()
        for d in await r.host.status.devices { try await r.host.remove(d.id) }
        try await Task.sleep(for: .seconds(1))
        await #expect(throws: Problem.tokenRefused) { _ = try await all.greet(again.id, [:], timeout: 5) }
        #expect(all.problems == [again.id: .tokenRefused])
        try all.forget(again.id)
        #expect(all.list.isEmpty && tokens.count == 0 && all.problems.isEmpty)
        await r.host.stop()
    }
    @Test func aDamagedListIsKeptAside() throws {
        let folder = AppFolder(url: .temporaryDirectory.appendingPathComponent("remote-\(UUID())"))
        defer { try? FileManager.default.removeItem(at: folder.url) }
        // a port that no address has
        try folder.write(Data(#"[{"id":"\#(UUID())","name":"x","address":{"host":"10.0.0.1","port":99999},"fingerprint":"f","system":"mac","macs":[]}]"#.utf8), to: "computers.json")
        let all = Computers(folder: folder, tokens: MemoryTokens(), name: "x")
        #expect(all.list.isEmpty && all.trouble?.contains("computers.json.damaged-") == true)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).contains { $0.hasPrefix("computers.json.damaged-") })
    }
}
