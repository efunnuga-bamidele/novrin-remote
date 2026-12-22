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
    /// False while somebody is connected and macOS does not say when people here use the mouse and keyboard themselves.
    private(set) var noticesLocalInput = true
    let sign: Sign
    @ObservationIgnored private let host: RemoteHost?
    @ObservationIgnored private let notices: @Sendable () -> Bool
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []

    /// `isPretend`: nothing of the real screen, mouse, clipboard or network.
    init(folder: AppFolder, name: String, computers: Computers, isPretend: Bool, stage: Stage? = nil) {
        sign = Sign(stage ?? (isPretend ? .pretend : .real))
        let known: @Sendable () async -> [String] = { await computers.macs }
        do {
            if isPretend {
                notices = { true }
                host = try RemoteHost(onlyThisMac: folder, name: name, parts: .init(screen: PretendScreen(), input: PretendInput(), clipboard: PretendClipboard(), indicator: sign, magic: PretendSender(), known: known))
            } else {
                let input = MacInput()
                notices = { input.noticesLocalInput }
                host = try RemoteHost(folder: folder, name: name, parts: .init(screen: MacScreen(), input: input, clipboard: MacClipboard(), indicator: sign, magic: BroadcastSender(), known: known))
            }
        } catch {
            host = nil
            problem = "The settings of this Mac cannot be read, so your devices cannot see it. \(error.localizedDescription)"
        }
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
        Task { await host.resume() }
    }
    private func take(_ s: RemoteHost.Status) {
        if status.code != nil, s.code == nil, let new = s.devices.first(where: { d in !status.devices.contains { $0.id == d.id } }) { news = "\(new.name) is paired with this Mac now. It may see and control it; you can change that below." }
        status = s
    }
    /// For examples.
    func pretend(_ s: RemoteHost.Status, noticesLocalInput: Bool = true) { (status, self.noticesLocalInput) = (s, noticesLocalInput) }

    /// Has to be waited for before the app quits: it lets go of every key and button.
    func stop() async { await host?.stop() }
    func disconnect() async { await host?.disconnect() }
    func turn(on: Bool) { doing { if on { try await $0.turnOn() } else { try await $0.turnOff() } } }
    func newCode() { doing { _ = try await $0.newCode() } }
    func cancelCode() { doing { await $0.cancelCode() } }
    func set(_ right: Right, _ on: Bool, for d: Device) { doing { try await $0.set(on ? d.rights.union([right]) : d.rights.subtracting([right]), for: d.id) } }
    func remove(_ d: Device) async throws { try await host?.remove(d.id) }
    func remove(_ t: WakeTarget) async throws { try await host?.removeTarget(t.mac) }
    private func doing(_ work: @escaping (RemoteHost) async throws -> Void) {
        guard let host else { return }
        Task { do { try await work(host); problem = nil } catch { problem = error.localizedDescription } }
    }
}
