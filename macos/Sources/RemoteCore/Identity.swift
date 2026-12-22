import CryptoKit
import Foundation
import NovrinKit
@preconcurrency import Security

/// The certificate of this Mac and its private key. Both stay in one file only the user can read, and never go to the
/// Keychain, so starting never asks anything.
struct HostIdentity: Sendable {
    private struct Kept: Codable, Sendable { let key, certificate: Data }
    let fingerprint: String
    let identity: sec_identity_t

    /// Made once; later the same again, because the paired devices accept no other.
    static func load(from folder: AppFolder) throws -> HostIdentity {
        let store = JSONStore<Kept>(folder: folder, name: "identity.json")
        if case .value(let kept) = try store.load() { return try HostIdentity(kept) }
        let key = P256.Signing.PrivateKey()
        let new = Kept(key: key.x963Representation, certificate: try Certificate.make(for: key))
        try store.save(new)
        return try HostIdentity(new)
    }
    /// Moves a file that is there but of no use aside, and says where to. One that cannot even be read stays; `load` complains about it.
    static func setAsideDamaged(in folder: AppFolder) -> URL? {
        let store = JSONStore<Kept>(folder: folder, name: "identity.json")
        switch try? store.load() {
        case .damaged(let at): return at
        case .value(let kept) where (try? HostIdentity(kept)) == nil:
            let at = folder.file("\(store.name).damaged-\(UUID().uuidString.prefix(8))")
            do { try FileManager.default.moveItem(at: folder.file(store.name), to: at) } catch { return nil }
            return at
        default: return nil
        }
    }
    private init(_ kept: Kept) throws {
        let kind = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary
        guard let key = SecKeyCreateWithData(kept.key as CFData, kind, nil), let certificate = SecCertificateCreateWithData(nil, kept.certificate as CFData),
              let both = SecIdentityCreate(nil, certificate, key), let identity = sec_identity_create(both) else { throw Problem.certificate }
        self.identity = identity
        fingerprint = sha256(kept.certificate)
    }
}

/// A self-made X.509 certificate, only as much of it as TLS needs.
enum Certificate {
    static func make(for key: P256.Signing.PrivateKey, now: Date = .now) throws -> Data {
        let ecdsa = der(0x30, oid([0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02]))
        let name = der(0x30, der(0x31, der(0x30, oid([0x55, 0x04, 0x03]) + der(0x0c, Data("Novrin Remote".utf8)))))
        var serial = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        serial[0] = serial[0] & 0x7f | 0x40
        func time(_ d: Date) -> Data {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "UTC")
            f.dateFormat = "yyyyMMddHHmmss'Z'"
            // dates before 2050 have to be written with two digits of the year
            let text = f.string(from: d)
            return text < "2050" ? der(0x17, Data(text.dropFirst(2).utf8)) : der(0x18, Data(text.utf8))
        }
        let extensions = der(0xa3, der(0x30,
            der(0x30, oid([0x55, 0x1d, 0x13]) + der(0x01, Data([0xff])) + der(0x04, der(0x30, Data()))) +
            der(0x30, oid([0x55, 0x1d, 0x25]) + der(0x04, der(0x30, oid([0x2b, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x01]))))))
        let body = der(0x30, der(0xa0, der(0x02, Data([2]))) + der(0x02, serial) + ecdsa + name + der(0x30, time(now.addingTimeInterval(-86400)) + time(now.addingTimeInterval(20 * 365 * 86400))) + name + key.publicKey.derRepresentation + extensions)
        return der(0x30, body + ecdsa + der(0x03, Data([0]) + (try key.signature(for: body).derRepresentation)))
    }
    private static func oid(_ b: [UInt8]) -> Data { der(0x06, Data(b)) }
    private static func der(_ tag: UInt8, _ content: Data) -> Data {
        let n = content.count
        return Data([tag] + (n < 128 ? [UInt8(n)] : n < 256 ? [0x81, UInt8(n)] : [0x82, UInt8(n >> 8), UInt8(n & 255)])) + content
    }
}
