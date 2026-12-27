import Foundation
import RemoteCore

/// Where people are in the window, and what is being asked of them.
@MainActor @Observable final class Navigation {
    enum Question: Equatable {
        /// A link was opened: nothing is asked of that address before people say yes.
        case pair(PairLink)
        case badLink
        /// `again`: with a computer that is in the list already.
        case pairAnother(address: String, again: Bool)
        case rename(UUID, name: String)
        case move(UUID, name: String, address: String)
        case forget(UUID, name: String)
        /// Lets a waker wake a computer from now on.
        case remember(UUID, name: String, on: UUID, waker: String)
        case removeDevice(Device)
        case removeTarget(WakeTarget)
        /// At the computer whose picture is shown.
        case lock(name: String), sleep(name: String)
    }
    enum Reach: Equatable { case looking, ready, away(Problem) }

    var section = "computers"
    var message: String?
    private(set) var question: Question?
    private(set) var isBusy = false
    /// Why the question could not be done.
    private(set) var problem: String?
    private(set) var reach: [UUID: Reach] = [:]
    private(set) var waking: [UUID: Waking] = [:]
    /// The computer whose picture fills the window.
    private(set) var session: UUID?
    private(set) var live: SessionModel?
    @ObservationIgnored private var closing: Task<Void, Never>?
    /// The delegate of the window says so.
    var windowIsKey = false { didSet { live?.windowIsKey = windowIsKey } }
    var windowIsSeen = true { didSet { live?.windowIsSeen = windowIsSeen } }
    /// Ends the session. It is waited for before the app quits.
    @ObservationIgnored var endSession: (() async -> Void)?
    let computers: Computers
    let host: HostModel
    private let isPretend: Bool
    @ObservationIgnored var isExample = false

    init(_ computers: Computers, _ host: HostModel, isPretend: Bool) {
        (self.computers, self.host, self.isPretend) = (computers, host, isPretend)
        if host.damage != nil { section = "this" }
        #if DEBUG
        section = ProcessInfo.processInfo.environment["NOVRIN_SECTION"] ?? section
        #endif
    }

    // MARK: The computers

    /// While the list is on screen. Nothing is said to the computers; it only looks whether they answer.
    func watch() async {
        while !Task.isCancelled, !isExample {
            await withTaskGroup(of: Void.self) { g in
                for c in computers.list { g.addTask { await self.look(c.id) } }
            }
            try? await Task.sleep(for: .seconds(10))
        }
    }
    private func look(_ id: UUID) async {
        if reach[id] == nil { reach[id] = .looking }
        let p = await computers.look(id)
        if !Task.isCancelled { reach[id] = p.map(Reach.away) ?? .ready }
    }
    func pretend(_ r: [UUID: Reach]) { (reach, isExample) = (r, true) }

    /// The page starts it when it is there.
    func connect(_ id: UUID) {
        guard session == nil else { return }
        let m = SessionModel(computers, id, clipboard: isPretend ? PretendClipboard() : MacClipboard())
        (m.windowIsKey, m.windowIsSeen) = (windowIsKey, windowIsSeen)
        (session, live, endSession) = (id, m, { await m.close() })
    }
    func closeSession() async {
        if let closing { return await closing.value }
        guard session != nil else { return }
        switch question { case .lock, .sleep: close(); default: break }
        let t = Task {
            await endSession?()
            (endSession, session, live, closing) = (nil, nil, nil, nil)
        }
        closing = t
        await t.value
    }
    /// Back to the list, where the steps of waking are shown.
    func wakeInstead(_ id: UUID) async { await closeSession(); section = "computers"; wake(id) }
    func pairInstead(_ id: UUID) async { let c = computers[id]; await closeSession(); if let c { askToPairAgain(c) } }
    func askToPairAgain(_ c: Computer) { ask(.pairAnother(address: c.address?.label ?? "", again: true)) }
    func askToMove(_ c: Computer) { ask(.move(c.id, name: c.name, address: c.address?.label ?? "")) }
    func act(_ i: RemoteInput) { live?.act(i); close() }
    func wake(_ id: UUID) {
        let w = isPretend ? Waking(computers, id, sender: PretendSender()) : Waking(computers, id)
        waking[id]?.stop()
        waking[id] = w
        w.start()
    }
    func dismissWaking(_ id: UUID) { waking[id]?.stop(); waking[id] = nil }

    // MARK: Questions

    func ask(_ new: Question) {
        guard !isBusy else { return }
        (question, problem) = (new, nil)
    }
    func close() { if !isBusy { (question, problem) = (nil, nil) } }

    /// A link never takes the place of a question with a yes: people would answer another one than they read.
    func open(_ url: URL) {
        let isAsking = switch question { case .badLink, .pairAnother, nil: false; default: true }
        guard !isAsking, !isBusy, session == nil else { return message = "A pairing link was opened meanwhile. Open it again when this is done." }
        ask(PairLink(url.absoluteString).map(Question.pair) ?? .badLink)
    }

    func pair(_ link: PairLink) async { await doing { paired(try await computers.pair(link)) } }
    /// `meeting`: typed because there was none. One that did not work is not kept.
    func pair(address: String, code: String, meeting: String = "") async {
        await doing {
            guard !meeting.isEmpty else { return paired(try await computers.pair(address: address, code: code)) }
            try await host.setMeeting(meeting)
            do { paired(try await computers.pair(address: address, code: code)) } catch {
                try? await host.setMeeting("")
                throw error
            }
        }
    }
    private func paired(_ c: Computer) {
        (section, message) = ("computers", "\(c.name) is paired with this Mac now.")
        Task { await look(c.id) }
    }
    func rename(_ id: UUID, to name: String) async { await doing { try computers.rename(id, to: name) } }
    func move(_ id: UUID, to address: String) async {
        await doing { try computers.move(id, to: address); reach[id] = nil }
        if question == nil, !isExample { await look(id) }
    }
    func forget(_ id: UUID) async { await doing { dismissWaking(id); try computers.forget(id); reach[id] = nil } }
    func remember(_ id: UUID, on waker: UUID) async {
        await doing { try await computers.remember(id, on: waker); message = "\(computers[waker]?.name ?? "The waker") can wake \(computers[id]?.name ?? "it") now. Press Wake again." }
    }
    func remove(_ d: Device) async { await doing { try await host.remove(d) } }
    func remove(_ t: WakeTarget) async { await doing { try await host.remove(t) } }

    private func doing(_ work: () async throws -> Void) async {
        guard !isBusy else { return }
        (isBusy, problem) = (true, nil)
        do {
            try await work()
            question = nil
        } catch { problem = error.localizedDescription }
        isBusy = false
    }
}
