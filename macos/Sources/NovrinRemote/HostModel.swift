import Foundation
import NovrinKit
import RemoteCore

/// This Mac as a computer that others may see, for the window.
@MainActor @Observable final class HostModel {
    private(set) var status = RemoteHost.Status()
    /// Why something was not done.
    var problem: String?
    /// What just happened, such as a new device.
    var news: String?
    /// Said once in each connection: why the clicks and keys of the connected device do nothing in this app.
    var notice: String?
    /// What was found damaged at the start, and what the owner has to do now.
    var damage: String?
    /// False while somebody is connected and macOS does not say when people here use the mouse and keyboard themselves.
    private(set) var noticesLocalInput = true
    let sign: Sign
    let hands = RemoteHands()
    /// Knows the meeting point, the same for this Mac and for the computers it sees.
    let computers: Computers
    @ObservationIgnored private let host: RemoteHost?
    @ObservationIgnored private let notices: @Sendable () -> Bool
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var changes: Changes?
    @ObservationIgnored private var wasTold = false
    private let isPretend: Bool

    /// `isPretend`: nothing of the real screen, mouse, clipboard or network.
    init(folder: AppFolder, name: String, computers: Computers, isPretend: Bool, stage: Stage? = nil) {
        (self.isPretend, self.computers) = (isPretend, computers)
        sign = Sign(stage ?? (isPretend ? .pretend : .real))
        let known: @Sendable () async -> [String] = { await computers.macs }
        do {
            if isPretend {
                notices = { true }
                host = try RemoteHost(onlyThisMac: folder, name: name, parts: .init(screen: PretendScreen(), input: PretendInput(), clipboard: PretendClipboard(), indicator: sign, magic: PretendSender(), known: known))
            } else {
                let input = SteadyInput(MacInput())
                notices = { input.look(); return input.noticesLocalInput }
                host = try RemoteHost(folder: folder, name: name, parts: .init(screen: MacScreen(), input: input, clipboard: MacClipboard(), indicator: sign, magic: BroadcastSender(), known: known))
            }
        } catch {
            host = nil
            problem = "The settings of this Mac cannot be read, so your devices cannot see it. \(error.localizedDescription)"
        }
        damage = host.flatMap { Self.words($0.damaged.map(\.lastPathComponent)) }
        hands.refused = { [weak self] in self?.refuse() }
        sign.disconnect = { [weak self] in await self?.disconnect() }
    }

    func start() {
        guard let host, tasks.isEmpty else { return }
        tasks = [
            Task { [weak self] in for await s in host.updates { self?.take(s) } },
            Task { [weak self, notices] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard let self else { return }
                    // The first second is needed to find out
                    let now = status.viewer.map { $0.since.timeIntervalSinceNow > -1 || notices() } ?? true
                    if now != noticesLocalInput { noticesLocalInput = now }
                    if let c = status.code, c.expires <= .now { status.code = nil }
                }
            },
        ]
        Task { await host.use(computers.meeting); await host.resume() }
        if !isPretend { changes = Changes { Task { await host.again() } } }
    }
    private static func words(_ files: [String]) -> String? {
        guard !files.isEmpty else { return nil }
        let list = files.contains { $0.hasPrefix("host.json") }
        let what = list ? "The list of your devices was damaged, so this Mac does not know them any more and nobody can see it now. Turn it on again, and pair each device again with a new code." : "The certificate by which your devices know this Mac was damaged, so it gets a new one, which they do not accept. Remove them below, and pair each one again with a new code."
        return "\(what) What was damaged is kept in the folder of Novrin Remote as \(files.joined(separator: " and "))."
    }
    private func take(_ s: RemoteHost.Status) {
        if status.code != nil, s.code == nil, let new = s.devices.first(where: { d in !status.devices.contains { $0.id == d.id } }) { news = "\(new.name) is paired with this Mac now. It may see and control it; you can change that below." }
        if s.viewer == nil { (notice, wasTold) = (nil, false) }
        status = s
        if s.viewer != nil, s.code != nil { cancelCode() }
    }
    /// Refused was a click, a key or a change that came from the connected device.
    private func refuse() {
        guard let v = status.viewer, !wasTold else { return }
        (notice, wasTold) = ("\(v.name) cannot use Novrin Remote itself, or it could change its own rights. Only Disconnect works for it. Everything else here needs the mouse and keyboard of this Mac.", true)
    }
    /// Second line behind `RemoteHands`, for ways into the app that no event shows.
    private var mayChange: Bool {
        guard status.viewer != nil, hands.wereLast else { return true }
        refuse()
        return false
    }
    /// A connected device sees this window. So no code is shown in it then, and nothing more is allowed, whoever clicks.
    private func isAlone(_ what: String) -> Bool {
        guard let v = status.viewer else { return true }
        notice = Connected(name: v.name, what: what).errorDescription
        return false
    }
    struct Connected: LocalizedError { let name: String, what: String; var errorDescription: String? { "\(name) is connected and sees this window too. Press Disconnect first, then \(what)." } }
    struct OnlyHere: LocalizedError { var errorDescription: String? { "While a device is connected, this needs the mouse and keyboard of this Mac." } }
    /// For examples.
    func pretend(_ s: RemoteHost.Status, noticesLocalInput: Bool = true) { (status, self.noticesLocalInput) = (s, noticesLocalInput) }

    /// Has to be waited for before the app quits: it lets go of every key and button.
    func stop() async { changes?.stop(); await host?.stop() }
    func disconnect() async { await host?.disconnect() }
    func turn(on: Bool) { if mayChange { doing { if on { try await $0.turnOn() } else { try await $0.turnOff() } } } }
    func set(anywhere on: Bool) { if mayChange, !on || isAlone("turn this on") { doing { try await $0.set(anywhere: on) } } }
    /// Nothing typed: none. It ends the connection of everybody who came through the old one.
    func setMeeting(_ typed: String, turnOn: Bool = false) async throws {
        guard mayChange else { throw OnlyHere() }
        if let v = status.viewer { throw Connected(name: v.name, what: "change the meeting point") }
        try computers.setMeeting(typed)
        await host?.use(computers.meeting)
        if turnOn { try await host?.set(anywhere: true) }
    }
    func newCode() { if mayChange, isAlone("show a code") { doing { _ = try await $0.newCode() } } }
    func cancelCode() { doing { await $0.cancelCode() } }
    func set(_ right: Right, _ on: Bool, for d: Device) { if mayChange, !on || isAlone("allow more") { doing { try await $0.set(on ? d.rights.union([right]) : d.rights.subtracting([right]), for: d.id) } } }
    func remove(_ d: Device) async throws { guard mayChange else { throw OnlyHere() }; try await host?.remove(d.id) }
    func remove(_ t: WakeTarget) async throws { guard mayChange else { throw OnlyHere() }; try await host?.removeTarget(t.mac) }
    private func doing(_ work: @escaping (RemoteHost) async throws -> Void) {
        guard let host else { return }
        Task { do { try await work(host); problem = nil } catch { problem = error.localizedDescription } }
    }
}
