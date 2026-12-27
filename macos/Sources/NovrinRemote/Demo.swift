#if DEBUG
import CoreGraphics
import Foundation
import NovrinKit
import RemoteCore

/// `NOVRIN_DEMO=1` shows examples, without a network, a Keychain or a real screen.
/// `NOVRIN_DEMO_STATE`: current (default), empty, connected, code, anywhere, off, permissions, trouble, wake, session.
/// `NOVRIN_DEMO_ASK` opens a question: link, badlink, another, rename, move, forget, remember, device, target, lock, sleep.
/// `NOVRIN_DEMO_SESSION`, with the state session: open (default), live, real, viewonly, notice, locked, looking, connecting, again, busy, ended, broke.
@MainActor enum Demo {
    static let folder = AppFolder(url: .temporaryDirectory.appendingPathComponent("novrin-remote-demo-\(UUID().uuidString)"))
    static let viewer = ConnectedViewer(deviceID: "b", name: "My phone", kind: "android", since: .now.addingTimeInterval(-720))
    private static let state = ProcessInfo.processInfo.environment["NOVRIN_DEMO_STATE"] ?? "current"
    static func clean() { try? FileManager.default.removeItem(at: folder.url) }

    private struct C: Codable, Sendable { var id = UUID(), name: String, address: Address?, fingerprint = UUID().uuidString, system: String, macs: [String] }
    static func prepare() {
        guard state != "empty" else { return }
        func c(_ n: Int, _ name: String, _ system: String) -> C { C(name: name, address: state == "wake" ? Address(host: "127.0.0.1", port: n)! : Address(host: "192.168.1.\(20 + n)")!, system: system, macs: ["aa:bb:cc:dd:ee:0\(n)"]) }
        var attic = c(3, "Attic", "linux")
        if state == "anywhere" { attic.address = nil }
        do {
            if state == "anywhere" { try JSONStore<[String: String]>(folder: folder, name: "meeting.json").save(["address": "wss://meet.example.org#example"]) }
            try JSONStore<[C]>(folder: folder, name: "computers.json").save([c(1, "Desk", "windows"), c(2, "Studio Mac", "mac"), attic, c(4, "Garage Pi", "waker")])
        } catch { print("BAD  the examples could not be written: \(error)") }
    }

