import AppKit
import NovrinKit
@testable import NovrinRemote
import RemoteCore
import Testing

/// Screens that are not there: bars are only counted.
@MainActor final class FakeStage {
    var frames = [NSRect(x: 0, y: 0, width: 1440, height: 875), NSRect(x: 1440, y: 0, width: 1920, height: 1055)]
    var works = true
    /// So many times a bar is not there yet, as with the real window server.
    var late = 0
    var up: [NSPanel] = []
    var stage: Stage {
        Stage { self.frames } put: { p in if self.late > 0 { self.late -= 1; return false }; if self.works, !self.up.contains(p) { self.up.append(p) }; return self.works } remove: { p in self.up.removeAll { $0 === p } }
    }
}
@MainActor func until(_ s: Double = 6, _ what: () -> Bool) async -> Bool {
    let end = ContinuousClock.now + .seconds(s)
    while ContinuousClock.now < end { if what() { return true }; try? await Task.sleep(for: .milliseconds(20)) }
    return false
}
/// A host and a viewer on 127.0.0.1, with nothing real around them.
@MainActor final class Pair {
    let folder = AppFolder(url: .temporaryDirectory.appendingPathComponent("remote-app-\(UUID())")), stage = FakeStage()
    let mine: Computers, computers: Computers, host: HostModel, navigation: Navigation
    init() async throws {
        mine = Computers(folder: folder.folder("host"), tokens: MemoryTokens(), name: "Host")
        computers = Computers(folder: folder.folder("viewer"), tokens: MemoryTokens(), name: "Viewer")
        host = HostModel(folder: folder.folder("host"), name: "Host", computers: mine, isPretend: true, stage: stage.stage)
        navigation = Navigation(computers, host, isPretend: true)
        host.start()
        #expect(!host.status.isOn && host.status.port == nil)
        host.turn(on: true)
        #expect(await until { self.host.status.port != nil })
        host.newCode()
        #expect(await until { self.host.status.code != nil })
    }
    func paired() async throws -> ViewerSession {
        navigation.open(URL(string: try #require(host.status.code?.links.first?.text))!)
        guard case .pair(let link) = navigation.question else { throw CocoaError(.featureUnsupported) }
        #expect(host.status.devices.isEmpty)
        await navigation.pair(link)
        #expect(navigation.question == nil && navigation.problem == nil)
        return ViewerSession(computers, try #require(computers.list.first).id, clipboard: PretendClipboard())
    }
    func end() async { await host.stop(); try? FileManager.default.removeItem(at: folder.url) }
}

@Suite(.serialized) @MainActor struct AppTests {
    @Test func withoutTheSignNobodyGetsIn() async throws {
        let p = try await Pair(), s = try await p.paired()
        p.stage.works = false
        s.connect()
        #expect(await until { if case .ended = s.state { true } else { false } }, "\(s.state)")
        #expect(s.picture == nil && s.screens.isEmpty && p.host.status.viewer == nil && p.host.status.past.isEmpty && p.stage.up.isEmpty)
        await s.close()
        p.stage.works = true
        p.stage.frames = []
        let again = ViewerSession(p.computers, p.computers.list[0].id, clipboard: PretendClipboard())
        again.connect()
        #expect(await until { if case .ended = again.state { true } else { false } })
        #expect(again.picture == nil && p.host.status.past.isEmpty)
        await again.close()
        await p.end()
    }
    @Test func theSignStaysFollowsScreensAndEndsTheConnection() async throws {
        let p = try await Pair(), s = try await p.paired()
        #expect(p.host.news?.contains("Viewer") == true)
        s.connect()
        #expect(await until { s.picture != nil && p.host.status.viewer != nil })
        #expect(p.stage.up.count == 2 && p.host.sentence == "Viewer sees this screen")
        for (b, f) in zip(p.host.sign.bars, p.stage.frames) {
            #expect(f.contains(b.frame) && b.level == .screenSaver && !b.hidesOnDeactivate && !b.canHide && !b.styleMask.contains(.closable))
            #expect(b.collectionBehavior.isSuperset(of: [.canJoinAllSpaces, .fullScreenAuxiliary]))
            b.performClose(nil)
        }
        #expect(p.stage.up.count == 2)
        p.stage.frames.append(NSRect(x: 0, y: 900, width: 1000, height: 700))
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        #expect(await until { p.stage.up.count == 3 })
        p.stage.works = false
        #expect(await until { if case .ended = s.state { true } else { false } }, "a sign that cannot stay ends the connection: \(s.state)")
        #expect(await until { p.host.status.viewer == nil && p.stage.up.isEmpty && p.host.sign.bars.isEmpty })
        #expect(p.host.status.past.first?.ended != nil)
        await s.close()
        await p.end()
    }
    @Test func theSignMayComeAMomentLate() async {
        let f = FakeStage(), sign = Sign(f.stage), v = ConnectedViewer(deviceID: "a", name: "Phone", kind: "android", since: .now)
        f.late = 3
        #expect(await sign.show(v))
        #expect(f.up.count == 2)
        await sign.hide()
        f.works = false
        #expect(await !sign.show(v))
        #expect(sign.bars.isEmpty && sign.viewer == nil)
    }
    @Test func linksOnlyAskAndNeverReplaceAQuestion() async throws {
        let p = try await Pair(), n = p.navigation, link = URL(string: try #require(p.host.status.code?.links.first?.text))!
        n.open(URL(string: "novrinremote://pair?h=127.0.0.1")!)
        #expect(n.question == .badLink)
        n.open(link)
        try await Task.sleep(for: .milliseconds(200))
        #expect(p.host.status.devices.isEmpty && p.host.status.code != nil)
        let asked = n.question
        n.open(URL(string: "novrinremote://pair?h=127.0.0.1")!)
        #expect(n.question == asked && n.message != nil)
        n.close()
        #expect(n.question == nil && p.computers.list.isEmpty)
        await p.end()
    }
    @Test func aComputerIsReadyThenAwayRenamedMovedAndForgotten() async throws {
        let p = try await Pair(), n = p.navigation
        _ = try await p.paired()
        let c = try #require(p.computers.list.first)
        #expect(await until { n.reach[c.id] == .ready })
        #expect(p.host.status.past.isEmpty, "looking is not a connection")
        await n.rename(c.id, to: "Desk")
        #expect(p.computers[c.id]?.name == "Desk")
        n.ask(.move(c.id, name: "Desk", address: c.address.label))
        await n.move(c.id, to: "not an address")
        #expect(n.question != nil && n.problem == Problem.badAddress.text)
        await n.move(c.id, to: "127.0.0.1:1")
        #expect(n.question == nil && n.reach[c.id] == .away(.notReached))
        n.connect(c.id)
        var ended = false
        n.endSession = { ended = true }
        await n.closeSession()
        #expect(ended && n.session == nil)
        await n.forget(c.id)
        #expect(p.computers.list.isEmpty && n.reach[c.id] == nil)
        await p.end()
    }
}
