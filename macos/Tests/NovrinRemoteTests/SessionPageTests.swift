import AppKit
import NovrinKit
@testable import NovrinRemote
import os
import RemoteCore
import SwiftUI
import Testing

/// Writes down what would have been done here.
final class NotedInput: InputSink {
    let all = OSAllocatedUnfairLock<[RemoteInput]>(initialState: [])
    var sinceLocalInput: Double { .infinity }
    var mayControl: Bool { true }
    func begin() {}
    func end() {}
    func send(_ input: RemoteInput, screen: String) { all.withLock { $0.append(input) } }
    func has(_ i: RemoteInput) -> Bool { all.withLock { $0.contains(i) } }
}
struct NotedSign: Indicator { func show(_ viewer: ConnectedViewer) async -> Bool { true }; func hide() async {} }

/// The picture of a host on 127.0.0.1, in a window that never comes in front.
@MainActor final class Stand {
    let folder = AppFolder(url: .temporaryDirectory.appendingPathComponent("remote-page-\(UUID())")), input = NotedInput()
    let host: RemoteHost, navigation: Navigation, window: NSWindow, scroll: PictureScroll, model: SessionModel
    init() async throws {
        let computers = Computers(folder: folder.folder("viewer"), tokens: MemoryTokens(), name: "Viewer")
        host = try RemoteHost(onlyThisMac: folder.folder("host"), name: "Host", parts: .init(screen: PretendScreen(), input: input, clipboard: PretendClipboard(), indicator: NotedSign(), magic: PretendSender(), known: { [] }))
        navigation = Navigation(computers, HostModel(folder: folder.folder("own"), name: "Viewer", computers: computers, isPretend: true, stage: FakeStage().stage), isPretend: true)
        try await host.turnOn()
        let end = ContinuousClock.now + .seconds(6)
        while await host.status.port == nil, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(20)) }
        await navigation.pair(try #require(try await host.newCode().links.first))
        navigation.windowIsKey = true
        navigation.connect(try #require(computers.list.first).id)
        model = try #require(navigation.live)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        scroll = PictureScroll(model)
        scroll.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        window.contentView = scroll
        model.start()
        #expect(await until { self.model.hasPicture && self.model.mayAct })
    }
    var picture: PictureView { scroll.sheet }
    func key(_ code: UInt16, _ type: NSEvent.EventType, _ flags: UInt = 0) -> NSEvent {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: .init(rawValue: flags), timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
    }
    /// From the bottom left of the window.
    func mouse(_ type: NSEvent.EventType, _ x: Double, _ y: Double) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    func end() async { await navigation.closeSession(); await host.stop(); window.contentView = nil; try? FileManager.default.removeItem(at: folder.url) }
}

