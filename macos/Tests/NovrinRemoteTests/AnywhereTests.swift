import AppKit
import NovrinKit
@testable import NovrinRemote
@testable import RemoteCore
import SwiftUI
import Testing
import Vision

/// What the window does with "Connect from anywhere". Only 127.0.0.1 is called.
@Suite(.serialized) @MainActor struct AnywhereTests {
    /// Nobody listens there.
    private static let nowhere = "ws://127.0.0.1:1#sesame"

    /// The page is drawn, and then read as people read it. Without spaces and line breaks, which reading may place elsewhere.
    private func texts(_ view: some View) async throws -> String {
        let host = NSHostingView(rootView: view.foregroundStyle(.white).frame(width: 1000, height: 1900).background(.black).environment(\.colorScheme, .dark)), w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 1900), styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2000, pixelsHigh: 3800, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = host.bounds.size
        host.cacheDisplay(in: host.bounds, to: rep)
        let read = VNRecognizeTextRequest()
        (read.recognitionLevel, read.usesLanguageCorrection, read.recognitionLanguages) = (.accurate, false, ["en-US"])
        try VNImageRequestHandler(cgImage: try #require(rep.cgImage)).perform([read])
        return Self.plain((read.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined())
    }
    private static func plain(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    @Test func prefillsAreEmptyWithoutAHomeAddressAndNoPageShowsTheKey() async throws {
        let folder = AppFolder(url: .temporaryDirectory.appendingPathComponent("remote-anywhere-\(UUID())"))
        defer { try? FileManager.default.removeItem(at: folder.url) }
        let away = Computer(id: UUID(), name: "Attic", address: nil, anywhere: nil, fingerprint: "a", system: "linux", macs: []), home = Computer(id: UUID(), name: "Desk", address: Address(typed: "192.168.1.20"), anywhere: nil, fingerprint: "b", system: "mac", macs: [])
        try JSONStore<[Computer]>(folder: folder, name: "computers.json").save([away, home])
        let c = Computers(folder: folder, tokens: MemoryTokens(), name: "Mac"), stage = FakeStage()
        let host = HostModel(folder: folder, name: "Mac", computers: c, isPretend: true, stage: stage.stage), n = Navigation(c, host, isPretend: true)
        n.askToPairAgain(away)
        #expect(n.question == .pairAnother(address: "", again: true))
        n.askToMove(away)
        #expect(n.question == .move(away.id, name: "Attic", address: ""))
        await n.pairInstead(away.id)
        #expect(n.question == .pairAnother(address: "", again: true))
        n.askToPairAgain(home)
        #expect(n.question == .pairAnother(address: "192.168.1.20", again: true))
        n.close()

        #expect(MeetingRow.shown(nil) == "None" && MeetingRow.shown(MeetingPoint(typed: "a.org")) == "wss://a.org")
        try c.setMeeting(Self.nowhere)
        var s = RemoteHost.Status()
        (s.isOn, s.port, s.anywhere) = (true, 1, true)
        s.code = OpenCode(code: "7K3QMX9T2BCDEFGH", expires: .now + 600, links: [])
        let around = Surroundings(isPretend: true)
        for m in [.calling, .waiting, .trouble(.meetingRefused), .trouble(.meetingAway)] as [RemoteHost.Meeting] {
            s.meeting = m
            host.pretend(s)
            let shown = try await texts(ThisComputerPage(navigation: n, around: around))
            #expect(shown.contains(Self.plain(try #require(AnywherePart.words(m)))) && shown.contains(Self.plain("the meeting point, type ws://127.0.0.1:1.")) && !shown.contains("sesame"))
            #expect(!shown.contains(Self.plain("no device can reach it")))
        }
        let settings = try await texts(SettingsPage(navigation: n, around: around)), list = try await texts(ComputersPage(navigation: n))
        #expect(settings.contains(Self.plain("ws://127.0.0.1:1 (with a key)")) && !settings.contains("sesame"))
        #expect(list.contains(Self.plain("From anywhere")) && !list.contains("sesame"))
    }

    @Test func whileSomebodyIsConnectedItCanOnlyBeTurnedOff() async throws {
        let p = try await Pair(), guest = try await p.paired()
        p.host.set(anywhere: true)
        #expect(await until { p.host.status.anywhere })
        guest.connect()
        #expect(await until { guest.state == .open && p.host.status.viewer != nil })
        await #expect(throws: HostModel.Connected.self) { try await p.host.setMeeting(Self.nowhere) }
        #expect(p.mine.meeting == nil && p.host.status.viewer != nil)
        p.host.set(anywhere: false)
        #expect(await until { !p.host.status.anywhere })
        p.host.set(anywhere: true)
        try await Task.sleep(for: .milliseconds(300))
        #expect(!p.host.status.anywhere && p.host.notice?.contains("Disconnect first") == true)
        await p.host.disconnect()
        #expect(await until { p.host.status.viewer == nil })
        try await p.host.setMeeting(Self.nowhere, turnOn: true)
        #expect(await until { p.host.status.anywhere && p.host.status.meeting != nil } && p.mine.meeting?.relay == "ws://127.0.0.1:1")
        await guest.close()
        await p.end()
    }

    @Test func aMeetingPointThatDidNotWorkIsNotKept() async throws {
        let folder = AppFolder(url: .temporaryDirectory.appendingPathComponent("remote-anywhere-\(UUID())"))
        defer { try? FileManager.default.removeItem(at: folder.url) }
        let c = Computers(folder: folder, tokens: MemoryTokens(), name: "Mac")
        let n = Navigation(c, HostModel(folder: folder, name: "Mac", computers: c, isPretend: true, stage: FakeStage().stage), isPretend: true), code = "7K3Q-MX9T-2BCD-EFGH"
        #expect(PairForm.needsMeeting(address: " ", code: code) && !PairForm.needsMeeting(address: "", code: "7K3QM-X9T2B") && !PairForm.needsMeeting(address: "192.168.1.20", code: code))
        n.ask(.pairAnother(address: "", again: false))
        await n.pair(address: "", code: code, meeting: Self.nowhere)
        #expect(c.meeting == nil && n.problem != nil && n.question != nil)
        try c.setMeeting("a.example")
        #expect(c.meeting?.relay == "wss://a.example")
    }
}
