import Foundation
import os

enum ScreenNews: Sendable { case locked(Bool), displays }

/// What `MacScreen` needs from macOS. Decides nothing.
protocol ScreenSystem: Sendable {
    var mayCapture: Bool { get }
    var isLocked: Bool { get }
    /// Those that are on and awake.
    func displays() -> [Display]
    func names() async -> [UInt32: String]
    func news() -> AsyncStream<ScreenNews>
    /// Also wakes a sleeping display when it begins.
    func keepAwake(_ on: Bool)
    func capture(_ display: UInt32, _ setup: CaptureSetup, deliver: @escaping @Sendable (any Shot) -> Void, stopped: @escaping @Sendable (_ byOwner: Bool) -> Void) async throws -> any Capture
}
protocol Capture: Sendable {
    func change(fps: Int) async throws
    func stop() async
}

/// The screens of this Mac. A session runs as long as somebody listens to `changes`; only then the display is kept awake.
public final class MacScreen: ScreenSource {
    private struct State {
        var listeners: [UUID: AsyncStream<ScreenChange>.Continuation] = [:], news: Task<Void, Never>?
        var turn = 0, capture: (any Capture)?, setup: CaptureSetup?, deliver: (@Sendable (any Shot) -> Void)?
    }
    private let system: any ScreenSystem, state = OSAllocatedUnfairLock(initialState: State())
    public convenience init() { self.init(RealScreens()) }
    init(_ system: any ScreenSystem) { self.system = system }

    public var mayCapture: Bool { system.mayCapture }
    public var isLocked: Bool { system.isLocked }
    public func screens() async -> [ScreenInfo] { let names = await system.names(); return Display.list(system.displays(), names: names) }

    public func changes() -> AsyncStream<ScreenChange> {
        let (stream, to) = AsyncStream<ScreenChange>.makeStream(), id = UUID()
        to.onTermination = { [weak self] _ in self?.left(id) }
        state.withLock { s in
            s.listeners[id] = to
            guard s.news == nil else { return }
            system.keepAwake(true)
            let news = system.news()
            s.news = Task { [weak self] in
                for await n in news {
                    guard let self else { return }
                    switch n { case .locked(let on): self.tell(.locked(on)); case .displays: self.tell(.screens(await self.screens())) }
                }
            }
        }
        // what changed since the session looked
        to.yield(.locked(system.isLocked))
        Task { to.yield(.screens(await screens())) }
        return stream
    }
    private func left(_ id: UUID) {
        state.withLock { s in
            guard s.listeners.removeValue(forKey: id) != nil, s.listeners.isEmpty else { return }
            s.news?.cancel()
            s.news = nil
            system.keepAwake(false)
        }
    }
    private func tell(_ c: ScreenChange) { state.withLock { Array($0.listeners.values) }.forEach { $0.yield(c) } }

    public func start(_ setup: CaptureSetup, deliver: @escaping @Sendable (any Shot) -> Void) async throws {
        guard system.mayCapture else { throw Problem.noScreenPermission }
        let (old, running, before) = state.withLock { s in s.deliver = deliver; return (s.setup, s.capture, s.turn) }
        if let old, let running, (old.screen, old.width, old.height) == (setup.screen, setup.width, setup.height) {
            try await running.change(fps: setup.fps)
            // a slow answer must not speak for a capture that began since
            return state.withLock { if $0.turn == before { $0.setup = setup } }
        }
        // a new one always begins with a whole picture, even of a screen where nothing moves
        let (turn, last) = state.withLock { s in s.turn += 1; defer { (s.capture, s.setup) = (nil, nil) }; return (s.turn, s.capture) }
        await last?.stop()
        // somebody may have stopped it, or started another, while the old one took its time
        guard state.withLock({ $0.turn == turn }), let id = UInt32(setup.screen), system.displays().contains(where: { $0.id == id }) else { throw Problem.hostTrouble(nil) }
        let new = try await system.capture(id, setup, deliver: { [weak self] shot in
            self?.state.withLock { $0.turn == turn ? $0.deliver : nil }?(shot)
        }, stopped: { [weak self] byOwner in
            let mine = self?.state.withLock { s in
                guard s.turn == turn else { return false }
                s.turn += 1
                (s.capture, s.setup, s.deliver) = (nil, nil, nil)
                return true
            }
            if mine == true { self?.tell(.stopped(byOwner: byOwner)) }
        })
        guard state.withLock({ s in guard s.turn == turn else { return false }; (s.capture, s.setup) = (new, setup); return true }) else { await new.stop(); throw Problem.hostTrouble(nil) }
    }
    public func stop() async {
        let old = state.withLock { s in s.turn += 1; defer { (s.capture, s.setup, s.deliver) = (nil, nil, nil) }; return s.capture }
        await old?.stop()
    }
}
