import AppKit
import os

/// The clipboard of this Mac, plain text only. Touched only when somebody pressed a button for it.
public final class MacClipboard: ClipboardSink {
    private let board: OSAllocatedUnfairLock<NSPasteboard.Name>
    public convenience init() { self.init(.general) }
    init(_ name: NSPasteboard.Name) { board = OSAllocatedUnfairLock(initialState: name) }
    public func put(_ text: String) { board.withLock { let b = NSPasteboard(name: $0); b.clearContents(); b.setString(text, forType: .string) } }
    public func get() -> String? { board.withLock { NSPasteboard(name: $0).string(forType: .string) } }
}
