import AppKit
import RemoteCore

/// One session as the window sees it: the picture, and whether mouse and keys go to the other computer.
@MainActor @Observable final class SessionModel {
    /// Says when a text from the other computer has arrived.
    private struct Telling: ClipboardSink {
        let base: any ClipboardSink, told: @Sendable () -> Void
        func put(_ text: String) { base.put(text); told() }
        func get() -> String? { base.get() }
    }
    let id: UUID, session: ViewerSession, system: String
    var isFitted = true { didSet { if isFitted != oldValue { wish(session.view.screen) } } }
    /// Nothing at all is sent to the hands of the other computer.
    var viewOnly = false { didSet { letGo() } }
    /// The picture has the focus of the window.
    var hasFocus = false { didSet { if !hasFocus { letGo() } } }
    var windowIsKey = false { didSet { if !windowIsKey { letGo() } } }
    var windowIsSeen = true { didSet { if windowIsSeen != oldValue, !isExample { windowIsSeen ? session.resume() : session.pause() } } }
    /// Offered when it did not answer, or stopped answering.
    var mayWake = false
    private(set) var hasPicture = false
    @ObservationIgnored private(set) var picture: CGImage?
    @ObservationIgnored weak var view: PictureView?
    @ObservationIgnored var isExample = false
    @ObservationIgnored private var started = false

    init(_ computers: Computers, _ id: UUID, clipboard: any ClipboardSink) {
        final class Box: @unchecked Sendable { @MainActor weak var model: SessionModel? }
        let box = Box()
        (self.id, system) = (id, computers[id]?.system ?? "")
        session = ViewerSession(computers, id, clipboard: Telling(base: clipboard) { Task { @MainActor in box.model.map { $0.session.notice = "The text from \($0.session.name) is in the clipboard of this Mac now." } } })
        box.model = self
        session.present = { [weak self] i in self?.show(i); await self?.view?.shown() }
    }
    func start() {
        guard !started, !isExample else { return }
        started = true
        if !windowIsSeen { session.pause() }
        session.connect()
    }
    func close() async { hasFocus = false; await session.close() }
    func show(_ i: CGImage) {
        picture = i
        if !hasPicture { hasPicture = true }
        view?.show(i)
    }

    var name: String { session.name }
    /// It may be used now.
    var mayAct: Bool { session.mayControl && !viewOnly }
    /// Mouse and keys go to the other computer.
    var isLive: Bool { hasFocus && windowIsKey && mayAct }
    func letGo() { session.releaseAll() }
    func act(_ i: RemoteInput) { if mayAct { session.send(i) } }
    func press(_ k: SpecialKey) { k.inputs.forEach(act) }
    func leave() { view?.window?.makeFirstResponder(nil); hasFocus = false }
    func choose(_ screen: String) { letGo(); wish(screen) }
    private func wish(_ screen: String?) { session.show(ViewWish(screen: screen, side: isFitted ? ViewWish().side : ViewWish.wholeSide)) }

    func clipboard(send: Bool) {
        do {
            if send {
                try session.sendClipboard()
                if session.notice == nil { session.notice = "The text in the clipboard of this Mac was sent to \(name)." }
            } else { try session.getClipboard() }
        } catch { session.notice = error.localizedDescription }
    }
    func changed(from old: ViewerSession.State) {
        guard case .ended = session.state else { return mayWake = false }
        mayWake = old == .connecting || old == .again
    }

    /// What the line below the picture says.
    var words: String {
        switch session.state {
        case .connecting: "Connecting to \(name)…"
        case .again: "The line broke. Connecting again…"
        case .busy, .ended: "Not connected."
        case .open:
            if let h = session.hint { h } else if !hasPicture { "Waiting for the first picture…" } else if !session.rights.contains(.control) { "\(name) lets this Mac only look." }
            else if viewOnly { "View only: your mouse and keys stay here." }
            else if isLive { "Your mouse and keys go to \(name). Press Control-Option-Command to get them back." }
            else { "Click the picture to use the mouse and keyboard of \(name)." }
        }
    }
}
