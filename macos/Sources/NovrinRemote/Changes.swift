import AppKit
import Network

/// Says when this Mac woke up, or when its network is another one than before.
@MainActor final class Changes {
    private let centre: NotificationCenter, monitor = NWPathMonitor(), changed: () -> Void
    private var waking: (any NSObjectProtocol)?, path: NWPath?

    init(_ centre: NotificationCenter = NSWorkspace.shared.notificationCenter, _ changed: @escaping () -> Void) {
        (self.centre, self.changed) = (centre, changed)
        waking = centre.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.changed() } }
        monitor.pathUpdateHandler = { [weak self] p in MainActor.assumeIsolated { self?.took(p) } }
        monitor.start(queue: .main)
    }
    /// The first one only says how it is now.
    private func took(_ new: NWPath) {
        let old = path
        path = new
        if let old, old != new { changed() }
    }
    func stop() {
        monitor.cancel()
        waking.map(centre.removeObserver)
        waking = nil
    }
}
