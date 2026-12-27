#if DEBUG
import AppKit
import NovrinKit
import os
import RemoteCore

/// `NOVRIN_SELFTEST=<empty folder>` drives the app against a second host on 127.0.0.1, and quits.
/// Exit code 0 when everything was right. Nothing is shown, and nothing of the real Mac is touched: no screen, mouse, clipboard or Keychain.
@MainActor enum SelfTest {
    /// Writes down what would have been done at the other computer.
    private final class Hands: InputSink {
        private let all = OSAllocatedUnfairLock<[RemoteInput]>(initialState: [])
        var sinceLocalInput: Double { .infinity }
        var mayControl: Bool { true }
        func begin() {}
        func end() {}
        func send(_ input: RemoteInput, screen: String) { all.withLock { $0.append(input) } }
        func did(_ i: RemoteInput) -> Bool { all.withLock { $0.contains(i) } }
        var isIdle: Bool { all.withLock(\.isEmpty) }
        func forget() { all.withLock { $0 = [] } }
    }
    /// Where the bars of the sign would be. It can be made to fail.
    @MainActor private final class Screens {
        var works = true
        private(set) var up: [NSPanel] = []
        var stage: Stage {
            Stage { [NSRect(x: 0, y: 0, width: 1440, height: 875)] } put: { p in
                if self.works, !self.up.contains(p) { self.up.append(p) }
                return self.works
            } remove: { p in self.up.removeAll { $0 === p } }
        }
    }

    /// The folder of the app's own data, or nil when no self-test was asked for. Ends the app when the folder is not an empty one.
    static let folder: AppFolder? = {
        guard let path = ProcessInfo.processInfo.environment["NOVRIN_SELFTEST"] else { return nil }
        guard !path.isEmpty, (try? FileManager.default.contentsOfDirectory(atPath: path))?.isEmpty == true else { say("NOVRIN_SELFTEST is an empty folder", false); exit(1) }
        return AppFolder(url: URL(fileURLWithPath: path, isDirectory: true)).folder("data")
    }()
    private static var bad = 0, right = 0

