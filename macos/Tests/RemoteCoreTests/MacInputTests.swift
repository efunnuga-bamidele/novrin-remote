import Carbon.HIToolbox
import CoreGraphics
import Foundation
import NovrinKit
import os
@testable import RemoteCore
import Testing

final class FakeHands: HandSystem {
    struct S { var may = true, isISO = false, canLock = true, events: [HandEvent] = [], log: [String] = [], heard: (@Sendable (Int64) -> Void)? }
    let s = OSAllocatedUnfairLock(initialState: S())
    static let left = Display(id: 2, bounds: CGRect(x: -1000, y: -100, width: 1000, height: 500), scale: 1, main: false)
    var mayControl: Bool { s.withLock { $0.may } }
    var isISO: Bool { s.withLock { $0.isISO } }
    var log: [String] { s.withLock { $0.log } }
    func displays() -> [Display] { [Display(id: 1, bounds: CGRect(x: 0, y: 0, width: 1000, height: 500), scale: 2, main: true), Self.left] }
    func post(_ e: [HandEvent]) { s.withLock { $0.events += e } }
    func listen(_ heard: @escaping @Sendable (Int64) -> Void) -> Bool { s.withLock { $0.heard = heard; $0.log.append("listen") }; return true }
    func stopListening() { s.withLock { $0.heard = nil; $0.log.append("deaf") } }
    func lock() -> Bool { s.withLock { $0.log.append("lock"); return $0.canLock } }
    func sleep() { s.withLock { $0.log.append("sleep") } }
    func took() -> [HandEvent] { s.withLock { s in defer { s.events = [] }; return s.events } }
}

struct MacInputTests {
    let f = FakeHands(), m: MacInput
    init() { m = MacInput(f); m.begin() }

