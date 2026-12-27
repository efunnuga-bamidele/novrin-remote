import Foundation
import Observation
import os

struct WakeClock: Sendable {
    var now: @Sendable () -> Double, sleep: @Sendable (Double) async -> Void
    static var real: WakeClock { let t = ContinuousClock.now; return WakeClock(now: { seconds(since: t) }, sleep: { try? await Task.sleep(for: .seconds($0)) }) }
}

/// Wakes one computer and says what it does.
@MainActor @Observable public final class Waking {
    public struct Step: Sendable, Equatable, Identifiable {
        public enum Mark: Sendable { case going, done, failed }
        public let id: Int
        public fileprivate(set) var text: String, mark = Mark.going
    }
    public enum State: Sendable, Equatable { case idle, going, awake, stopped, failed(String) }

    public private(set) var steps: [Step] = []
    public private(set) var state = State.idle
    /// Wakers that do not know this computer yet. Offer the user `Computers.remember(_:on:)`.
    public private(set) var unknownTo: [Computer] = []
    private let computers: Computers, id: UUID, sender: any MagicSender, clock: WakeClock, timing: Timing
    @ObservationIgnored private var task: Task<Void, Never>?

    public convenience init(_ computers: Computers, _ id: UUID) { self.init(computers, id, sender: BroadcastSender(), clock: .real) }
    /// `sender`: something that only pretends, to try things out.
    public convenience init(_ computers: Computers, _ id: UUID, sender: any MagicSender) { self.init(computers, id, sender: sender, clock: .real) }
    init(_ computers: Computers, _ id: UUID, sender: any MagicSender, clock: WakeClock) { (self.computers, self.id, self.sender, self.clock, timing) = (computers, id, sender, clock, computers.timing) }

    public func start() {
        guard state != .going else { return }
        (steps, unknownTo, state) = ([], [], .going)
        task = Task {
            let end = await run()
            if !Task.isCancelled { state = end }
        }
    }
    public func stop() { if state == .going { task?.cancel(); state = .stopped } }

    private func begin(_ text: String) -> Int { steps.append(Step(id: steps.count, text: text)); return steps.count - 1 }
    private func finish(_ i: Int, _ mark: Step.Mark, _ text: String) { if !Task.isCancelled { (steps[i].text, steps[i].mark) = (text, mark) } }

    private func run() async -> State {
        guard let c = computers[id] else { return .failed(Problem.tokenRefused.text) }
        let macs = c.macs.compactMap(MagicPacket.normalise), helpers = computers.list.filter { $0.id != id }
        guard !macs.isEmpty else { return .failed("The hardware address of \(c.name) is not known. Connect to it once while it is on.") }
        let sent = await withTaskGroup(of: Bool.self) { g in
            g.addTask { await self.sendHere(macs) }
            for h in helpers { g.addTask { await self.ask(h, macs, c.name) } }
            var any = false
            while let one = await g.next() { any = any || one }
            return any
        }
        if Task.isCancelled { return .stopped }
        guard sent else { return .failed(helpers.isEmpty ? "\(c.name) cannot be woken from here: this Mac is not in a home network, and none of your other computers can help." : "Nothing could send the wake signal to \(c.name).") }
        return await wait(for: c)
    }
    private func sendHere(_ macs: [String]) async -> Bool {
        let i = begin("Sending the wake signal in the network of this Mac…"), packets = macs.compactMap(MagicPacket.make)
        let networks = await Task.detached { [sender] in packets.map(sender.send).max() ?? 0 }.value
        finish(i, networks > 0 ? .done : .failed, networks > 0 ? "Sent the wake signal in the network of this Mac." : "This Mac is not in a home network now.")
        return networks > 0
    }
    /// One wake a second is all a helper takes.
    private func ask(_ h: Computer, _ macs: [String], _ name: String) async -> Bool {
        let i = begin("Asking \(h.name) to send the wake signal…")
        var sent = false, why = ""
        do {
            let channel = try await computers.greet(h.id, ["for": "wake"], timeout: timing.helper).0
            func wake(_ mac: String) async throws { _ = try await channel.ask(Message("wake", ["mac": .text(mac)]), for: "woken", within: timing.helper) }
            for (n, mac) in macs.enumerated() where !Task.isCancelled {
                if n > 0 { await clock.sleep(timing.wakePause) }
                do {
                    do { try await wake(mac) } catch Problem.busy { await clock.sleep(timing.wakePause); try await wake(mac) }
                    sent = true
                } catch Problem.tokenRefused {
                    why = "\(h.name) does not know \(name) yet, so it sent nothing."
                    if h.isWaker, !unknownTo.contains(h) { unknownTo.append(h) }
                } catch Problem.notReached { why = "\(h.name) stopped answering."; break } catch { why = "\(h.name) could not send the wake signal." }
            }
            Task { await channel.finish(Message("bye", ["why": "disconnected"])) }
        } catch { why = error as? Problem == .notReached ? "\(h.name) does not answer." : "\(h.name): \(error.localizedDescription)" }
        finish(i, sent ? .done : .failed, sent ? "\(h.name) sent the wake signal." : why)
        return sent
    }
    /// Awake is what shows the right certificate. Nothing is sent to it.
    private func wait(for c: Computer) async -> State {
        let i = begin("Waiting for \(c.name) to answer, for up to \(Int(timing.wake)) seconds…"), end = clock.now() + timing.wake
        let called = OSAllocatedUnfairLock<Double?>(initialState: nil)
        while !Task.isCancelled, clock.now() < end {
            let isDue = called.withLock { $0 }.map { clock.now() - $0 >= timing.wakeAway } ?? true
            do {
                try await Channel.reach(c.address, isDue ? c.anywhere : nil, pin: c.fingerprint, timeout: min(timing.connect, end - clock.now()), within: max(end - clock.now(), 0.1), timing: timing) { [clock] in called.withLock { $0 = clock.now() } }.channel.cancel()
                finish(i, .done, "\(c.name) is awake.")
                return .awake
            } catch let p as Problem where [.otherCertificate, .localNetworkRefused].contains(p) {
                computers.note(p, for: id)
                finish(i, .failed, p.text)
                return .failed(p.text)
            } catch { await clock.sleep(timing.look) }
        }
        finish(i, .failed, "\(c.name) did not answer within \(Int(timing.wake)) seconds.")
        return .failed("\(c.name) did not answer. It is not possible to tell whether the wake signal arrived. Waking has to be turned on in its BIOS and network settings, Macs wake only from sleep, and Wi-Fi often does not work.")
    }
}

extension Computers {
    /// Lets a waker wake this computer from now on. Only when the user asked for it.
    public func remember(_ id: UUID, on waker: UUID) async throws {
        guard let c = self[id], self[waker]?.isWaker == true else { throw Problem.notAllowed }
        guard !c.macs.isEmpty else { throw Problem.badMAC }
        let channel = try await greet(waker, ["for": "wake"], timeout: timing.helper).0
        defer { channel.cancel() }
        for mac in c.macs { _ = try await channel.ask(Message("remember", ["name": .text(c.name), "mac": .text(mac)]), for: "remembered", within: timing.helper) }
    }
}
