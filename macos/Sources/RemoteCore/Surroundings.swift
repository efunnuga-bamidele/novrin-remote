import Foundation

/// What a device may do. The host decides, whatever a viewer asks for.
public enum Right: String, Codable, Sendable, CaseIterable { case see, control, clipboard }

public struct ScreenInfo: Sendable, Equatable, Identifiable {
    public let id, name: String
    /// In pixels.
    public let width, height: Int
    public let main: Bool
    public init(id: String, name: String, width: Int, height: Int, main: Bool) { (self.id, self.name, self.width, self.height, self.main) = (id, name, width, height, main) }
    var json: Json { .object(["id": .text(id), "name": .text(name), "width": .int(width), "height": .int(height), "main": .bool(main)]) }
    init?(_ j: Json) {
        guard let id = j["id"]?.text, let w = j["width"]?.int, let h = j["height"]?.int, w > 0, h > 0 else { return nil }
        self.init(id: id, name: cleaned(j["name"]?.text ?? "", or: id), width: w, height: h, main: j["main"]?.bool ?? false)
    }
}

public struct PixelRect: Sendable, Equatable {
    public var x, y, w, h: Int
    public init(x: Int, y: Int, w: Int, h: Int) { (self.x, self.y, self.w, self.h) = (x, y, w, h) }
    var area: Int { w * h }
    func union(_ o: PixelRect) -> PixelRect {
        let l = min(x, o.x), t = min(y, o.y)
        return PixelRect(x: l, y: t, w: max(x + w, o.x + o.w) - l, h: max(y + h, o.y + o.h) - t)
    }
}

/// One picture of a screen, as the source made it.
public protocol Shot: Sendable {
    var width: Int { get }
    var height: Int { get }
    /// Where this one differs from an earlier one of the same size.
    func changes(since earlier: any Shot) -> [PixelRect]
    func jpeg(_ part: PixelRect, quality: Int) -> Data?
}

public struct CaptureSetup: Sendable, Equatable {
    public let screen: String
    public let width, height, fps: Int
}

/// `stopped`: the pictures ended without `stop`; by the owner, in the menu of the system, or because something went wrong.
public enum ScreenChange: Sendable, Equatable { case screens([ScreenInfo]), locked(Bool), stopped(byOwner: Bool) }

/// Where pictures come from.
public protocol ScreenSource: Sendable {
    /// Only looks. Never leads to a question of the system.
    var mayCapture: Bool { get }
    var isLocked: Bool { get }
    func screens() async -> [ScreenInfo]
    func changes() -> AsyncStream<ScreenChange>
    /// Starts, or goes on in another way. The pointer is part of the picture.
    func start(_ setup: CaptureSetup, deliver: @escaping @Sendable (any Shot) -> Void) async throws
    /// Also ends a start that is still on its way: nothing may run after it, however late that start comes through.
    func stop() async
}

/// Where the viewer's hands arrive. Calls come one after another.
public protocol InputSink: Sendable {
    /// A device with the right to control is connected, or gone again.
    func begin()
    func end()
    func send(_ input: RemoteInput, screen: String)
    /// Seconds since somebody at this computer used its mouse or keyboard.
    var sinceLocalInput: Double { get }
    /// Whether this computer lets the app move the mouse and type. Only looks, never asks.
    var mayControl: Bool { get }
}

public protocol ClipboardSink: Sendable {
    func put(_ text: String)
    /// Nil when there is no text.
    func get() -> String?
}

/// Shows on this computer who is connected. Without it there is no connection: a session starts only after `show` said true.
public protocol Indicator: Sendable {
    func show(_ viewer: ConnectedViewer) async -> Bool
    func hide() async
}

public enum MouseButton: String, Sendable, CaseIterable { case left, right, middle }

/// What a viewer does. Positions are fractions of the chosen screen.
public enum RemoteInput: Sendable, Equatable {
    case move(x: Double, y: Double)
    case button(MouseButton, down: Bool, x: Double, y: Double, clicks: Int = 1)
    /// In lines; positive as on a wheel turned up or left.
    case scroll(dx: Double, dy: Double)
    /// A W3C `KeyboardEvent.code` name.
    case key(String, down: Bool)
    case text(String)
    case lock, sleep

    static let longestText = 1000

    var message: Message {
        switch self {
        case .move(let x, let y): Message("move", ["x": .number(x), "y": .number(y)])
        case .button(let b, let down, let x, let y, let clicks): Message("button", ["button": .text(b.rawValue), "down": .bool(down), "x": .number(x), "y": .number(y), "clicks": .int(clicks)])
        case .scroll(let dx, let dy): Message("scroll", ["dx": .number(dx), "dy": .number(dy)])
        case .key(let k, let down): Message("key", ["key": .text(k), "down": .bool(down)])
        case .text(let s): Message("text", ["text": .text(s)])
        case .lock: Message("action", ["action": "lock"])
        case .sleep: Message("action", ["action": "sleep"])
        }
    }
    static let kinds: Set<String> = ["move", "button", "scroll", "key", "text", "action"]
    /// Nil when it is not a sound one. Positions outside the screen come to its edge.
    init?(_ m: Message) {
        func place(_ n: String) -> Double? { m[n]?.number.map { min(max($0, 0), 1) } }
        func lines(_ n: String) -> Double { min(max(m[n]?.number ?? 0, -100), 100) }
        switch m.t {
        case "move":
            guard let x = place("x"), let y = place("y") else { return nil }
            self = .move(x: x, y: y)
        case "button":
            guard let b = m["button"]?.text.flatMap(MouseButton.init), let down = m["down"]?.bool, let x = place("x"), let y = place("y") else { return nil }
            self = .button(b, down: down, x: x, y: y, clicks: min(max(m["clicks"]?.int ?? 1, 1), 3))
        case "scroll": self = .scroll(dx: lines("dx"), dy: lines("dy"))
        case "key":
            guard let k = m["key"]?.text, (1...30).contains(k.utf8.count), let down = m["down"]?.bool else { return nil }
            self = .key(k, down: down)
        case "text":
            guard let s = m["text"]?.text, !s.isEmpty, s.unicodeScalars.count <= Self.longestText else { return nil }
            self = .text(s)
        case "action":
            switch m["action"]?.text { case "lock": self = .lock; case "sleep": self = .sleep; default: return nil }
        default: return nil
        }
    }
}
