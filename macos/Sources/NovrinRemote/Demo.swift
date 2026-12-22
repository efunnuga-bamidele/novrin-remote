#if DEBUG
import Foundation
import NovrinKit
import RemoteCore

/// `NOVRIN_DEMO=1` shows examples, without a network, a Keychain or a real screen.
/// `NOVRIN_DEMO_STATE`: current (default), empty, connected, code, off, permissions, trouble, wake, session.
/// `NOVRIN_DEMO_ASK` opens a question: link, badlink, another, rename, move, forget, remember, device, target.
@MainActor enum Demo {
    static let folder = AppFolder(url: .temporaryDirectory.appendingPathComponent("novrin-remote-demo-\(UUID().uuidString)"))
    static let viewer = ConnectedViewer(deviceID: "b", name: "My phone", kind: "android", since: .now.addingTimeInterval(-720))
    private static let state = ProcessInfo.processInfo.environment["NOVRIN_DEMO_STATE"] ?? "current"
    static func clean() { try? FileManager.default.removeItem(at: folder.url) }

    private struct C: Codable, Sendable { var id = UUID(), name: String, address: Address, fingerprint = UUID().uuidString, system: String, macs: [String] }
    static func prepare() {
        guard state != "empty" else { return }
        func c(_ n: Int, _ name: String, _ system: String) -> C { C(name: name, address: state == "wake" ? Address(host: "127.0.0.1", port: n)! : Address(host: "192.168.1.\(20 + n)")!, system: system, macs: ["aa:bb:cc:dd:ee:0\(n)"]) }
        do { try JSONStore<[C]>(folder: folder, name: "computers.json").save([c(1, "Desk", "windows"), c(2, "Studio Mac", "mac"), c(3, "Attic", "linux"), c(4, "Garage Pi", "waker")]) } catch { print("BAD  the examples could not be written: \(error)") }
    }

    static func fill(_ n: Navigation) {
        var s = RemoteHost.Status()
        (s.isOn, s.port) = (state != "off", state == "off" ? nil : Address.usualPort)
        if !["off", "empty"].contains(state) { do { try fill(&s) } catch { print("BAD  the examples are not right: \(error)") } }
        if state == "connected" { s.viewer = viewer }
        if state == "trouble" { (s.port, s.problem) = (nil, .portTaken); n.host.problem = Problem.notSaved.text }
        if state == "code" { s.code = OpenCode(code: "7K3QMX9T2B", expires: .now + 600, links: ["192.168.1.10", "100.64.0.5"].map { PairLink("novrinremote://pair?h=\($0)&p=8687&f=\(String(repeating: "a", count: 64))&c=7K3QMX9T2B")! }) }
        n.host.pretend(s, noticesLocalInput: state != "connected")
        let l = n.computers.list
        n.pretend(Dictionary(uniqueKeysWithValues: zip(l.map(\.id), [.ready, .away(.notReached), .away(.localNetworkRefused), .ready])))
        if state == "wake", l.count > 1 { n.wake(l[1].id) }
        if state == "session" { n.connect(l[0].id) }
        guard let what = ProcessInfo.processInfo.environment["NOVRIN_DEMO_ASK"], l.count > 3 else { return }
        switch what {
        case "link": n.open(URL(string: "novrinremote://pair?h=192.168.1.10&p=8687&f=\(String(repeating: "a", count: 64))&c=ABCDEFGHJK")!)
        case "badlink": n.open(URL(string: "novrinremote://pair?h=192.168.1.10")!)
        case "another": n.ask(.pairAnother(address: ""))
        case "rename": n.ask(.rename(l[0].id, name: l[0].name))
        case "move": n.ask(.move(l[0].id, name: l[0].name, address: l[0].address.label))
        case "forget": n.ask(.forget(l[0].id, name: l[0].name))
        case "remember": n.ask(.remember(l[1].id, name: l[1].name, on: l[3].id, waker: l[3].name))
        case "device": n.ask(.removeDevice(s.devices[0]))
        case "target": n.ask(.removeTarget(s.wakeTargets[0]))
        default: print("BAD  no such question: \(what)")
        }
    }
    private static func fill(_ s: inout RemoteHost.Status) throws {
        func read<T: Decodable>(_ json: String) throws -> T { try JSONStore<Int>.decoder.decode(T.self, from: Data(json.utf8)) }
        s.devices = try read(#"[{"id":"b","name":"My phone","kind":"android","rights":["see","control"],"paired":"2026-12-01T09:00:00Z","lastSeen":"2026-12-22T08:15:00Z","tokenHash":""},{"id":"c","name":"Kitchen laptop","kind":"windows","rights":["see","control","clipboard"],"paired":"2026-12-02T09:00:00Z","tokenHash":""}]"#)
        s.past = try read("[" + (0..<7).map { #"{"id":"\#(UUID())","name":"\#($0 == 2 ? "Kitchen laptop" : "My phone")","kind":"android","onlyWake":\#($0 == 3),"began":"2026-12-2\#(2 - $0 / 3)T0\#(8 - $0):15:00Z"\#($0 == 0 && state == "connected" ? "" : #","ended":"2026-12-2\#(2 - $0 / 3)T0\#(8 - $0):\#(15 + $0 * 7):20Z""#)}"# }.joined(separator: ",") + "]")
        s.wakeTargets = try read(#"[{"name":"Desk","mac":"aa:bb:cc:dd:ee:01"}]"#)
    }
}
#endif
