import CryptoKit
import Foundation
import NovrinKit
@testable import RemoteCore
import Testing

func bytes(_ hex: String) -> Data { Data(stride(from: 0, to: hex.count, by: 2).map { UInt8(hex.dropFirst($0).prefix(2), radix: 16)! }) }
struct Fixture {
    let all: Json
    init() throws { all = Json(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../fixtures/protocol.json").standardizedFileURL))) }
    subscript(_ n: String) -> String { all[n]!.text! }
}

struct ProtocolTests {
    let f: Fixture
    init() throws { f = try Fixture() }

    @Test func pairingComesOutExactly() throws {
        #expect(PairingCode.normalise(f["typed_code"]) == f["code"])
        #expect(Proof.viewer(code: f["code"], fingerprint: f["fingerprint"], name: f["name"]) == f["viewer_proof"])
        #expect(Proof.host(code: f["code"], fingerprint: f["fingerprint"], token: f["token"]) == f["host_proof"])
        let link = try #require(PairLink(f["link"]))
        #expect(link.address == Address(host: "10.66.0.2") && link.fingerprint == f["fingerprint"] && link.code == f["code"] && link.text == f["link"])
        #expect(Token.make().count == 43 && Token.isSound(Token.make()))
        for bad in [f["link"] + "&c=1", f["link"] + "#x", f["link"].replacing("pair?", with: "me@pair?"), f["link"].replacing("10.66.0.2", with: "2130706433"), f["link"].replacing("8687", with: "65536"), "https" + f["link"].dropFirst(12)] { #expect(PairLink(bad) == nil, "\(bad)") }
    }
    @Test func framesComeOutExactly() throws {
        #expect(Frame.message(.ping(1)).bytes == bytes(f["ping_frame"]))
        let p = f.all["picture_frame"]!, raw = bytes(p["hex"]!.text!)
        var r = FrameReader(pictures: true)
        // in single bytes, as a bad line would bring them
        for b in raw + bytes(f["ping_frame"]) { try r.feed(Data([b])) }
        let first = try r.next()
        guard case .picture(let h, let jpeg)? = first else { Issue.record("no picture"); return }
        #expect(h == PictureHeader(number: 7, screen: 0, whole: true, last: true, width: 1600, height: 900, x: 0, y: 0, w: 1600, h: 900, ms: 1234) && jpeg.count == p["jpeg_bytes"]!.int)
        #expect(first?.bytes == raw)
        #expect(try r.next() == .message(.ping(1)) && r.next() == nil)
    }
    @Test func magicPacket() {
        let m = f.all["magic_packet"]!
        #expect(MagicPacket.make(m["mac"]!.text!) == bytes(m["hex"]!.text!) && MagicPacket.make("AA-BB-CC-DD-EE-FF") == bytes(m["hex"]!.text!))
        for bad in ["", "aa:bb:cc:dd:ee", "ff:ff:ff:ff:ff:ff", "00:00:00:00:00:00", "aa:bb:cc:dd:ee:fg", "a:abb:cc:dd:ee:ff"] { #expect(MagicPacket.make(bad) == nil) }
    }
    @Test func sizesAreStrict() throws {
        func read(_ d: Data, _ r: FrameReader = FrameReader()) throws -> Frame? { var r = r; try r.feed(d); return try r.next() }
        func head(_ t: UInt8, _ n: UInt32) -> Data { Data([t]) + withUnsafeBytes(of: n.bigEndian) { Data($0) } }
        #expect(throws: FrameError.wrongType) { try read(head(3, 1)) }
        #expect(throws: FrameError.wrongType) { try read(head(2, 30)) }
        #expect(throws: FrameError.tooLong) { try read(head(1, 65537)) }
        #expect(try read(head(1, 65537), FrameReader(clipboard: true)) == nil)
        #expect(throws: FrameError.tooLong) { try read(head(2, 16 << 20 | 1), FrameReader(pictures: true)) }
        #expect(throws: FrameError.tooLong) { try read(head(1, 4092), FrameReader(total: 4096)) }
        for bad in ["", "[]", "{}", "{\"t\":1}", "{\"t\":\"x\""] { #expect(throws: FrameError.brokenJSON) { try read(head(1, UInt32(bad.utf8.count)) + Data(bad.utf8)) } }
        let long = Frame.message(Message("text", ["text": .text(String(repeating: "a", count: 70000))])).bytes
        #expect(throws: FrameError.tooLong) { try read(long, FrameReader(clipboard: true)) }
        let odd = Message("x", ["s": "\"\\\n☎", "d": 0.25, "b": true, "l": [1, .null]])
        #expect(try read(Frame.message(odd).bytes) == .message(try Message(json: odd.json)))
        #expect(throws: FrameError.brokenPicture) { try PictureHeader(PictureHeader(number: 1, screen: 0, whole: false, last: true, width: 10, height: 10, x: 5, y: 0, w: 6, h: 1, ms: 0).bytes + Data([1])) }
    }
    @Test func onlyHomeAddresses() {
        for a in ["127.0.0.1", "10.1.2.3", "172.31.0.1", "192.168.0.1", "169.254.1.1", "100.127.0.1", "::1", "fd00::1", "fe80::1", "::ffff:192.168.1.1"] { #expect(Peer(a)!.isHome, "\(a)") }
        for a in ["8.8.8.8", "172.32.0.1", "172.15.0.1", "100.128.0.1", "192.169.0.1", "0.0.0.0", "::", "2001:db8::1", "::ffff:8.8.8.8", "fec0::1"] { #expect(!Peer(a)!.isHome, "\(a)") }
        #expect(Peer("::ffff:10.0.0.1") == Peer("10.0.0.1"))
    }
    @Test func paceGoesQualitySizeRateAndBack() {
        var p = Pace(quality: 60, fps: 15), t = ContinuousClock.now, seen: [String] = []
        func step(_ s: Double) { let sent = t; t += .seconds(s); p.answered(sent: sent, now: t); let x = "\(p.quality) \(p.scale) \(p.fps)"; if seen.last != x { seen.append(x) } }
        for _ in 0..<20 { step(2) }
        #expect(seen == ["50 1.0 15", "40 1.0 15", "35 1.0 15", "35 0.75 15", "35 0.5 15", "35 0.5 7", "35 0.5 4"])
        for _ in 0..<2000 { step(0.05) }
        #expect(p.quality == 60 && p.scale == 1 && p.fps == 15 && seen[7] == "35 0.5 8")
    }
    @Test func partsAreFew() {
        let far = (0..<20).map { PixelRect(x: $0 * 90, y: ($0 % 5) * 200, w: 10, h: 10) }
        let few = Parts.plan(far, width: 1920, height: 1080)
        #expect(few.count <= 6 && far.allSatisfy { r in few.contains { $0.union(r) == $0 } })
        #expect(Parts.plan([], width: 10, height: 10).isEmpty)
        #expect(Parts.plan([PixelRect(x: 0, y: 0, w: 90, h: 90)], width: 100, height: 100) == [PixelRect(x: 0, y: 0, w: 100, h: 100)])
    }
    @Test func theCertificateStaysAndIsPrivate() throws {
        let folder = AppFolder(url: .temporaryDirectory.appendingPathComponent("remote-\(UUID())"))
        defer { try? FileManager.default.removeItem(at: folder.url) }
        let a = try HostIdentity.load(from: folder), b = try HostIdentity.load(from: folder)
        #expect(a.fingerprint == b.fingerprint && a.fingerprint.count == 64)
        #expect(try FileManager.default.attributesOfItem(atPath: folder.file("identity.json").path)[.posixPermissions] as? Int == 0o600)
    }
}
