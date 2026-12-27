import Foundation
import NovrinKit
@testable import RemoteCore
import Testing

/// Against the other systems, started by cross/run.sh.
@Suite(.serialized) @MainActor struct CrossTests {
    nonisolated static func given(_ name: String) -> String? { ProcessInfo.processInfo.environment[name] }
    func mine() -> Computers { Computers(folder: AppFolder(url: .temporaryDirectory.appendingPathComponent("remote-\(UUID())")), tokens: MemoryTokens(), name: "Cross Mac") }

    @Test(.enabled(if: given("NOVRIN_CROSS_HOST") != nil)) func seesAndControlsTheDesktop() async throws {
        let all = mine(), notes = Notes()
        // a link at home, or a code alone through the meeting point
        let how = Self.given("NOVRIN_CROSS_HOST")!
        if let relay = Self.given("NOVRIN_RELAY") { try all.setMeeting(relay) }
        let c = if let link = PairLink(how) { try await all.pair(link) } else { try await all.pair(address: "", code: how) }
        if PairLink(how) == nil { #expect(c.address == nil && c.anywhere != nil) }
        #expect(c.name == "Desk" && c.system == "windows")
        let s = ViewerSession(all, c.id, clipboard: notes)
        s.connect()
        #expect(await until(30) { s.picture != nil })
        let p = try #require(s.picture)
        #expect(p.width == 800 && p.height == 400 && near(grey(p, 700, 300), 40))
        for i in [RemoteInput.move(x: 0.25, y: 0.75), .button(.left, down: true, x: 0.25, y: 0.75), .button(.left, down: false, x: 0.25, y: 0.75), .scroll(dx: 0, dy: -3), .key("KeyA", down: true), .key("KeyA", down: false), .text("héllo 👋")] { s.send(i) }
        notes.put("from the Mac")
        // the owner gave this right after pairing
        #expect(await until(20) { (try? s.sendClipboard()) != nil })
        try await Task.sleep(for: .milliseconds(200))
        try s.getClipboard()
        #expect(await until(20) { notes.get() == "from the Mac back" })
        s.send(.key("ShiftLeft", down: true))
        try await Task.sleep(for: .milliseconds(200))
        await s.close()
    }
    @Test(.enabled(if: given("NOVRIN_CROSS_FILE") != nil)) func isSeenAndControlled() async throws {
        let r = try await Rig()
        r.screen.s.withLock { $0.real = true }
        r.notes.put("from the Mac")
        if let relay = Self.given("NOVRIN_RELAY") {
            await r.host.use(try #require(MeetingPoint(typed: relay)))
            try await r.host.set(anywhere: true)
        }
        let code = try await r.host.newCode()
        if Self.given("NOVRIN_RELAY") != nil {
            #expect(await until(40) { await r.host.status.meeting == .waiting })
            try await Task.sleep(for: .milliseconds(500)) // the room of the code too
        }
        try (Self.given("NOVRIN_RELAY") != nil ? code.code : try #require(code.links.first).text).write(toFile: Self.given("NOVRIN_CROSS_FILE")!, atomically: true, encoding: .utf8)
        #expect(await until(90) { await r.host.status.devices.count == 1 })
        try await r.host.set([.see, .control, .clipboard], for: try #require(await r.host.status.devices.first).id)
        #expect(await until(60) { r.input.got.contains(.text("héllo 👋")) })
        #expect(await until(20) { r.input.got.last == .key("ShiftLeft", down: false) })
        #expect(r.input.got == [.move(x: 0.25, y: 0.75), .button(.left, down: true, x: 0.25, y: 0.75), .button(.left, down: false, x: 0.25, y: 0.75), .scroll(dx: 0, dy: -3), .key("KeyA", down: true), .key("KeyA", down: false), .text("héllo 👋"), .key("ShiftLeft", down: true), .key("ShiftLeft", down: false)])
        #expect(await until(20) { await r.host.status.viewer == nil })
        let d = try #require(await r.host.status.devices.first)
        #expect(["Desk PC windows", "Phone android"].contains("\(d.name) \(d.kind)"))
        await r.host.stop()
    }
    @Test(.enabled(if: given("NOVRIN_CROSS_WAKER") != nil)) func pairsWithTheWakerAndTeachesIt() async throws {
        let folder = AppFolder(url: .temporaryDirectory.appendingPathComponent("remote-\(UUID())")), tokens = MemoryTokens()
        let w = try await Computers(folder: folder, tokens: tokens, name: "Cross Mac").pair(try #require(PairLink(Self.given("NOVRIN_CROSS_WAKER")!)))
        #expect(w.system == "waker" && w.name == "Little box")
        let pc = Computer(id: UUID(), name: "PC", address: w.address, fingerprint: w.fingerprint, system: "windows", macs: ["aa:bb:cc:dd:ee:07"])
        try JSONStore<[Computer]>(folder: folder, name: "computers.json").save([pc, w])
        try await Computers(folder: folder, tokens: tokens, name: "Cross Mac").remember(pc.id, on: w.id)
    }
}
