import AppKit
import NovrinKit
@testable import NovrinRemote
import NovrinUI
import os
@testable import RemoteCore
import Testing

/// Made and handed over, never posted.
@MainActor private func mouse(_ t: CGEventType, remote: Bool) throws -> NSEvent {
    let e = try #require(CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: .zero, mouseButton: .left))
    if remote { e.setIntegerValueField(.eventSourceUserData, value: HandEvent.mark) }
    return try #require(NSEvent(cgEvent: e))
}
@MainActor private func key(remote: Bool) throws -> NSEvent {
    let e = try #require(remote ? HandEvent.key(36, down: true, again: false, []).event(nil) : CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true))
    return try #require(NSEvent(cgEvent: e))
}
private let phone = ConnectedViewer(deviceID: "a", name: "Phone", kind: "android", since: .now)
@MainActor private func model(_ folder: AppFolder) -> HostModel {
    HostModel(folder: folder, name: "Host", computers: Computers(folder: folder, tokens: MemoryTokens(), name: "Host"), isPretend: true, stage: FakeStage().stage)
}
private func fresh() -> AppFolder { AppFolder(url: .temporaryDirectory.appendingPathComponent("remote-hands-\(UUID())")) }

private final class FakeInput: NoticingInput {
    struct S { var may = true, listening = false, log: [String] = [] }
    let s = OSAllocatedUnfairLock(initialState: S())
    var mayControl: Bool { s.withLock(\.may) }
    /// As `MacInput`: once true it stays so until the end.
    var noticesLocalInput: Bool { s.withLock(\.listening) }
    var sinceLocalInput: Double { .infinity }
    func begin() { s.withLock { $0.log.append("begin"); $0.listening = $0.may } }
    func end() { s.withLock { $0.log.append("end"); $0.listening = false } }
    func send(_ input: RemoteInput, screen: String) { s.withLock { $0.log.append("send") } }
}

@Suite(.serialized) @MainActor struct RemoteHandsTests {
    @Test func onlyTheHandsOfPeopleHereGetIn() throws {
        #expect(RemoteHands.mark == HandEvent.mark)
        let h = RemoteHands(), w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        var refused = 0
        h.refused = { refused += 1 }
        for t: CGEventType in [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .otherMouseDown, .mouseMoved] {
            #expect(!h.mayPass(try mouse(t, remote: true), in: w, at: .zero) && h.wereLast)
            #expect(h.mayPass(try mouse(t, remote: false), in: w, at: .zero) && !h.wereLast)
        }
        #expect(refused == 3)
        #expect(!h.mayPass(try key(remote: true)) && refused == 4)
        #expect(h.mayPass(try key(remote: false)) && refused == 4)
        for e in InputPlan.typing("x") + [.scroll(x: 0, y: 2, []), .key(56, down: true, again: false, .maskShift)] {
            let made = try #require(e.event(nil)), event = try #require(NSEvent(cgEvent: made))
            #expect(!h.mayPass(event))
        }
    }
    @Test func theDeviceMayPressDisconnectInTheSign() async throws {
        let h = RemoteHands(), sign = Sign(FakeStage().stage)
        #expect(await sign.show(phone))
        let bar = try #require(sign.bars.first)
        #expect(h.mayPass(try mouse(.leftMouseDown, remote: true), in: bar, at: .zero))
        #expect(h.mayPass(try mouse(.leftMouseDragged, remote: true), in: nil, at: .zero))
        #expect(h.mayPass(try mouse(.leftMouseUp, remote: true), in: nil, at: .zero), "or the button would stay down")
        #expect(!h.mayPass(try mouse(.leftMouseUp, remote: true), in: nil, at: .zero))
        #expect(!h.mayPass(try mouse(.rightMouseDown, remote: true), in: bar, at: .zero))
        await sign.hide()
    }
    @Test func inTheWindowOnlyDisconnectAndNotUnderAQuestion() async throws {
        let folder = fresh(), m = model(folder)
        defer { try? FileManager.default.removeItem(at: folder.url) }
        let n = Navigation(Computers(folder: folder, tokens: MemoryTokens(), name: "Host"), m, isPretend: true)
        var s = RemoteHost.Status()
        (s.isOn, s.viewer) = (true, phone)
        m.pretend(s)
        n.section = "this"
        let w = AppWindow.make(title: "Test", content: RootView(navigation: n, around: Surroundings(isPretend: true)))
        w.setFrameAutosaveName("")
        func place(_ v: NSView) -> DisconnectPlace.Place? { v as? DisconnectPlace.Place ?? v.subviews.lazy.compactMap(place).first }
        let root = try #require(w.contentView)
        #expect(await until { w.layoutIfNeeded(); return place(root).map { $0.isOn && $0.bounds.width > 40 } ?? false })
        let p = try #require(place(root)), f = p.convert(p.bounds, to: nil), middle = NSPoint(x: f.midX, y: f.midY)
        #expect(m.hands.mayPass(try mouse(.leftMouseDown, remote: true), in: w, at: middle) && m.notice == nil)
        #expect(!m.hands.mayPass(try mouse(.leftMouseDown, remote: true), in: w, at: NSPoint(x: f.minX - 20, y: f.midY)))
        #expect(m.notice?.contains("Phone") == true)
        m.notice = nil
        #expect(!m.hands.mayPass(try key(remote: true)) && m.notice == nil, "said once")
        n.ask(.badLink)
        #expect(await until { w.layoutIfNeeded(); return !p.isOn })
        #expect(!m.hands.mayPass(try mouse(.leftMouseDown, remote: true), in: w, at: middle))
    }
    @Test func aConnectedDeviceChangesNothingAlsoWithoutAnEvent() async throws {
        let p = try await Pair(), s = try await p.paired(), h = p.host
        s.connect()
        #expect(await until { h.status.viewer != nil })
        let d = try #require(h.status.devices.first)
        _ = h.hands.mayPass(try key(remote: true))
        h.set(.clipboard, true, for: d)
        h.newCode()
        h.turn(on: false)
        await #expect(throws: HostModel.OnlyHere.self) { try await h.remove(d) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(h.status.devices == [d] && h.status.code == nil && h.status.isOn && h.status.viewer != nil)
        _ = h.hands.mayPass(try key(remote: false))
        h.set(.clipboard, true, for: d)
        #expect(h.notice?.contains("Press Disconnect first") == true)
        h.newCode()
        h.set(.control, false, for: d)
        #expect(await until { h.status.devices.first?.rights == [.see] }, "less is always possible")
        #expect(h.status.code == nil)
        _ = h.hands.mayPass(try key(remote: true))
        await h.disconnect()
        #expect(await until { h.status.viewer == nil && h.notice == nil })
        h.newCode()
        #expect(await until { h.status.code != nil }, "nobody is connected, so nobody is held back")
        s.connect()
        #expect(await until { h.status.viewer != nil && h.status.code == nil }, "a code that was shown goes away")
        await s.close()
        await p.end()
    }