    static func runIfAsked(_ app: AppDelegate) -> Bool {
        guard let folder else { return false }
        // Not a task: it also ends an app whose main thread hangs
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 55)
            print("BAD  done within 55 seconds")
            fflush(stdout)
            exit(1)
        }
        Task {
            do { try await run(app, folder.url.deletingLastPathComponent()) } catch { say("\(error)", false); finish() }
        }
        return true
    }
    private static func say(_ what: String, _ ok: Bool) {
        if ok { right += 1 } else { bad += 1 }
        print(ok ? "ok  " : "BAD ", what)
        fflush(stdout)
    }
    private static func finish() -> Never {
        print(bad == 0 ? "ok   all \(right) of it" : "BAD  \(bad) wrong")
        fflush(stdout)
        exit(bad == 0 ? 0 : 1)
    }
    private static func rest(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    /// A host hears four connections a second from one address, so what connects waits for a new second.
    private static func newSecond() async { await rest(1.1) }
    /// Waits for it, for a few seconds.
    private static func expect(_ what: String, _ check: () async -> Bool) async {
        let end = ContinuousClock.now + .seconds(6)
        while !(await check()), ContinuousClock.now < end { await rest(0.02) }
        say(what, await check())
    }
    private struct Missing: LocalizedError { let what: String; var errorDescription: String? { "\(what) is missing" } }
    private static func need<T>(_ what: String, _ t: T?) throws -> T { if let t { t } else { throw Missing(what: what) } }

    // MARK: Fingers

    /// The text fields of the window from top to bottom.
    private static func fields(_ v: NSView) -> [NSTextField] {
        func all(_ v: NSView) -> [NSTextField] { ((v as? NSTextField).map { $0.isEditable ? [$0] : [] } ?? []) + v.subviews.flatMap(all) }
        return all(v).sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }
    }
    /// Return presses the main button of what is shown.
    private static func pressReturn(_ w: NSWindow) {
        let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        if !w.performKeyEquivalent(with: e) { say("Return presses the main button", false) }
    }
    /// Types into the pairing form that is shown, and presses Return.
    private static func pair(_ address: String, _ code: String, _ w: NSWindow) async {
        await expect("the pairing form is there") { fields(w.contentView!).count == 2 }
        for (f, text) in zip(fields(w.contentView!), [address, code]) {
            guard w.makeFirstResponder(f), let editor = w.firstResponder as? NSTextView else { return say("a field can be typed into", false) }
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
            await rest(0.1)
        }
        pressReturn(w)
    }
    /// A code that is enough alone asks for the meeting point while there is none. The form is empty again after it.
    private static func typeLongCode(_ w: NSWindow) async {
        await expect("the pairing form is there") { fields(w.contentView!).count == 2 }
        for (text, count) in [("7K3Q-MX9T-2BCD-EFGH", 3), ("", 2)] {
            let all = fields(w.contentView!)
            guard all.count > 1, w.makeFirstResponder(all[1]), let editor = w.firstResponder as? NSTextView else { return say("the code can be typed", false) }
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
            await expect(count == 3 ? "a long code without an address asks for the meeting point" : "and without the code it does not") { fields(w.contentView!).count == count }
        }
    }
    /// Given to the view: a window without the focus would keep the click for itself.
    private static func click(_ v: NSView, _ p: NSPoint, up: Bool = true) {
        guard let w = v.window else { return }
        func event(_ type: NSEvent.EventType) -> NSEvent { NSEvent.mouseEvent(with: type, location: v.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
        v.mouseDown(with: event(.leftMouseDown))
        if up { v.mouseUp(with: event(.leftMouseUp)) }
    }
    private static func key(_ code: UInt16, _ type: NSEvent.EventType, _ w: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
    }
    /// macOS tells the delegate the same way. The window itself never gets the focus.
    private static func focus(_ on: Bool, _ w: NSWindow) { NotificationCenter.default.post(name: on ? NSWindow.didBecomeKeyNotification : NSWindow.didResignKeyNotification, object: w) }

    // MARK: The steps

    private static func run(_ app: AppDelegate, _ out: URL) async throws {
        let w = app.window, navigation = app.navigation, computers = navigation.computers
        say("nothing real is touched", app.around.isPretend && computers.list.isEmpty && !navigation.host.status.isOn)
        w.setFrameAutosaveName("")
        w.setContentSize(NSSize(width: 1200, height: 740))
        (w.alphaValue, w.ignoresMouseEvents) = (0, true)
        // Other windows cover it. That would pause the picture, and let go of the keys at a moment of its own
        NotificationCenter.default.removeObserver(app, name: NSWindow.didChangeOcclusionStateNotification, object: w)
        w.orderBack(nil)
        navigation.windowIsSeen = true

        // The other computer, and another device of the same person
        let hands = Hands(), its = PretendClipboard(), screens = Screens(), sign = Sign(screens.stage, pause: .milliseconds(200))
        let host = try RemoteHost(onlyThisMac: AppFolder(url: out).folder("host"), name: "Other", parts: .init(screen: PretendScreen(), input: hands, clipboard: its, indicator: sign, magic: PretendSender(), known: { [] }))
        sign.disconnect = { await host.disconnect() }
        try await host.turnOn()
        await expect("the other computer listens") { await host.status.port != nil }
        let second = Computers(folder: AppFolder(url: out).folder("second"), tokens: MemoryTokens(), name: "Second")

        // Pairing by link
        navigation.open(URL(string: "novrinremote://pair?h=127.0.0.1")!)
        say("a broken link says so", navigation.question == .badLink)
        let link = try need("the link", try await host.newCode().links.first)
        navigation.open(URL(string: link.text)!)
        say("a link only asks", navigation.question == .pair(link))
        await rest(0.4)
        let asked = await host.status
        say("nothing is said to it before the answer", asked.devices.isEmpty && asked.code != nil && computers.list.isEmpty)
        // What its button Pair does. Return does nothing there, on purpose
        await navigation.pair(link)
        await expect("paired by link") { navigation.question == nil && computers.list.count == 1 }
        let first = try need("the paired computer", computers.list.first)
        await expect("it is ready") { navigation.reach[first.id] == .ready }

        // Forgotten
        navigation.ask(.forget(first.id, name: first.name))
        await navigation.forget(first.id)
        say("forgotten", navigation.question == nil && computers.list.isEmpty && navigation.reach[first.id] == nil)

        // Pairing by address and code
        await newSecond()
        let code = try await host.newCode().shown
        await typeLongCode(w)
        await pair(link.address.label, code.hasPrefix("A") ? "BBBBB-BBBBB" : "AAAAA-AAAAA", w)
        await expect("a wrong code says so") { navigation.problem == Problem.wrongCode.text && !navigation.isBusy }
        say("and keeps nothing", computers.list.isEmpty)
        await newSecond()
        await pair(link.address.label, code, w)
        await expect("paired by address and code") { computers.list.count == 1 && !navigation.isBusy }
        let id = try need("the paired computer", computers.list.first).id
        let device = try need("this device in its list", await host.status.devices.last)

        // Without a sign nobody gets in
        await newSecond()
        screens.works = false
        navigation.connect(id)
        let refused = try need("the session", navigation.live)
        await expect("no sign, nobody gets in") { if case .ended = refused.session.state { true } else { false } }
        let after = await host.status
        say("and nothing was seen or done", after.viewer == nil && after.past.isEmpty && !refused.hasPicture && hands.isIdle && sign.bars.isEmpty)
        screens.works = true
        await navigation.closeSession()

        // Connected
        await newSecond()
        navigation.connect(id)
        let live = try need("the session", navigation.live)
        await expect("connected") { live.session.state == .open }
        await expect("the sign says who sees it") { sign.viewer?.deviceID == device.id && screens.up.count == 1 }
        await expect("the picture is shown") { live.hasPicture && live.view?.window === w && live.view?.placement.picture.isEmpty == false }
        let v = try need("the view of the picture", live.view), middle = NSPoint(x: v.placement.picture.midX, y: v.placement.picture.midY)

        // Mouse and keys
        click(v, middle)
        say("without the window's focus nothing goes there", !v.take(key(0, .keyDown, w)) && !live.isLive)
        focus(true, w)
        w.makeFirstResponder(v)
        say("with it mouse and keys do", live.isLive)
        say("a key is taken", v.take(key(0, .keyDown, w)))
        await expect("the key arrives") { hands.did(.key("KeyA", down: true)) }
        click(v, middle, up: false)
        await expect("the mouse arrives") { hands.did(.button(.left, down: true, x: 0.5, y: 0.5)) }
        say("both are still held", !hands.did(.key("KeyA", down: false)) && !hands.did(.button(.left, down: false, x: 0.5, y: 0.5)))
        focus(false, w)
        await expect("everything is let go of when the window loses the focus") { hands.did(.key("KeyA", down: false)) && hands.did(.button(.left, down: false, x: 0.5, y: 0.5)) }
        say("and no key goes there any more", !v.take(key(1, .keyDown, w)))

        // The clipboard, only with the right
        its.put("from there")
        live.clipboard(send: false)
        say("the clipboard is off by default", live.session.notice == Problem.notAllowed.text)
        try await host.set([.see, .control, .clipboard], for: device.id)
        await expect("it may be allowed there") { live.session.rights.contains(.clipboard) }
        live.session.notice = nil
        live.clipboard(send: false)
        await expect("a text comes from there") { live.session.notice?.contains("is in the clipboard of this Mac") == true }
        its.put("something else")
        live.clipboard(send: true)
        await expect("and the same text goes there") { its.get() == "from there" }

        // Another device
        await newSecond()
        let other = try await second.pair(try need("the link", try await host.newCode().links.first)), rival = ViewerSession(second, other.id, clipboard: PretendClipboard())
        rival.connect()
        await expect("another device hears that it is busy") { rival.state == .busy }
        say("and this one goes on", live.session.state == .open)
        rival.connect(takeOver: true)
        await expect("it takes over") { rival.state == .open }
        await expect("this one is told") { live.session.state == .ended("Another of your devices took over.") }
        await expect("the sign says the new name") { sign.viewer?.name == "Second" && screens.up.count == 1 }

        // The sign
        let bar = try need("the bar", sign.bars.first?.contentView)
        click(bar, NSPoint(x: bar.bounds.maxX - 45, y: bar.bounds.midY))
        await expect("Disconnect in the sign ends it") { if case .ended = rival.state { true } else { false } }
        await expect("and the sign is gone") { sign.viewer == nil && screens.up.isEmpty }
        await newSecond()
        live.session.connect()
        await expect("connected again") { live.session.state == .open && screens.up.count == 1 }
        screens.works = false
        await expect("a sign that goes away ends it") { if case .ended = live.session.state { true } else { false } }
        screens.works = true

        // More than four at once
        await newSecond()
        let answered = await withTaskGroup(of: Bool.self) { g in
            for _ in 0..<7 { g.addTask { await second.look(other.id) == nil } }
            var n = 0
            for await was in g where was { n += 1 }
            return n
        }
        say("of seven connections at once at most four are heard (\(answered))", (3...4).contains(answered))
        await newSecond()
        await expect("and then again") { await second.look(other.id) == nil }

        try await quit(app, host, hands, live, second)
    }

    /// With a key held there, and somebody connected here.
    private static func quit(_ app: AppDelegate, _ host: RemoteHost, _ hands: Hands, _ live: SessionModel, _ second: Computers) async throws {
        let w = app.window, navigation = app.navigation, own = navigation.host
        own.start()
        own.turn(on: true)
        await expect("this Mac lets others in") { own.status.port != nil }
        own.newCode()
        await expect("it shows a code") { own.status.code != nil }
        let here = try await second.pair(try need("the link", own.status.code?.links.first)), guest = ViewerSession(second, here.id, clipboard: PretendClipboard())
        guest.connect()
        await expect("somebody is connected here") { guest.state == .open && own.status.viewer?.name == "Second" }

        // What it does with this app itself. The events are given to the app, not to macOS
        say("the app looks at every event first", (NSApp as? RemoteApp)?.hands === own.hands)
        let remote = try need("an event", CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
        remote.setIntegerValueField(.eventSourceUserData, value: RemoteHands.mark)
        NSApp.sendEvent(try need("a key of the device", NSEvent(cgEvent: remote)))
        say("its key is dropped, and the window says why", own.notice != nil)
        own.newCode()
        own.turn(on: false)
        own.set(anywhere: true)
        var refused = false
        do { try await own.setMeeting("ws://127.0.0.1:1") } catch { refused = true }
        await rest(0.3)
        say("it can neither turn on Connect from anywhere nor change the meeting point", refused && !own.status.anywhere && own.computers.meeting == nil)
        say("it can neither show a code nor turn anything off", own.status.isOn && own.status.code == nil && own.status.viewer != nil)
        NSApp.sendEvent(key(56, .flagsChanged, w))
        own.newCode()
        if let d = own.status.devices.first(where: { $0.name == "Second" }) { own.set(.clipboard, true, for: d); own.set(.control, false, for: d) }
        await expect("somebody here can allow less") { own.status.devices.first { $0.name == "Second" }?.rights == [.see] }
        say("but no code and nothing more while it is connected", own.status.code == nil && own.notice?.contains("Disconnect first") == true)
        await newSecond()
        live.session.connect()
        await expect("and this Mac is connected there") { live.mayAct }
        hands.forget()
        focus(true, w)
        w.makeFirstResponder(live.view)
        _ = live.view?.take(key(0, .keyDown, w))
        await expect("a key is held there") { hands.did(.key("KeyA", down: true)) && !hands.did(.key("KeyA", down: false)) }
        say("the app never came in front", !NSApp.isActive && !w.isKeyWindow)

        let began = ContinuousClock.now
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            MainActor.assumeIsolated {
                say("quitting waited for the goodbye", navigation.session == nil && live.session.state == .ended("You ended the connection."))
                // What the host said last may still be on its way to the window
                let end = Date(timeIntervalSinceNow: 1)
                while own.status.port != nil || own.status.viewer != nil || !hands.did(.key("KeyA", down: false)), Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
                say("nobody is connected here any more", own.status.port == nil && own.status.viewer == nil)
                say("the key is let go of there", hands.did(.key("KeyA", down: false)))
                say("without the emergency exit after five seconds", ContinuousClock.now - began < .seconds(4))
                finish()
            }
        }
        // Not from here: the main queue could not go on while macOS waits for the answer
        RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
    }
}
#endif
