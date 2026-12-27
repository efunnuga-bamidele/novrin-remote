import CoreGraphics
import Foundation
import Observation
import os

/// Which picture the viewer wants.
public struct ViewWish: Sendable, Equatable {
    /// Nil is the main screen.
    public var screen: String?
    /// `side`: the longest one, in pixels. `quality`: 10 to 95. `fps`: 1 to 30.
    public var side, quality, fps: Int
    public init(screen: String? = nil, side: Int = 2560, quality: Int = 60, fps: Int = 15) { (self.screen, self.side, self.quality, self.fps) = (screen, side, quality, fps) }
    /// For the real size: no screen is made smaller for it.
    public static let wholeSide = Canvas.mostSide
    var message: Message { Message("view", (screen.map { [("screen", .text($0))] } ?? []) + [("max_side", .int(side)), ("quality", .int(quality)), ("fps", .int(fps))]) }
}

/// Sees and controls one paired computer. Call `connect`, and `close` when the window goes.
@MainActor @Observable public final class ViewerSession {
    public enum State: Sendable, Equatable {
        case connecting, open
        /// The line broke; it tries again for a minute. The last picture stays.
        case again
        /// Another device is connected. Ask the user, then `connect(takeOver: true)`.
        case busy
        /// Over, and why, in words.
        case ended(String)
    }
    /// What belongs to one connection.
    @MainActor private final class Line {
        let channel: Channel, canvas = Canvas()
        var newest: CGImage?, numbers: [UInt32] = [], showing = false, lost = false, mending = false
        init(_ c: Channel) { channel = c }
    }

    public let id: UUID
    public private(set) var state = State.connecting
    public private(set) var screens: [ScreenInfo] = []
    public private(set) var rights: Set<Right> = []
    public private(set) var locked = false
    /// False: that computer does not let the app use its mouse and keyboard.
    public private(set) var inputAllowed = true
    public private(set) var picture: CGImage?
    public private(set) var view: ViewWish
    public private(set) var paused = false
    /// Why there are no pictures, until one comes.
    public private(set) var noPictures: Problem?
    /// Something the user should read once. The window sets it back to nil.
    public var notice: String?
    /// Puts a picture on the screen and returns when it is there. Without it a picture counts as shown when `picture` is set.
    @ObservationIgnored public var present: ((CGImage) async -> Void)?

