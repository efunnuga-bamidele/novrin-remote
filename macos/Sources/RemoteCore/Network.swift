import Foundation
import Network

/// The real address of a caller, with IPv4 inside IPv6 read as IPv4.
struct Peer: Hashable, Sendable {
    let bytes: [UInt8]
    init?(_ endpoint: NWEndpoint) {
        guard case .hostPort(let host, _) = endpoint else { return nil }
        switch host {
        case .ipv4(let a): self.init([UInt8](a.rawValue))
        case .ipv6(let a): self.init([UInt8](a.rawValue))
        default: return nil
        }
    }
    init(_ b: [UInt8]) { bytes = b.count == 16 && b[..<10].allSatisfy({ $0 == 0 }) && b[10] == 255 && b[11] == 255 ? Array(b[12...]) : b }
    init?(_ text: String) {
        if let a = IPv4Address(text) { self.init([UInt8](a.rawValue)) } else if let a = IPv6Address(text) { self.init([UInt8](a.rawValue)) } else { return nil }
    }
    /// Loopback, the home network and the VPN.
    var isHome: Bool {
        let b = bytes
        if b.count == 4 {
            return b[0] == 127 || b[0] == 10 || (b[0] == 172 && b[1] & 0xf0 == 16) || (b[0] == 192 && b[1] == 168) || (b[0] == 169 && b[1] == 254) || (b[0] == 100 && b[1] & 0xc0 == 64)
        }
        return b.dropLast().allSatisfy { $0 == 0 } && b.last == 1 || b[0] & 0xfe == 0xfc || (b[0] == 0xfe && b[1] & 0xc0 == 0x80)
    }
}

public enum MagicPacket {
    /// Six bytes in hex with `:` or `-` between them, or nothing between them.
    static func bytes(_ mac: String) -> [UInt8]? {
        let parts = mac.split(whereSeparator: { $0 == ":" || $0 == "-" }), all = parts.joined()
        guard all.count == 12, parts.count == 1 || (parts.count == 6 && parts.allSatisfy { $0.count == 2 }), all.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        let b = stride(from: 0, to: 12, by: 2).map { UInt8(all.dropFirst($0).prefix(2), radix: 16)! }
        return b.contains { $0 != 0 } && b[0] & 1 == 0 ? b : nil
    }
    /// `aa:bb:cc:dd:ee:ff`, or nil when it is not the address of one card.
    public static func normalise(_ mac: String) -> String? { bytes(mac).map { $0.map { String(format: "%02x", $0) }.joined(separator: ":") } }
    static func make(_ mac: String) -> Data? { bytes(mac).map { b in Data(repeating: 0xff, count: 6) + Data((0..<16).flatMap { _ in b }) } }
}

/// Puts magic packets on the network. Tests use one that only notes them.
public protocol MagicSender: Sendable {
    /// To every private network of this Mac, on UDP 9 and 7. The number of networks it went to.
    func send(_ packet: Data) -> Int
}

public struct BroadcastSender: MagicSender {
    public init() {}
    public func send(_ packet: Data) -> Int {
        let s = socket(AF_INET, SOCK_DGRAM, 0)
        guard s >= 0 else { return 0 }
        defer { close(s) }
        var on: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))
        return OwnNetwork.broadcasts().filter { address in
            [9, 7].map { port in
                var to = sockaddr_in()
                to.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                to.sin_family = sa_family_t(AF_INET)
                to.sin_port = in_port_t(port).bigEndian
                to.sin_addr = address
                return packet.withUnsafeBytes { p in
                    withUnsafePointer(to: &to) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(s, p.baseAddress, p.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
                } == packet.count
            }.contains(true)
        }.count
    }
}

/// The network cards of this Mac.
public enum OwnNetwork {
    private static func each(_ body: (ifaddrs, sockaddr) -> Void) {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return }
        defer { freeifaddrs(first) }
        for p in sequence(first: first, next: { $0?.pointee.ifa_next }) { if let i = p?.pointee, let a = i.ifa_addr { body(i, a.pointee) } }
    }
    private static func inet(_ p: UnsafeMutablePointer<sockaddr>) -> in_addr { p.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr } }
    private static func peer(_ a: in_addr) -> Peer { Peer(withUnsafeBytes(of: a.s_addr) { Array($0) }) }

    /// Where a packet reaches everybody in a private network. A VPN has no such address.
    static func broadcasts() -> [in_addr] {
        var all: [in_addr] = []
        each { i, a in
            guard a.sa_family == AF_INET, i.ifa_flags & UInt32(IFF_UP | IFF_BROADCAST | IFF_LOOPBACK) == UInt32(IFF_UP | IFF_BROADCAST), peer(inet(i.ifa_addr)).isHome, let to = i.ifa_dstaddr else { return }
            let b = inet(to)
            if !all.contains(where: { $0.s_addr == b.s_addr }) { all.append(b) }
        }
        return all
    }
    /// The addresses other devices can use, the home network before the VPN.
    public static func addresses() -> [String] {
        var home: [String] = [], other: [String] = []
        each { i, a in
            guard a.sa_family == AF_INET, i.ifa_flags & UInt32(IFF_UP) != 0, i.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { return }
            let p = peer(inet(i.ifa_addr))
            guard p.isHome, p.bytes[0] != 169 else { return }
            let text = p.bytes.map(String.init).joined(separator: ".")
            if i.ifa_flags & UInt32(IFF_BROADCAST) != 0 { home.append(text) } else { other.append(text) }
        }
        return home + other
    }
    /// The hardware addresses of cards that are in a private network now: what others need to wake this Mac.
    public static func macs() -> [String] {
        var cards: [String: String] = [:], used: [String] = []
        each { i, a in
            let name = String(cString: i.ifa_name)
            if a.sa_family == AF_LINK, name.hasPrefix("en") {
                i.ifa_addr.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { p in
                    let nameLength = Int(p.pointee.sdl_nlen), length = Int(p.pointee.sdl_alen)
                    guard length == 6 else { return }
                    let data = UnsafeRawPointer(p).advanced(by: MemoryLayout<sockaddr_dl>.offset(of: \.sdl_data)! + nameLength)
                    cards[name] = (0..<6).map { String(format: "%02x", data.load(fromByteOffset: $0, as: UInt8.self)) }.joined(separator: ":")
                }
            } else if a.sa_family == AF_INET, i.ifa_flags & UInt32(IFF_UP) != 0, peer(inet(i.ifa_addr)).isHome, !used.contains(name) { used.append(name) }
        }
        return used.compactMap { cards[$0].flatMap(MagicPacket.normalise) }
    }
}
