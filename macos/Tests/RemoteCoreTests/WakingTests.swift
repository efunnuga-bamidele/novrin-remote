import Foundation
import NovrinKit
import os
@testable import RemoteCore
import Testing

struct NoNetwork: MagicSender { func send(_ packet: Data) -> Int { 0 } }

@Suite(.serialized) @MainActor struct WakingTests {
    /// Its time goes by only while somebody sleeps.
    final class Quick: Sendable {
        let t = OSAllocatedUnfairLock(initialState: 0.0)
        var clock: WakeClock { WakeClock(now: { self.t.withLock { $0 } }, sleep: { s in self.t.withLock { $0 += s } }) }
    }
    static let macs = ["aa:bb:cc:dd:ee:01", "aa:bb:cc:dd:ee:02"]

    @Test func withoutNetworkOrHelperItSaysSoAtOnce() async throws {
        let p = try await Puppet(), c = p.computer("Desk", macs: Self.macs), quick = Quick(), w = Waking(try listed([c], in: p.folder), c.id, sender: NoNetwork(), clock: quick.clock)
        w.start()
        #expect(await until { w.state != .going })
        guard case .failed(let why) = w.state else { Issue.record("\(w.state)"); return }
        #expect(why.contains("not in a home network") && quick.t.withLock { $0 } == 0 && w.steps.map(\.mark) == [.failed] && p.line.withLock { $0 } == nil)
    }
    @Test func nothingComesBack() async throws {
        let p = try await Puppet(), quick = Quick(), notes = Notes()
        var c = p.computer("Desk", macs: Self.macs)
        c.address = Address(host: "127.0.0.1", port: 1)!
        let w = Waking(try listed([c], in: p.folder), c.id, sender: notes, clock: quick.clock)
        w.start()
        #expect(await until(20) { w.state != .going })
        guard case .failed(let why) = w.state else { Issue.record("\(w.state)"); return }
        #expect(why.contains("not possible to tell") && why.contains("BIOS") && (90..<92).contains(quick.t.withLock { $0 }))
        #expect(notes.packets.withLock { $0 } == Self.macs.map { MagicPacket.make($0)! } && w.steps.map(\.mark) == [.done, .failed])
    }
    @Test func aHelperWakesItAndItComesBack() async throws {
        // the helper knows only the first of the two addresses
        let helper = try await Rig(), asleep = try await Rig(), (all, h) = try await helper.viewer { $0.look = 0.1; $0.wakePause = 0.2 }
        await asleep.host.stop()
        let desk = Computer(id: UUID(), name: "Desk", address: asleep.address, fingerprint: asleep.fingerprint, system: "mac", macs: Self.macs), tokens = MemoryTokens(), folder = helper.folder.folder("both")
        tokens.save(try all.token(for: h.id), for: h.id)
        try JSONStore<[Computer]>(folder: folder, name: "computers.json").save([h, desk])
        let both = Computers(folder: folder, tokens: tokens, name: "Me", timing: all.timing), w = Waking(both, desk.id, sender: NoNetwork(), clock: .real)
        w.start()
        #expect(await until { w.steps.count == 3 } && w.steps.map(\.mark) == [.failed, .done, .going] && w.steps[1].text == "Test Mac sent the wake signal.")
        #expect(helper.notes.packets.withLock { $0 } == [MagicPacket.make(Self.macs[0])!])
        let back = try RemoteHost(folder: asleep.folder, name: "Desk", parts: .init(screen: asleep.screen, input: asleep.input, clipboard: asleep.notes, indicator: asleep.notes, magic: asleep.notes, known: { [] }), port: asleep.address.port, timing: Timing(), onlyThisMac: true) { _ in true }
        await back.resume()
        #expect(await until { w.state == .awake } && w.steps.last?.text == "Desk is awake.")
        // nothing was said to it
        #expect(await back.status.past.isEmpty)
        await back.stop()
        await helper.host.stop()
    }
    @Test func aWakerLearnsOnlyWhenTold() async throws {
        let p = try await Puppet("waker"), k = p.computer("Server", "waker"), d = p.computer("Desk", macs: Self.macs), all = try listed([k, d], in: p.folder)
        await #expect(throws: Problem.notAllowed) { try await all.remember(k.id, on: d.id) }
        #expect(p.heard.withLock { $0.isEmpty })
        try await all.remember(d.id, on: k.id)
        #expect(p.heard.withLock { $0.filter { $0.t == "remember" }.compactMap { $0["mac"]?.text } } == Self.macs)
    }
}