    static func fill(_ n: Navigation) {
        var s = RemoteHost.Status()
        (s.isOn, s.port) = (state != "off", state == "off" ? nil : Address.usualPort)
        if !["off", "empty"].contains(state) { do { try fill(&s) } catch { print("BAD  the examples are not right: \(error)") } }
        if state == "connected" { s.viewer = viewer }
        if state == "trouble" { (s.port, s.problem) = (nil, .portTaken); n.host.problem = Problem.notSaved.text }
        if state == "code" { s.code = OpenCode(code: "7K3QMX9T2B", expires: .now + 600, links: ["192.168.1.10", "100.64.0.5"].map { PairLink("novrinremote://pair?h=\($0)&p=8687&f=\(String(repeating: "a", count: 64))&c=7K3QMX9T2B")! }) }
        if state == "anywhere" { (s.anywhere, s.meeting, s.code) = (true, .waiting, OpenCode(code: "7K3QMX9T2BCDEFGH", expires: .now + 600, links: [])) }
        n.host.pretend(s, noticesLocalInput: state != "connected")
        let l = n.computers.list
        n.pretend(Dictionary(uniqueKeysWithValues: zip(l.map(\.id), [.ready, .away(.notReached), .away(.localNetworkRefused), .ready])))
        if state == "wake", l.count > 1 { n.wake(l[1].id) }
        if state == "session" { n.connect(l[0].id); if let m = n.live { session(m) } }
        guard let what = ProcessInfo.processInfo.environment["NOVRIN_DEMO_ASK"], l.count > 3 else { return }
        switch what {
        case "link": n.open(URL(string: "novrinremote://pair?h=192.168.1.10&p=8687&f=\(String(repeating: "a", count: 64))&c=ABCDEFGHJK")!)
        case "badlink": n.open(URL(string: "novrinremote://pair?h=192.168.1.10")!)
        case "another": n.ask(.pairAnother(address: "", again: false))
        case "rename": n.ask(.rename(l[0].id, name: l[0].name))
        case "move": n.askToMove(l[0])
        case "forget": n.ask(.forget(l[0].id, name: l[0].name))
        case "remember": n.ask(.remember(l[1].id, name: l[1].name, on: l[3].id, waker: l[3].name))
        case "device": n.ask(.removeDevice(s.devices[0]))
        case "lock": n.ask(.lock(name: l[0].name))
        case "sleep": n.ask(.sleep(name: l[0].name))
        case "target": n.ask(.removeTarget(s.wakeTargets[0]))
        default: print("BAD  no such question: \(what)")
        }
    }
    private static func session(_ m: SessionModel) {
        let what = ProcessInfo.processInfo.environment["NOVRIN_DEMO_SESSION"] ?? "open", s = m.session
        let screens = [ScreenInfo(id: "1", name: "Left screen", width: 2560, height: 1440, main: true), ScreenInfo(id: "2", name: "Right screen", width: 1920, height: 1080, main: false)]
        m.isExample = true
        if !["connecting", "looking", "ended"].contains(what) { m.show(desktop()) }
        switch what {
        case "live": (m.hasFocus, m.windowIsKey) = (true, true)
        case "real": m.isFitted = false
        case "viewonly": m.viewOnly = true
        default: break
        }
        switch what {
        case "connecting": s.pretend(.connecting)
        case "again": s.pretend(.again)
        case "busy": s.pretend(.busy)
        case "ended": s.pretend(.ended(Problem.notReached.text))
        case "broke": s.pretend(.ended("The line to Desk broke and did not come back. Is it still on, and in reach?"))
        case "locked": s.pretend(.open, screens: screens, locked: true)
        case "looking": s.pretend(.open, screens: screens, rights: [.see], noPictures: .noScreenPermission)
        default: s.pretend(.open, screens: screens, notice: what == "notice" ? "There is no text in the clipboard of Desk." : nil)
        }
        if ["ended", "broke"].contains(what) { m.mayWake = true }
    }
    /// Something like a desktop: a bar below, a window at the upper left.
    private static func desktop() -> CGImage {
        let c = CGContext(data: nil, width: 2560, height: 1440, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        func box(_ x: Int, _ top: Int, _ w: Int, _ h: Int, _ r: Double, _ g: Double, _ b: Double) { c.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1)); c.fill(CGRect(x: x, y: 1440 - top - h, width: w, height: h)) }
        box(0, 0, 2560, 1440, 0.16, 0.42, 0.62)
        box(0, 1380, 2560, 60, 0.08, 0.1, 0.14)
        box(160, 120, 1300, 860, 0.95, 0.95, 0.96)
        box(160, 120, 1300, 56, 0.8, 0.82, 0.85)
        for i in 0..<14 { box(220, 230 + i * 50, 700 + (i * 173) % 460, 18, 0.35, 0.37, 0.42) }
        return c.makeImage()!
    }
    private static func fill(_ s: inout RemoteHost.Status) throws {
        func read<T: Decodable>(_ json: String) throws -> T { try JSONStore<Int>.decoder.decode(T.self, from: Data(json.utf8)) }
        s.devices = try read(#"[{"id":"b","name":"My phone","kind":"android","rights":["see","control"],"paired":"2026-12-01T09:00:00Z","lastSeen":"2026-12-22T08:15:00Z","tokenHash":""},{"id":"c","name":"Kitchen laptop","kind":"windows","rights":["see","control","clipboard"],"paired":"2026-12-02T09:00:00Z","tokenHash":""}]"#)
        s.past = try read("[" + (0..<7).map { #"{"id":"\#(UUID())","name":"\#($0 == 2 ? "Kitchen laptop" : "My phone")","kind":"android","onlyWake":\#($0 == 3),"began":"2026-12-2\#(2 - $0 / 3)T0\#(8 - $0):15:00Z"\#($0 == 0 && state == "connected" ? "" : #","ended":"2026-12-2\#(2 - $0 / 3)T0\#(8 - $0):\#(15 + $0 * 7):20Z""#)}"# }.joined(separator: ",") + "]")
        s.wakeTargets = try read(#"[{"name":"Desk","mac":"aa:bb:cc:dd:ee:01"}]"#)
    }
}
#endif
