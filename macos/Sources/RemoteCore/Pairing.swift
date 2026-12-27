import CryptoKit
import Foundation

func hex(_ bytes: some Sequence<UInt8>) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
func sha256(_ d: Data) -> String { hex(SHA256.hash(data: d)) }
/// Takes the same time wherever the first difference is.
func same(_ a: String, _ b: String) -> Bool { a.utf8.count == b.utf8.count && zip(a.utf8, b.utf8).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0 }

public enum PairingCode {
    /// The long one also names a room at the meeting point, which could guess a short one.
    static let short = 10, long = 16
    static let letters = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    /// The 10 or 16 characters in capitals; case, spaces and dashes do not matter, and O, I and L are read as digits.
    public static func normalise(_ typed: String) -> String? {
        var code = ""
        for c in typed {
            if c.isWhitespace || "-\u{2010}\u{2011}\u{2012}\u{2013}\u{2014}\u{2212}".contains(c) { continue }
            guard c.isASCII else { return nil }
            switch c.uppercased() { case "O": code += "0"; case "I", "L": code += "1"; case let u: code += u }
        }
        return [short, long].contains(code.count) && code.allSatisfy(letters.contains) ? code : nil
    }
    static func make(_ length: Int = short) -> String { String((0..<length).map { _ in letters.randomElement()! }) }
    /// Whether it is enough from any place, without an address.
    public static func worksAlone(_ code: String) -> Bool { code.count == long }
    /// `ABCDE-FGHJK` or `ABCD-EFGH-JKMN-PQRS`
    public static func shown(_ code: String) -> String {
        let n = worksAlone(code) ? 4 : 5
        return stride(from: 0, to: code.count, by: n).map { String(code.dropFirst($0).prefix(n)) }.joined(separator: "-")
    }
}

public enum Proof {
    public static func viewer(code: String, fingerprint: String, name: String) -> String { make(code, "novrin-remote-pair-v1|\(fingerprint)|\(name)") }
    public static func host(code: String, fingerprint: String, token: String) -> String { make(code, "novrin-remote-host-v1|\(fingerprint)|\(token)") }
    private static func make(_ code: String, _ message: String) -> String { hex(HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: SymmetricKey(data: Data(code.utf8)))) }
}

enum Token {
    static func make() -> String { text(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }) }
    /// base64url without padding
    static func text(_ d: Data) -> String { d.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "") }
    static func isSound(_ t: String) -> Bool { (16...200).contains(t.utf8.count) && t.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } }
}

/// A name from another device: no control or direction characters, no more than 60 characters.
func cleaned(_ name: String, or other: String) -> String {
    let bad: [ClosedRange<UInt32>] = [0...0x1f, 0x7f...0x9f, 0x200e...0x200f, 0x2028...0x202e, 0x2066...0x2069]
    let s = String(String.UnicodeScalarView(name.unicodeScalars.map { u in bad.contains { $0.contains(u.value) } ? " " : u })).trimmingCharacters(in: .whitespaces)
    return s.isEmpty ? other : String(s.prefix(60))
}

/// Where a computer is: an address or a name, and a port.
public struct Address: Codable, Hashable, Sendable {
    public static let usualPort = 8687
    public let host: String
    public let port: Int
    public init?(host: String, port: Int = usualPort) {
        let host = host.lowercased()
        guard (1...65535).contains(port), Self.isSound(host) else { return nil }
        self.host = host
        self.port = port
    }
    /// A file may hold anything; only a sound address comes out of it.
    public init(from d: any Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        guard let a = Self(host: try c.decode(String.self, forKey: .host), port: try c.decode(Int.self, forKey: .port)) else { throw Problem.badAddress }
        self = a
    }
    /// What people type: `10.66.0.2`, `computer.local:8687`, `[fd00::1]:8687`, `fd00::1`.
    public init?(typed: String) {
        var t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        var port = String(Self.usualPort)
        if t.hasPrefix("[") {
            guard let end = t.firstIndex(of: "]") else { return nil }
            let rest = t[t.index(after: end)...]
            guard rest.isEmpty || rest.hasPrefix(":") else { return nil }
            if !rest.isEmpty { port = String(rest.dropFirst()) }
            t = String(t[t.index(after: t.startIndex)..<end])
            guard t.contains(":") else { return nil }
        } else if t.filter({ $0 == ":" }).count == 1, let colon = t.firstIndex(of: ":") {
            port = String(t[t.index(after: colon)...])
            t = String(t[..<colon])
        }
        guard let p = Self.number(port) else { return nil }
        self.init(host: t, port: p)
    }
    static func number(_ s: String) -> Int? { s.count <= 5 && !s.isEmpty && s.allSatisfy({ $0.isASCII && $0.isNumber }) ? Int(s) : nil }

    private static func isSound(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 253 else { return false }
        if host.contains(":") {
            let parts = host.split(separator: "%", omittingEmptySubsequences: false)
            var a = in6_addr()
            guard parts.count <= 2, inet_pton(AF_INET6, String(parts[0]), &a) == 1 else { return false }
            return parts.count == 1 || (!parts[1].isEmpty && parts[1].allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) })
        }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.allSatisfy({ !$0.isEmpty && $0.count <= 63 && !$0.hasPrefix("-") && !$0.hasSuffix("-") && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }) else { return false }
        // "2130706433" and "0x7f.1" are addresses in disguise
        guard labels.last!.first!.isNumber else { return true }
        var a = in_addr()
        return inet_pton(AF_INET, host, &a) == 1
    }
    public var label: String { (host.contains(":") ? "[\(host)]" : host) + (port == Self.usualPort ? "" : ":\(port)") }
}

/// For a computer without an address at home.
extension Address? { public var label: String { self?.label ?? "From anywhere" } }

/// `novrinremote://pair?h=…&p=…&f=…&c=…`
public struct PairLink: Equatable, Sendable {
    public let address: Address
    public let fingerprint, code: String
    init(address: Address, fingerprint: String, code: String) { (self.address, self.fingerprint, self.code) = (address, fingerprint, code) }
    public init?(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 600, let u = URLComponents(string: text), u.scheme?.lowercased() == "novrinremote", u.host?.lowercased() == "pair",
              u.path.isEmpty || u.path == "/", u.user == nil, u.password == nil, u.port == nil, u.fragment == nil else { return nil }
        var found: [String: String] = [:]
        for q in u.queryItems ?? [] where ["h", "p", "f", "c"].contains(q.name) {
            guard found[q.name] == nil else { return nil }
            found[q.name] = q.value ?? ""
        }
        guard let h = found["h"], let p = found["p"].flatMap(Address.number), let a = Address(host: h, port: p),
              let f = found["f"]?.lowercased(), f.utf8.count == 64, f.allSatisfy({ "0123456789abcdef".contains($0) }), let c = found["c"].flatMap(PairingCode.normalise) else { return nil }
        self.init(address: a, fingerprint: f, code: c)
    }
    public var text: String { "novrinremote://pair?h=\(address.host.replacing("%", with: "%25"))&p=\(address.port)&f=\(fingerprint)&c=\(code)" }
}