    @Test func keysAreWhereTheMacHasThem() {
        for (n, c) in [("KeyA", kVK_ANSI_A), ("KeyQ", kVK_ANSI_Q), ("KeyZ", kVK_ANSI_Z), ("KeyM", kVK_ANSI_M), ("Digit0", kVK_ANSI_0), ("Digit5", kVK_ANSI_5), ("Digit6", kVK_ANSI_6), ("Digit9", kVK_ANSI_9), ("Minus", kVK_ANSI_Minus), ("Backquote", kVK_ANSI_Grave), ("Enter", kVK_Return), ("Backspace", kVK_Delete), ("Delete", kVK_ForwardDelete), ("ArrowUp", kVK_UpArrow), ("PageDown", kVK_PageDown), ("F1", kVK_F1), ("F4", kVK_F4), ("F12", kVK_F12), ("F20", kVK_F20), ("Numpad7", kVK_ANSI_Keypad7), ("Numpad8", kVK_ANSI_Keypad8), ("NumpadEnter", kVK_ANSI_KeypadEnter), ("MetaRight", kVK_RightCommand), ("AltLeft", kVK_Option), ("ControlRight", kVK_RightControl), ("IntlBackslash", kVK_ISO_Section)] { #expect(KeyPlaces.all[n] == UInt16(c), "\(n)") }
        let twice = Dictionary(grouping: KeyPlaces.all.keys, by: { KeyPlaces.all[$0]! }).values.filter { $0.count > 1 }
        #expect(Set(twice.map { Set($0) }) == [["Insert", "Help"], ["PrintScreen", "F13"], ["ScrollLock", "F14"], ["Pause", "F15"]])
    }
    @Test func europeanKeyboardsHaveTwoKeysTheOtherWayRound() {
        #expect([40, 41, 42].map { KeyNames.isISO(keyboardType: $0) } == [false, true, false])
        #expect(KeyNames.name(50, isISO: false) == "Backquote" && KeyNames.name(10, isISO: false) == "IntlBackslash")
        #expect(KeyNames.name(10, isISO: true) == "Backquote" && KeyNames.name(50, isISO: true) == "IntlBackslash")
        #expect(KeyPlaces.code("Backquote", isISO: false) == 50 && KeyPlaces.code("Backquote", isISO: true) == 10 && KeyPlaces.code("IntlBackslash", isISO: true) == 50)
        // Every other key stays, and between two keyboards of one kind each code arrives as it was
        for isISO in [false, true] { for c in Set(KeyPlaces.all.values) where c != 63 { #expect(KeyNames.name(c, isISO: isISO).flatMap { KeyPlaces.code($0, isISO: isISO) } == c) } }
        #expect(KeyNames.name(0, isISO: true) == "KeyA" && KeyPlaces.code("Nonsense", isISO: true) == nil)
    }
    @Test func theHostUsesItsOwnKeyboardForAWholeSession() {
        let f = FakeHands(), m = MacInput(f)
        f.s.withLock { $0.isISO = true }
        m.begin()
        m.send(.key("Backquote", down: true), screen: "1")
        f.s.withLock { $0.isISO = false }
        m.send(.key("Backquote", down: false), screen: "1")
        #expect(f.took() == [.key(10, down: true, again: false, []), .key(10, down: false, again: false, [])])
        m.end()
        m.begin()
        m.send(.key("Backquote", down: true), screen: "1")
        #expect(f.took() == [.key(50, down: true, again: false, [])])
        m.end()
    }
    @Test func modifiersRepeatAndRelease() {
        let cmd = KeyPlaces.modifiers[55]!, shift = KeyPlaces.modifiers[56]!
        for (k, d) in [("MetaLeft", true), ("MetaLeft", true), ("ShiftLeft", true), ("KeyC", true), ("KeyC", true), ("ShiftLeft", false), ("ArrowUp", true), ("Nonsense", true), ("KeyX", false)] { m.send(.key(k, down: d), screen: "1") }
        #expect(f.took() == [.key(55, down: true, again: false, cmd), .key(56, down: true, again: false, cmd.union(shift)), .key(8, down: true, again: false, cmd.union(shift)), .key(8, down: true, again: true, cmd.union(shift)), .key(56, down: false, again: false, cmd), .key(126, down: true, again: false, cmd.union([.maskNumericPad, .maskSecondaryFn]))])
        m.send(.button(.right, down: true, x: 0, y: 0), screen: "1")
        _ = f.took()
        m.end()
        #expect(f.took() == [.button(.right, down: false, .zero, clicks: 1, cmd), .key(8, down: false, again: false, cmd), .key(126, down: false, again: false, cmd.union([.maskNumericPad, .maskSecondaryFn])), .key(55, down: false, again: false, [])])
        m.end()
        m.send(.key("KeyA", down: true), screen: "1")
        #expect(f.took().isEmpty && f.log == ["listen", "deaf"])
    }
    @Test func clicksAndDragsStayOnTheChosenScreen() {
        m.send(.move(x: 1, y: 1), screen: "1")
        m.send(.move(x: 9, y: -9), screen: "2")
        m.send(.move(x: 0.5, y: 0.5), screen: "gone")
        #expect(f.took() == [.move(CGPoint(x: 999.5, y: 499.5), dragging: nil, dx: 0, dy: 0, []), .move(CGPoint(x: -1, y: -100), dragging: nil, dx: -1001, dy: -600, [])])
        let a = CGPoint(x: -500, y: 150), b = CGPoint(x: -400, y: 150)
        m.send(.button(.left, down: true, x: 0.5, y: 0.5, clicks: 2), screen: "2")
        m.send(.move(x: 0.6, y: 0.5), screen: "2")
        m.send(.button(.left, down: false, x: 0.6, y: 0.5), screen: "2")
        #expect(f.took() == [.move(a, dragging: nil, dx: -499, dy: 250, []), .button(.left, down: true, a, clicks: 2, []), .move(b, dragging: .left, dx: 100, dy: 0, []), .button(.left, down: false, b, clicks: 2, [])])
        m.send(.button(.left, down: true, x: 0.6, y: 0.5), screen: "2")
        m.send(.button(.left, down: false, x: 0, y: 0), screen: "gone")
        #expect(f.took() == [.button(.left, down: true, b, clicks: 1, []), .button(.left, down: false, b, clicks: 1, [])])
    }
    @Test func scrollKeepsTheRestAndTextIsCut() {
        for d in [0.4, 0.4, 0.4, -0.5, -0.5] { m.send(.scroll(dx: 0, dy: d), screen: "1") }
        m.send(.scroll(dx: -2, dy: 3), screen: "1")
        #expect(f.took() == [.scroll(x: 0, y: 1, []), .scroll(x: 0, y: -1, []), .scroll(x: -2, y: 3, [])])
        m.send(.key("MetaLeft", down: true), screen: "1")
        _ = f.took()
        let s = String(repeating: "a", count: 19) + "👋é\nb"
        m.send(.text(s), screen: "1")
        #expect(f.took().filter { if case .text(_, false) = $0 { false } else { true } } == [.text(String(repeating: "a", count: 19), down: true), .text("👋é", down: true), .key(36, down: true, again: false, []), .key(36, down: false, again: false, []), .text("b", down: true)])
        let long = String(repeating: "👨‍👩‍👧‍👦", count: 40) + "e" + String(repeating: "\u{301}", count: 50)
        let parts = InputPlan.typing(long).compactMap { if case .text(let t, true) = $0 { t } else { nil } }
        #expect(parts.flatMap(\.unicodeScalars) == Array(long.unicodeScalars) && parts.allSatisfy { $0.utf16.count <= 20 })
    }
    @Test func ownEventsAreNotLocalHands() {
        f.s.withLock { $0.heard }?(HandEvent.mark)
        #expect(m.sinceLocalInput == .infinity && m.noticesLocalInput)
        f.s.withLock { $0.heard }?(0)
        #expect(m.sinceLocalInput < 1)
    }
    @Test func nothingWithoutThePermission() {
        let f = FakeHands(), m = MacInput(f)
        f.s.withLock { $0.may = false }
        m.begin()
        for i in [RemoteInput.key("KeyA", down: true), .sleep, .lock] { m.send(i, screen: "1") }
        m.end()
        #expect(f.took().isEmpty && f.log.isEmpty && !m.noticesLocalInput)
    }
    @Test func lockAndSleepLetGoFirst() {
        m.send(.key("KeyA", down: true), screen: "1")
        m.send(.sleep, screen: "1")
        #expect(f.took().last == .key(0, down: false, again: false, []) && f.log == ["listen", "sleep"])
        m.send(.lock, screen: "1")
        #expect(f.took().isEmpty)
        f.s.withLock { $0.canLock = false }
        m.send(.lock, screen: "1")
        let e = f.took()
        #expect(e.count == 6 && e[2] == .key(12, down: true, again: false, KeyPlaces.modifiers[59]!.union(KeyPlaces.modifiers[55]!)) && e.last == .key(59, down: false, again: false, []))
    }
    /// Events are made here and thrown away, never posted.
    @Test func eventsSayWhatTheyShould() throws {
        let k = try #require(HandEvent.key(8, down: true, again: true, .maskCommand).event(nil)), t = try #require(HandEvent.text("é👋", down: true).event(nil)), b = try #require(HandEvent.button(.middle, down: true, CGPoint(x: -5, y: 7), clicks: 2, []).event(nil)), s = try #require(HandEvent.scroll(x: -2, y: 3, []).event(nil))
        #expect(k.type == .keyDown && k.flags.contains(.maskCommand) && k.getIntegerValueField(.keyboardEventKeycode) == 8 && k.getIntegerValueField(.keyboardEventAutorepeat) == 1)
        #expect(HandEvent.key(56, down: true, again: false, .maskShift).event(nil)?.type == .flagsChanged)
        var n = 0, u = [UniChar](repeating: 0, count: 20)
        t.keyboardGetUnicodeString(maxStringLength: 20, actualStringLength: &n, unicodeString: &u)
        #expect(String(decoding: u.prefix(n), as: UTF16.self) == "é👋")
        #expect(b.type == .otherMouseDown && b.location == CGPoint(x: -5, y: 7) && b.getIntegerValueField(.mouseEventClickState) == 2 && b.getIntegerValueField(.mouseEventButtonNumber) == 2)
        #expect(s.getIntegerValueField(.scrollWheelEventDeltaAxis1) == 3 && s.getIntegerValueField(.scrollWheelEventDeltaAxis2) == -2)
        #expect([k, t, b, s].allSatisfy { $0.getIntegerValueField(.eventSourceUserData) == HandEvent.mark })
    }
    @Test func aViewerSeesAndControlsThroughAllOfIt() async throws {
        let folder = AppFolder(url: .temporaryDirectory.appendingPathComponent("remote-\(UUID())")), notes = Notes(), screens = FakeScreens(), hands = FakeHands()
        defer { try? FileManager.default.removeItem(at: folder.url) }
        let host = try RemoteHost(folder: folder, name: "x", parts: .init(screen: MacScreen(screens), input: MacInput(hands), clipboard: notes, indicator: notes, magic: notes, known: { [] }), port: 0, timing: Timing(), onlyThisMac: true) { _ in true }
        try await host.turnOn()
        #expect(await until { await host.status.port != nil })
        let a = Address(host: "127.0.0.1", port: try #require(await host.status.port))!, print = try HostIdentity.load(from: folder).fingerprint, code = try await host.newCode().code
        func dial() async throws -> Channel { try await Channel.dial(a, pin: print, timeout: 5, reader: FrameReader(pictures: true)).channel }
        let p = try await dial(), c = try await dial()
        p.send(Message("pair", ["name": "P", "proof": .text(Proof.viewer(code: code, fingerprint: print, name: "P"))]))
        c.send(Message("hello", ["token": try #require(await p.nextMessage()["token"])]))
        #expect(try await c.nextMessage()["screens"]?.list?.first?["width"]?.int == 640)
        c.send(Message("view", ["screen": "1", "max_side": 320]))
        #expect(await until { screens.s.withLock { $0.deliver } != nil })
        var px = [UInt32](repeating: 0, count: 320 * 200)
        func show() { screens.s.withLock { $0.deliver }?(buffer(320, 200, px)) }
        show()
        let first = try await c.next()
        guard case .picture(let h, _) = first else { Issue.record("no picture"); return }
        #expect(h.whole && h.width == 320 && h.height == 200)
        // two changes, of which the first is never sent
        px[0] = 1; show(); px[40] = 1; show()
        c.send(Message("seen", ["number": 1]))
        var seen = Set<UInt16>()
        while !seen.contains(32) { if case .picture(let h, _) = try await c.next() { #expect(!h.whole && h.h == 32); for x in stride(from: h.x, to: h.x + h.w, by: 32) { seen.insert(x) } } }
        #expect(seen == [0, 32])
        c.send(RemoteInput.button(.left, down: true, x: 1, y: 1).message)
        #expect(await until { hands.s.withLock { $0.events.count } == 2 })
        c.cancel()
        #expect(await until { hands.s.withLock { $0.events.last } == .button(.left, down: false, CGPoint(x: 999.5, y: 499.5), clicks: 1, []) && hands.log.last == "deaf" })
        #expect(await until { screens.log.contains("awake false") && screens.log.contains("stop") })
        await host.stop()
    }
}
