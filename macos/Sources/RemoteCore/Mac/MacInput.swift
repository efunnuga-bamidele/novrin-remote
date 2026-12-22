import Foundation
import os

/// What `MacInput` needs from macOS. Decides nothing.
protocol HandSystem: Sendable {
    var mayControl: Bool { get }
    /// Whether the keyboard of this Mac is a European one.
    var isISO: Bool { get }
    func displays() -> [Display]
    func post(_ events: [HandEvent])
    /// Hears every event of mouse and keyboard with its mark. False when the system does not allow it.
    func listen(_ heard: @escaping @Sendable (_ mark: Int64) -> Void) -> Bool
    func stopListening()
    /// False when it has to be done with Control-Command-Q.
    func lock() -> Bool
    func sleep()
}

/// The hands of a viewer on this Mac. Without the permission nothing happens, and nobody is asked for it from here.
public final class MacInput: InputSink {
    private struct State { var plan = InputPlan(), running = false, listening = false, local: ContinuousClock.Instant?, allowed = false, looked: ContinuousClock.Instant? }
    private let system: any HandSystem, state = OSAllocatedUnfairLock(initialState: State())
    public convenience init() { self.init(RealHands()) }
    init(_ system: any HandSystem) { self.system = system }

    public var mayControl: Bool { system.mayControl }
    /// Whether this Mac tells its own mouse and keyboard from the viewer's during this session. When not, the window has to say so.
    public var noticesLocalInput: Bool { state.withLock { $0.listening } }
    public var sinceLocalInput: Double { state.withLock { $0.local }.map { seconds(since: $0) } ?? .infinity }

    public func begin() { state.withLock { s in s.running = true; s.looked = nil; s.plan.isISO = system.isISO; _ = allowed(&s) } }
    public func end() {
        state.withLock { s in
            system.post(s.plan.release())
            if s.listening { system.stopListening() }
            s = State()
        }
    }
    /// The owner may allow it while somebody is connected; looks again once a second.
    private func allowed(_ s: inout State) -> Bool {
        if !s.allowed, s.looked.map({ seconds(since: $0) >= 1 }) ?? true { s.allowed = system.mayControl; s.looked = .now }
        if s.allowed, !s.listening { s.listening = system.listen { [weak self] mark in self?.heard(mark) } }
        return s.allowed
    }
    private func heard(_ mark: Int64) {
        guard mark != HandEvent.mark else { return }
        state.withLock { $0.local = .now; $0.plan.lostPlace() }
    }
    public func send(_ input: RemoteInput, screen: String) {
        state.withLock { s in
            guard s.running, allowed(&s) else { return }
            let display: Display? = switch input { case .move, .button: system.displays().first { String($0.id) == screen }; default: nil }
            let events = s.plan.events(input, on: display)
            if !events.isEmpty { system.post(events) }
            switch input {
            case .lock where !system.lock():
                for (k, down) in [("ControlLeft", true), ("MetaLeft", true), ("KeyQ", true), ("KeyQ", false), ("MetaLeft", false), ("ControlLeft", false)] { system.post(s.plan.events(.key(k, down: down), on: nil)) }
            case .sleep: system.sleep()
            default: break
            }
        }
    }
}