    private let computers: Computers, clipboard: any ClipboardSink, timing: Timing
    /// When the meeting point was called last.
    private let called = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)
    @ObservationIgnored private var line: Line?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var keys: Set<String> = []
    @ObservationIgnored private var buttons: Set<MouseButton> = []
    @ObservationIgnored private var place = (x: 0.5, y: 0.5)
    @ObservationIgnored private var move: RemoteInput?
    @ObservationIgnored private var moving = false

    public init(_ computers: Computers, _ id: UUID, clipboard: any ClipboardSink, view: ViewWish = ViewWish()) { (self.computers, self.id, self.clipboard, self.view, timing) = (computers, id, clipboard, view, computers.timing) }

    public var name: String { computers[id]?.name ?? "The computer" }
    /// The screen that is shown: the chosen one, or the main one when that is away.
    public var screen: ScreenInfo? { screens.first { $0.id == view.screen } ?? screens.first(where: \.main) ?? screens.first }
    public var mayControl: Bool { state == .open && rights.contains(.control) && !locked && inputAllowed }
    /// What to say next to the picture while something is missing.
    public var hint: String? {
        guard state == .open else { return nil }
        if locked { return "\(name) is locked. Unlock it there." }
        if !rights.contains(.see) { return "\(name) does not let this Mac see its screen." }
        if let noPictures { return noPictures.text }
        return rights.contains(.control) && !inputAllowed ? "This computer does not allow control yet. Allow it there in the settings." : nil
    }

    // MARK: the line

    public func connect(takeOver: Bool = false) {
        task?.cancel()
        line?.channel.cancel()
        lineGone()
        turn += 1
        state = .connecting
        task = Task { [turn] in await run(turn, takeOver) }
    }
    /// Says goodbye. Wait for it before the app quits.
    public func close() async {
        releaseAll()
        let old = line
        lineGone()
        turn += 1
        if case .ended = state {} else { state = .ended("You ended the connection.") }
        if let old { await old.channel.finish(Message("bye", ["why": "disconnected"])) } else { task?.cancel() }
    }
    /// The other side releases what was held by itself.
    private func lineGone() { line = nil; keys = []; buttons = []; move = nil }

    private func run(_ mine: Int, _ takeOver: Bool) async {
        var take = takeOver, broke: ContinuousClock.Instant?
        while mine == turn {
            do {
                let left = broke.map { timing.reconnect - seconds(since: $0) } ?? timing.connect
                let more: KeyValuePairs<String, Json> = take ? ["codecs": ["jpeg"], "max_side": .int(Canvas.mostSide), "take_over": true] : ["codecs": ["jpeg"], "max_side": .int(Canvas.mostSide)]
                let callIn = broke == nil ? 0 : called.withLock { $0 }.map { timing.callAgain - seconds(since: $0) } ?? 0
                let (channel, welcome) = try await computers.greet(id, more, timeout: min(timing.connect, max(left, 0.1)), within: broke == nil ? .infinity : max(left, 0.1), callIn: callIn, reader: FrameReader(pictures: true, clipboard: true)) { [called] in called.withLock { $0 = .now } }
                guard mine == turn else { return channel.cancel() }
                (take, broke) = (false, nil)
                let l = Line(channel)
                line = l
                rights = Self.rights(welcome)
                screens = Self.screens(welcome)
                setState(welcome)
                noPictures = nil
                state = .open
                if !paused { channel.send(view.message) }
                let why = try await live(l)
                guard mine == turn else { return }
                lineGone()
                return state = .ended(goodbye(why))
            } catch {
                guard mine == turn else { return }
                let p = error as? Problem ?? (error is FrameError ? .badAnswer : .notReached)
                if line != nil { broke = .now }
                lineGone()
                if p == .busy { return state = .busy }
                guard [.notReached, .meetingAway].contains(p), let broke else { return state = .ended(p.text) }
                guard seconds(since: broke) + timing.again < timing.reconnect else { return state = .ended("The line to \(name) broke and did not come back. Is it still on, and in reach?") }
                state = .again
                try? await Task.sleep(for: .seconds(timing.again))
            }
        }
    }
    private func goodbye(_ why: String) -> String {
        switch why {
        case "off": return "\(name) does not let your devices see it any more. It was turned off there."
        case "taken_over": return "Another of your devices took over."
        case "removed": computers.note(Problem.tokenRefused, for: id); return Problem.tokenRefused.text
        default: return "The connection was ended at \(name)."
        }
    }
    /// Until the other side says goodbye (then why), or the line breaks.
    private func live(_ l: Line) async throws -> String {
        try await withThrowingTaskGroup(of: String.self) { [timing] g in
            defer { l.channel.cancel(); g.cancelAll() }
            g.addTask { try await self.read(l) }
            g.addTask { await l.channel.keepAlive(timing); throw Problem.notReached }
            return try await g.next()!
        }
    }
    private nonisolated func read(_ l: Line) async throws -> String {
        while true {
            switch try await l.channel.next() {
            case .message(let m): if m.t == "bye" { return m["why"]?.text ?? "" } else { await took(m, l) }
            case .picture(let h, let jpeg):
                switch await l.canvas.take(h, jpeg) {
                case .more: break
                case .shown(let i): await show(i, h.number, l)
                case .lost: if h.last { l.channel.send(Self.seen(h.number)) }; await mend(l)
                }
            }
        }
    }
    private nonisolated static func seen(_ n: UInt32) -> Message { Message("seen", ["number": .int(Int(n))]) }
    private static func rights(_ m: Message) -> Set<Right> { Set((m["rights"]?.list ?? []).compactMap { $0.text.flatMap(Right.init) }) }
    private static func screens(_ m: Message) -> [ScreenInfo] { (m["screens"]?.list ?? []).compactMap(ScreenInfo.init) }
    private func setState(_ m: Message) { (locked, inputAllowed) = (m["state"]?.text == "locked", m["input"]?.bool ?? true) }

    private func took(_ m: Message, _ l: Line) {
        guard l === line else { return }
        switch m.t {
        case "screens": screens = Self.screens(m)
        case "rights": rights = Self.rights(m)
        case "state": setState(m)
        case "clipboard":
            guard rights.contains(.clipboard), let t = m["text"]?.text else { return }
            if t.isEmpty { notice = "There is no text in the clipboard of \(name)." } else { clipboard.put(t) }
        case "error":
            let p = Problem(code: m["code"]?.text ?? "", words: m["message"]?.text)
            if p == .noScreenPermission { noPictures = p } else { notice = p.text }
        default: break
        }
    }

    // MARK: pictures

    /// Always the newest; one that was overtaken is answered together with it.
    private func show(_ i: CGImage, _ n: UInt32, _ l: Line) {
        guard l === line else { return }
        (l.newest, l.lost, noPictures) = (i, false, nil)
        l.numbers.append(n)
        guard !l.showing else { return }
        l.showing = true
        Task {
            while l === line, let i = l.newest {
                let numbers = l.numbers
                (l.newest, l.numbers) = (nil, [])
                picture = i
                await present?(i)
                numbers.forEach { l.channel.send(Self.seen($0)) }
            }
            l.showing = false
        }
    }
    /// Asks for a whole picture until one comes, at most once a second.
    private func mend(_ l: Line) {
        l.lost = true
        guard !l.mending else { return }
        l.mending = true
        Task {
            while l === line, l.lost, !paused, !locked, noPictures == nil {
                l.channel.send(view.message)
                try? await Task.sleep(for: .seconds(timing.mend))
            }
            l.mending = false
        }
    }
    public func show(_ wish: ViewWish) { view = wish; if !paused { line?.channel.send(wish.message) } }
    /// No pictures while nobody looks, such as in a hidden window.
    public func pause() { releaseAll(); paused = true; line?.channel.send(Message("pause")) }
    public func resume() { paused = false; line?.channel.send(view.message) }

    // MARK: hands

    public func send(_ i: RemoteInput) {
        guard let line else { return }
        // letting go is passed on whatever else is the case
        switch i {
        case .key(let k, down: false): keys.remove(k)
        case .button(let b, down: false, let x, let y, _): buttons.remove(b); place = (x, y)
        case _ where !mayControl: return
        case .key(let k, _): keys.insert(k)
        case .button(let b, _, let x, let y, _): buttons.insert(b); place = (x, y)
        case .move(let x, let y):
            (move, place) = (i, (x, y))
            guard !moving else { return }
            moving = true
            passMove()
            Task {
                repeat { try? await Task.sleep(for: .seconds(timing.moves)) } while passMove()
                moving = false
            }
            return
        default: break
        }
        passMove()
        guard case .text(let s) = i else { return line.channel.send(i.message) }
        var rest = s.unicodeScalars[...]
        while !rest.isEmpty {
            line.channel.send(RemoteInput.text(String(rest.prefix(RemoteInput.longestText))).message)
            rest = rest.dropFirst(RemoteInput.longestText)
        }
    }
    @discardableResult private func passMove() -> Bool {
        guard let move, let line else { return false }
        self.move = nil
        line.channel.send(move.message)
        return true
    }
    /// When the window loses the focus, or its keys go elsewhere.
    public func releaseAll() {
        for b in buttons { send(.button(b, down: false, x: place.x, y: place.y)) }
        for k in keys { send(.key(k, down: false)) }
    }

    /// Only when the user pressed "Send clipboard".
    public func sendClipboard() throws {
        guard let line, rights.contains(.clipboard) else { throw Problem.notAllowed }
        guard let t = clipboard.get(), !t.isEmpty else { return notice = "There is no text in the clipboard of this Mac." }
        let f = Frame.message(Message("clipboard", ["text": .text(t)]))
        guard f.fits else { throw Problem.tooLong }
        line.channel.send(f)
    }
    /// Only when the user pressed "Get clipboard". The answer goes to the clipboard of this Mac.
    public func getClipboard() throws {
        guard let line, rights.contains(.clipboard) else { throw Problem.notAllowed }
        line.channel.send(Message("get_clipboard"))
    }

    #if DEBUG
    /// For examples: no line, only what a window would see.
    public func pretend(_ state: State, screens: [ScreenInfo] = [], rights: Set<Right> = Set(Right.allCases), locked: Bool = false, noPictures: Problem? = nil, notice: String? = nil) {
        (self.state, self.screens, self.rights, self.locked, self.noPictures, self.notice) = (state, screens, rights, locked, noPictures, notice)
    }
    #endif
}