    @Test func aPermissionThatWentAndCameBackBeginsAnew() {
        let f = FakeInput(), i = SteadyInput(f, pause: .zero)
        i.begin()
        i.send(.lock, screen: "1")
        #expect(i.noticesLocalInput)
        f.s.withLock { $0.may = false }
        i.look()
        #expect(!i.noticesLocalInput, "the window has to say so")
        i.send(.lock, screen: "1")
        #expect(f.s.withLock(\.log) == ["begin", "send"])
        f.s.withLock { $0.may = true }
        i.send(.lock, screen: "1")
        #expect(f.s.withLock(\.log) == ["begin", "send", "end", "begin", "send"] && i.noticesLocalInput)
        i.end()
        i.look()
        #expect(f.s.withLock(\.log).last == "end")
    }

    @Test(arguments: ["host.json", "identity.json"]) func damagedFilesAreKeptAndTold(_ name: String) async throws {
        let folder = fresh(), bad = Data("{ broken".utf8)
        defer { try? FileManager.default.removeItem(at: folder.url) }
        #expect(model(folder).damage == nil)
        try folder.write(bad, to: name)
        let m = model(folder), kept = try #require(try FileManager.default.contentsOfDirectory(atPath: folder.url.path).first { $0.hasPrefix(name + ".damaged-") })
        #expect(try Data(contentsOf: folder.file(kept)) == bad)
        let words = try #require(m.damage)
        #expect(words.contains(kept) && words.contains("pair each"))
        #expect(Navigation(Computers(folder: folder, tokens: MemoryTokens(), name: "Host"), m, isPretend: true).section == "this")
        #expect(model(folder).damage == nil, "told once")
    }
    @Test func aCertificateThatIsNoneIsKeptAndTold() async throws {
        let folder = fresh()
        defer { try? FileManager.default.removeItem(at: folder.url) }
        try folder.write(Data(#"{"key":"AAAA","certificate":"AAAA"}"#.utf8), to: "identity.json")
        let m = model(folder)
        #expect(m.damage?.contains("identity.json.damaged-") == true)
        m.start()
        m.turn(on: true)
        #expect(await until { m.status.port != nil }, "it goes on with a new one")
        await m.stop()
    }
    @Test func wakingUpIsHeardUntilTheEnd() async {
        let centre = NotificationCenter()
        var n = 0
        let c = Changes(centre) { n += 1 }
        centre.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(await until { n >= 1 })
        c.stop()
        let before = n
        centre.post(name: NSWorkspace.didWakeNotification, object: nil)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(n == before)
    }
}
