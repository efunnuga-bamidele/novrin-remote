import Foundation

/// Who is connected now.
public struct ConnectedViewer: Sendable, Equatable {
    public let deviceID, name, kind: String
    public let since: Date
    public init(deviceID: String, name: String, kind: String, since: Date) { (self.deviceID, self.name, self.kind, self.since) = (deviceID, name, kind, since) }
}

/// One viewer at this computer, from `welcome` until the line ends.
actor HostSession {
    static let inputsPerSecond = 500
    nonisolated let deviceID: String
    private let channel: Channel, screen: any ScreenSource, input: any InputSink, clipboard: any ClipboardSink, timing: Timing
    private let streamer: Streamer, side: Int
    private var rights: Set<Right>, screens: [ScreenInfo], locked: Bool, blocked = false, wish: Streamer.Wish?
    /// What the viewer asked for last. The screen may be away for a while and come back.
    private var asked: (id: String?, side: Int, quality: Int, fps: Int)?
    private var over = false, ended: [CheckedContinuation<Void, Never>] = []
    private var keys: Set<String> = [], buttons: Set<MouseButton> = [], place = (x: 0.5, y: 0.5)
    private var second = ContinuousClock.now, inputs = 0
    private let wake: @Sendable (Message, Channel) async -> Void

    init(_ channel: Channel, device: String, rights: Set<Right>, side: Int, screens: [ScreenInfo], screen: any ScreenSource, input: any InputSink, clipboard: any ClipboardSink, timing: Timing, wake: @escaping @Sendable (Message, Channel) async -> Void) {
        (self.channel, deviceID, self.rights, self.side, self.screens, self.screen, self.input, self.clipboard, self.timing, self.wake) = (channel, device, rights, side, screens, screen, input, clipboard, timing, wake)
        locked = screen.isLocked
        streamer = Streamer(screen) { channel.send($0) }
    }

    /// Returns when the connection is over and everything that was held down is released.
    func run(_ welcome: Message) async {
        let changes = screen.changes()
        channel.reading { [rights] in $0.total = nil; $0.clipboard = rights.contains(.clipboard) }
        if !over {
            input.begin()
            channel.send(welcome.adding(["rights": .texts(Self.sorted(rights)), "screens": .list(screens.map(\.json))]).adding(state()))
            await withTaskGroup(of: Void.self) { group in
                group.addTask { while let m = try? await self.channel.nextMessage(), await self.took(m) {} }
                group.addTask { [channel, timing] in await channel.keepAlive(timing) }
                group.addTask { for await c in changes { await self.changed(c) }; while !Task.isCancelled { try? await Task.sleep(for: .seconds(60)) } }
                group.addTask { [timing] in while !Task.isCancelled { try? await Task.sleep(for: .seconds(timing.look)); await self.look() } }
                await group.next()
                over = true
                release()
                channel.cancel()
                group.cancelAll()
            }
            input.end()
        }
        over = true
        _ = await streamer.show(nil)
        ended.forEach { $0.resume() }
        ended = []
        finished = true
    }
    private var finished = false
    /// `input` is there only while the device may control but this computer does not let the app.
    private func state() -> KeyValuePairs<String, Json> {
        blocked = rights.contains(.control) && !input.mayControl
        return blocked ? ["state": locked ? "locked" : "open", "input": false] : ["state": locked ? "locked" : "open"]
    }
    private func look() { if !over, blocked != (rights.contains(.control) && !input.mayControl) { channel.send(Message("state", state())) } }
    func start(with r: Set<Right>) { rights = r }
    /// It never came to `run`.
    func abandon() {
        (over, finished) = (true, true)
        ended.forEach { $0.resume() }
        ended = []
    }
    /// Ends it from this side and waits until it is over.
    func end(_ why: String) async {
        over = true
        release()
        // the reader stops when the other side has gone, or after a second
        await channel.finish(Message("bye", ["why": .text(why)]))
        if !finished { await withCheckedContinuation { ended.append($0) } }
    }
    static func sorted(_ r: Set<Right>) -> [String] { Right.allCases.filter(r.contains).map(\.rawValue) }

    func set(_ new: Set<Right>) async {
        guard new != rights else { return }
        rights = new
        if !new.contains(.control) { release() }
        channel.reading { $0.clipboard = new.contains(.clipboard) }
        channel.send(Message("rights", ["rights": .texts(Self.sorted(new))]))
        look()
        await apply()
    }
    /// The owner sends the clipboard of this computer.
    func send(clipboard text: String) throws {
        let f = Frame.message(Message("clipboard", ["text": .text(text)]))
        guard rights.contains(.clipboard) else { throw Problem.notAllowed }
        guard f.fits else { throw Problem.tooLong }
        channel.send(f)
    }
    private func answerClipboard() {
        do { try send(clipboard: clipboard.get() ?? "") } catch { channel.send(Message("error", ["code": .text(Refusal.trouble.rawValue), "message": "The text in the clipboard of this computer is too long to send."])) }
    }
    private func changed(_ c: ScreenChange) async {
        switch c {
        case .screens(let new):
            guard new != screens else { return }
            screens = new
            channel.send(Message("screens", ["screens": .list(new.map(\.json))]))
            choose()
        case .locked(let now):
            guard now != locked else { return }
            locked = now
            if now { release() }
            channel.send(Message("state", state()))
        case .stopped(byOwner: true):
            // not from in here: `end` waits for this to be over
            Task { await self.end("disconnected") }
            return
        case .stopped(byOwner: false):
            if wish != nil, !(await streamer.restart()) { sayWhyNot() }
            return
        }
        await apply()
    }
    private func choose() {
        guard let a = asked, let i = screens.firstIndex(where: { $0.id == a.id }) ?? screens.firstIndex(where: \.main) ?? screens.indices.first else { return wish = nil }
        wish = Streamer.Wish(screen: screens[i], index: i, side: a.side, quality: a.quality, fps: a.fps)
    }
    private func sayWhyNot() { channel.send((screen.mayCapture ? Refusal.trouble : .noScreen).message) }
    private func apply() async {
        guard let wish, rights.contains(.see), !locked, !over else { _ = await streamer.show(nil); return }
        var fine = screen.mayCapture
        if fine { fine = await streamer.show(wish) }
        if !fine { sayWhyNot() }
    }

    /// False when the viewer says goodbye.
    private func took(_ m: Message) async -> Bool {
        if over { return false }
        switch m.t {
        case "bye": return false
        case "view":
            func number(_ n: String, _ usual: Int, _ r: ClosedRange<Int>) -> Int { min(max(m[n]?.int ?? usual, r.lowerBound), r.upperBound) }
            asked = (m["screen"]?.text, min(side, number("max_side", side, 160...8192)), number("quality", 60, 10...95), number("fps", 15, 1...30))
            choose()
            await apply()
        case "pause":
            (asked, wish) = (nil, nil)
            await apply()
        case "seen": if let n = m["number"]?.int { await streamer.seen(UInt32(clamping: n)) }
        case "clipboard": if rights.contains(.clipboard), let t = m["text"]?.text { clipboard.put(t) }
        case "get_clipboard": if rights.contains(.clipboard) { answerClipboard() }
        case "wake", "remember": await wake(m, channel)
        case _ where RemoteInput.kinds.contains(m.t): take(m)
        default: break
        }
        return true
    }

    private func take(_ m: Message) {
        if seconds(since: second) >= 1 { second = .now; inputs = 0 }
        inputs += 1
        guard rights.contains(.control), let i = RemoteInput(m) else { return }
        // letting go of what is held always counts, or it would stay down
        var lettingGo = false
        switch i {
        case .key(let k, down: false): guard keys.contains(k) else { return }; lettingGo = true
        case .button(let b, down: false, _, _, _): guard buttons.contains(b) else { return }; lettingGo = true
        default: break
        }
        guard lettingGo || (inputs <= Self.inputsPerSecond && !locked && input.sinceLocalInput >= timing.localWins) else { return }
        switch i {
        case .key(let k, let down): if down { guard keys.count < 32 || keys.contains(k) else { return }; keys.insert(k) } else { keys.remove(k) }
        case .button(let b, let down, let x, let y, _): if down { buttons.insert(b) } else { buttons.remove(b) }; place = (x, y)
        case .move(let x, let y): place = (x, y)
        default: break
        }
        input.send(i, screen: chosen)
    }
    private var chosen: String { wish?.screen.id ?? screens.first(where: \.main)?.id ?? screens.first?.id ?? "" }
    private func release() {
        for b in buttons { input.send(.button(b, down: false, x: place.x, y: place.y), screen: chosen) }
        for k in keys { input.send(.key(k, down: false), screen: chosen) }
        buttons = []
        keys = []
    }
}
