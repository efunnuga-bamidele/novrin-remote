import Foundation

/// A JSON value as it came. Fields are read one by one, so unknown ones, or known ones of another kind, do no harm.
public enum Json: Sendable, Equatable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByFloatLiteral, ExpressibleByBooleanLiteral, ExpressibleByArrayLiteral {
    case text(String), number(Double), bool(Bool), list([Json]), object([String: Json]), null
    public init(stringLiteral v: String) { self = .text(v) }
    public init(integerLiteral v: Int) { self = .number(Double(v)) }
    public init(floatLiteral v: Double) { self = .number(v) }
    public init(booleanLiteral v: Bool) { self = .bool(v) }
    public init(arrayLiteral v: Json...) { self = .list(v) }
    static func int(_ v: Int) -> Json { .number(Double(v)) }
    static func texts(_ v: [String]) -> Json { .list(v.map(Json.text)) }

    init(_ any: Any) {
        switch any {
        case let v as String: self = .text(v)
        case let v as NSNumber: self = CFGetTypeID(v) == CFBooleanGetTypeID() ? .bool(v.boolValue) : .number(v.doubleValue)
        case let v as [Any]: self = .list(v.map(Json.init))
        case let v as [String: Any]: self = .object(v.mapValues(Json.init))
        default: self = .null
        }
    }
    public var text: String? { if case .text(let v) = self { v } else { nil } }
    public var bool: Bool? { if case .bool(let v) = self { v } else { nil } }
    public var number: Double? { if case .number(let v) = self, v.isFinite { v } else { nil } }
    public var int: Int? { number.flatMap { Int(exactly: $0.rounded()) } }
    public var list: [Json]? { if case .list(let v) = self { v } else { nil } }
    public subscript(key: String) -> Json? { if case .object(let v) = self { v[key] } else { nil } }

    func write(to out: inout String) {
        switch self {
        case .null: out += "null"
        case .bool(let v): out += v ? "true" : "false"
        case .number(let v): out += !v.isFinite ? "0" : Int(exactly: v).map(String.init) ?? "\(v)"
        case .list(let v):
            out += "["
            for (i, x) in v.enumerated() { if i > 0 { out += "," }; x.write(to: &out) }
            out += "]"
        case .object(let v):
            out += "{"
            for (i, x) in v.sorted(by: { $0.key < $1.key }).enumerated() { if i > 0 { out += "," }; Json.text(x.key).write(to: &out); out += ":"; x.value.write(to: &out) }
            out += "}"
        case .text(let v):
            out += "\""
            for u in v.unicodeScalars {
                switch u {
                case "\"": out += "\\\""
                case "\\": out += "\\\\"
                case _ where u.value < 32: out += String(format: "\\u%04x", u.value)
                default: out.unicodeScalars.append(u)
                }
            }
            out += "\""
        }
    }
}

/// One JSON message: its `t` and its fields, written in the order given.
public struct Message: Sendable, Equatable {
    public let t: String
    private let names: [String]
    private let fields: [String: Json]
    public init(_ t: String, _ fields: KeyValuePairs<String, Json> = [:]) { self.init(t, fields.map { ($0.key, $0.value) }) }
    init(_ t: String, _ fields: [(String, Json)]) {
        self.t = t
        names = fields.map(\.0)
        self.fields = Dictionary(fields, uniquingKeysWith: { $1 })
    }
    init(json: Data) throws(FrameError) {
        guard String(data: json, encoding: .utf8) != nil, let all = try? JSONSerialization.jsonObject(with: json) as? [String: Any], let t = all["t"] as? String else { throw .brokenJSON }
        self.init(t, all.filter { $0.key != "t" }.sorted { $0.key < $1.key }.map { ($0.key, Json($0.value)) })
    }
    public subscript(name: String) -> Json? { fields[name] }
    func adding(_ more: KeyValuePairs<String, Json>) -> Message { Message(t, names.map { ($0, fields[$0]!) } + more.map { ($0.key, $0.value) }) }
    var json: Data {
        var out = "{\"t\":"
        Json.text(t).write(to: &out)
        for n in names { out += ","; Json.text(n).write(to: &out); out += ":"; fields[n]!.write(to: &out) }
        return Data((out + "}").utf8)
    }
    static func ping(_ n: Int) -> Message { Message("ping", ["n": .int(n)]) }
}

public enum FrameError: Error, Equatable { case wrongType, tooLong, brokenJSON, brokenPicture }

/// The 24 bytes before each JPEG.
public struct PictureHeader: Sendable, Equatable {
    public var number: UInt32, screen: UInt8, whole: Bool, last: Bool
    public var width, height, x, y, w, h: UInt16
    public var ms: UInt32
    static let size = 24

