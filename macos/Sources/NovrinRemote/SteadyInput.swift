import Foundation
import os
import RemoteCore

protocol NoticingInput: InputSink { var noticesLocalInput: Bool { get } }
extension MacInput: NoticingInput {}

/// `MacInput` looks at the permission until it is there, and then no more. When the owner takes it away and gives it back,
/// macOS no longer tells about the mouse and keyboard here, so this begins anew.
final class SteadyInput: NoticingInput {
    private struct State { var running = false, lost = false, looked: ContinuousClock.Instant? }
    private let base: any NoticingInput, pause: Duration, state = OSAllocatedUnfairLock(initialState: State())
    init(_ base: any NoticingInput, pause: Duration = .seconds(1)) { (self.base, self.pause) = (base, pause) }

    var mayControl: Bool { base.mayControl }
    var sinceLocalInput: Double { base.sinceLocalInput }
    var noticesLocalInput: Bool { state.withLock { !$0.lost } && base.noticesLocalInput }
    func begin() { state.withLock { $0 = State(running: true); base.begin() } }
    func end() { state.withLock { $0 = State(); base.end() } }
    /// Has to be called again and again while somebody is connected.
    func look() { state.withLock { look(&$0) } }
    private func look(_ s: inout State) {
        guard s.running else { return }
        s.looked = .now
        guard base.mayControl else { return s.lost = true }
        guard s.lost else { return }
        s.lost = false
        // Lets go of what was down when the permission went away
        base.end()
        base.begin()
    }
    /// Without the permission nothing is passed on: it would come from hands that cannot be held back.
    func send(_ input: RemoteInput, screen: String) {
        state.withLock { s in
            if s.lost || s.looked.map({ ContinuousClock.now - $0 >= pause }) ?? true { look(&s) }
            if !s.lost { base.send(input, screen: screen) }
        }
    }
}