@Suite(.serialized) @MainActor struct SessionPageTests {
    @Test func aPointFindsItsPlace() throws {
        // Fitted: bars of nothing above and below
        let f = Placement(pixels: CGSize(width: 1600, height: 900), room: CGSize(width: 800, height: 600), density: 2, isFitted: true, bar: 15)
        #expect(f.picture == CGRect(x: 0, y: 75, width: 800, height: 450) && f.sheet == CGSize(width: 800, height: 600) && f.bars == (false, false))
        #expect(f.place(CGPoint(x: 400, y: 74)) == nil && f.place(CGPoint(x: 400, y: 526)) == nil)
        #expect(try #require(f.place(CGPoint(x: 200, y: 75))) == (0.25, 0) && f.nearest(CGPoint(x: 900, y: 0)) == (1, 0))
        // Upright, beside it
        let u = Placement(pixels: CGSize(width: 900, height: 1800), room: CGSize(width: 800, height: 600), density: 1, isFitted: true, bar: 15)
        #expect(u.picture == CGRect(x: 250, y: 0, width: 300, height: 600) && u.place(CGPoint(x: 249, y: 300)) == nil)
        // Real size: a pixel is a pixel, half a point on Retina
        let r = Placement(pixels: CGSize(width: 1600, height: 900), room: CGSize(width: 1000, height: 600), density: 2, isFitted: false, bar: 15)
        #expect(r.picture == CGRect(x: 100, y: 75, width: 800, height: 450) && r.bars == (false, false))
        let l = Placement(pixels: CGSize(width: 1600, height: 900), room: CGSize(width: 1000, height: 600), density: 1, isFitted: false, bar: 15)
        #expect(l.picture == CGRect(x: 0, y: 0, width: 1600, height: 900) && l.sheet == l.picture.size && l.bars == (true, true))
        #expect(l.nearest(CGPoint(x: 1200, y: 450)) == (0.75, 0.5))
        // The bar at the side takes room, so that one below is needed too
        #expect(Placement(pixels: CGSize(width: 990, height: 900), room: CGSize(width: 1000, height: 600), density: 1, isFitted: false, bar: 15).bars == (true, true))
        #expect(Placement(pixels: .zero, room: .zero, density: 2, isFitted: true, bar: 15).place(.zero) == nil)
    }
    @Test func keysAreNamedByPlace() {
        #expect(KeyNames.name(0) == "KeyA" && KeyNames.name(105) == "F13" && KeyNames.name(114) == "Insert" && KeyNames.name(55) == "MetaLeft" && KeyNames.name(63) == nil)
        // The left one is still down when the right one comes up
        #expect(KeyNames.isDown(60, flags: 0x20002) == false && KeyNames.isDown(56, flags: 0x20002) == true && KeyNames.isDown(56, flags: 0x20000) == true && KeyNames.isDown(0, flags: 0) == nil)
        #expect(SpecialKey("", "AltLeft", "Tab").inputs == [.key("AltLeft", down: true), .key("Tab", down: true), .key("Tab", down: false), .key("AltLeft", down: false)])
    }
    @Test func onlyWithTheFocusAndEverythingIsLetGoOfAfterIt() async throws {
        let s = try await Stand(), v = s.picture
        #expect(!v.take(s.key(0, .keyDown)))
        // The first click takes the focus and does nothing there
        v.mouseDown(with: s.mouse(.leftMouseDown, 400, 300))
        v.mouseUp(with: s.mouse(.leftMouseUp, 400, 300))
        #expect(s.model.isLive && s.window.firstResponder === v)
        v.mouseDown(with: s.mouse(.leftMouseDown, 200, 300))
        #expect(v.take(s.key(55, .flagsChanged, 0x100008)) && v.take(s.key(8, .keyDown, 0x100008)))
        #expect(await until { s.input.has(.key("KeyC", down: true)) })
        #expect(s.input.has(.button(.left, down: true, x: 0.25, y: 0.5)) && s.input.has(.key("MetaLeft", down: true)) && !s.input.has(.key("KeyA", down: true)))
        // The window loses the focus
        s.navigation.windowIsKey = false
        #expect(await until { s.input.has(.key("KeyC", down: false)) && s.input.has(.key("MetaLeft", down: false)) && s.input.has(.button(.left, down: false, x: 0.25, y: 0.5)) })
        #expect(!v.take(s.key(1, .keyDown)))
        // The picture loses it
        s.navigation.windowIsKey = true
        #expect(v.take(s.key(1, .keyDown)))
        s.window.makeFirstResponder(nil)
        #expect(await until { s.input.has(.key("KeyS", down: false)) })
        #expect(!s.model.isLive)
        // Control-Option-Command gives everything back
        s.window.makeFirstResponder(v)
        #expect(v.take(s.key(59, .flagsChanged, 0x40001)) && v.take(s.key(58, .flagsChanged, 0xC0021)) && s.model.isLive)
        #expect(v.take(s.key(55, .flagsChanged, 0x1C0029)) && !s.model.isLive)
        #expect(await until { s.input.has(.key("ControlLeft", down: false)) && s.input.has(.key("AltLeft", down: false)) })
        await s.end()
    }
    @Test func viewOnlySendsNothingAndAHiddenWindowPauses() async throws {
        let s = try await Stand(), v = s.picture
        s.window.makeFirstResponder(v)
        s.model.viewOnly = true
        #expect(!s.model.isLive && !v.take(s.key(0, .keyDown)))
        s.model.press(.init("", "Escape"))
        s.model.act(.lock)
        v.mouseDown(with: s.mouse(.leftMouseDown, 200, 300))
        s.model.viewOnly = false
        s.model.press(.init("", "Tab"))
        #expect(await until { s.input.has(.key("Tab", down: false)) })
        #expect(s.input.all.withLock { $0 } == [.key("Tab", down: true), .key("Tab", down: false)])
        s.navigation.windowIsSeen = false
        #expect(s.model.session.paused)
        s.navigation.windowIsSeen = true
        #expect(!s.model.session.paused)
        s.navigation.ask(.lock(name: "Host"))
        s.navigation.act(.lock)
        #expect(await until { s.input.has(.lock) })
        #expect(s.navigation.question == nil)
        await s.end()
        #expect(s.navigation.session == nil && s.navigation.live == nil && s.model.session.state == .ended("You ended the connection."))
    }
    @Test func theRealSizeIsScrolled() async throws {
        let s = try await Stand(), v = s.picture
        s.model.isFitted = false
        s.scroll.isFitted = false
        s.scroll.setFrameSize(NSSize(width: 300, height: 200))
        let p = v.placement, inside = s.scroll.contentView.bounds.size
        #expect(p.picture.width > 300 && s.scroll.hasHorizontalScroller && s.scroll.hasVerticalScroller)
        v.scroll(NSPoint(x: p.sheet.width - inside.width, y: p.sheet.height - inside.height))
        s.window.makeFirstResponder(v)
        let corner = v.convert(NSPoint(x: p.sheet.width - 1, y: p.sheet.height - 1), to: nil)
        v.mouseMoved(with: s.mouse(.mouseMoved, corner.x, corner.y))
        #expect(await until { s.input.all.withLock { $0.contains { if case .move(let x, let y) = $0 { x > 0.99 && y > 0.99 } else { false } } } })
        await s.end()
    }
}