    var bytes: Data {
        var d = Data(capacity: Self.size)
        func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.bigEndian) { d.append(contentsOf: $0) } }
        put(number); put(screen); put(UInt8((whole ? 1 : 0) | (last ? 2 : 0))); put(UInt16(0))
        put(width); put(height); put(x); put(y); put(w); put(h); put(ms)
        return d
    }
    /// Only a part that lies inside its picture is one.
    init(_ content: Data) throws(FrameError) {
        guard content.count > Self.size else { throw .brokenPicture }
        let b = [UInt8](content.prefix(Self.size))
        func get<T: FixedWidthInteger>(_ at: Int) -> T { b[at..<at + T.bitWidth / 8].reduce(0) { $0 << 8 | T($1) } }
        self.init(number: get(0), screen: b[4], whole: b[5] & 1 != 0, last: b[5] & 2 != 0, width: get(8), height: get(10), x: get(12), y: get(14), w: get(16), h: get(18), ms: get(20))
        guard w > 0, h > 0, Int(x) + Int(w) <= Int(width), Int(y) + Int(h) <= Int(height), !whole || (w == width && h == height) else { throw .brokenPicture }
    }
    init(number: UInt32, screen: UInt8, whole: Bool, last: Bool, width: UInt16, height: UInt16, x: UInt16, y: UInt16, w: UInt16, h: UInt16, ms: UInt32) {
        (self.number, self.screen, self.whole, self.last, self.width, self.height) = (number, screen, whole, last, width, height)
        (self.x, self.y, self.w, self.h, self.ms) = (x, y, w, h, ms)
    }
}

public enum Frame: Sendable, Equatable {
    case message(Message)
    case picture(PictureHeader, jpeg: Data)

    static let messageLimit = 64 * 1024, clipboardLimit = 1024 * 1024, pictureLimit = 16 * 1024 * 1024

    var bytes: Data {
        switch self {
        case .message(let m): Self.wrap(1, [m.json])
        case .picture(let h, let jpeg): Self.wrap(2, [h.bytes, jpeg])
        }
    }
    private static func wrap(_ type: UInt8, _ parts: [Data]) -> Data {
        let count = parts.reduce(0) { $0 + $1.count }
        var d = Data(capacity: 5 + count)
        d.append(type)
        withUnsafeBytes(of: UInt32(count).bigEndian) { d.append(contentsOf: $0) }
        parts.forEach { d.append($0) }
        return d
    }
    /// Whether the other side would take it.
    var fits: Bool {
        switch self {
        case .message(let m): m.json.count <= (m.t == "clipboard" ? Self.clipboardLimit : Self.messageLimit)
        case .picture(_, let jpeg): jpeg.count + PictureHeader.size <= Self.pictureLimit
        }
    }
}

/// Cuts what comes in into frames. A length is judged as soon as it is known, before anything of that size is kept.
struct FrameReader {
    /// Pictures go only from host to viewer.
    var pictures = false
    /// Long messages are taken only where a clipboard may come.
    var clipboard = false
    /// Before `welcome`: how much may come in all.
    var total: Int?
    private var kept = Data(), at = 0, came = 0

    init(pictures: Bool = false, clipboard: Bool = false, total: Int? = nil) { (self.pictures, self.clipboard, self.total) = (pictures, clipboard, total) }

    mutating func feed(_ d: Data) throws(FrameError) {
        came += d.count
        if let total, came > total { throw .tooLong }
        if at > 0 { kept = Data(kept.dropFirst(at)); at = 0 }
        kept.append(d)
    }
    mutating func next() throws(FrameError) -> Frame? {
        guard at < kept.count else { return nil }
        let type = kept[at]
        guard type == 1 || (type == 2 && pictures) else { throw .wrongType }
        guard kept.count >= at + 5 else { return nil }
        let length = kept[at + 1..<at + 5].reduce(0) { $0 << 8 | Int($1) }
        guard length <= (type == 2 ? Frame.pictureLimit : clipboard ? Frame.clipboardLimit : Frame.messageLimit), total.map({ length + 5 <= $0 }) ?? true else { throw .tooLong }
        guard kept.count >= at + 5 + length else { return nil }
        let content = Data(kept[at + 5..<at + 5 + length])
        at += 5 + length
        if type == 2 { return .picture(try PictureHeader(content), jpeg: Data(content.dropFirst(PictureHeader.size))) }
        let m = try Message(json: content)
        guard length <= Frame.messageLimit || m.t == "clipboard" else { throw .tooLong }
        return .message(m)
    }
}
