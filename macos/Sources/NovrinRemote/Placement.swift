import CoreGraphics
import RemoteCore

/// Where the picture is in the room it has, and which place of the other screen a point is. All in points, from the top left.
struct Placement: Equatable {
    /// What is scrolled: at least as large as the room.
    let sheet: CGSize
    /// The picture in it, in the middle.
    let picture: CGRect
    /// Whether a bar for scrolling is needed below, and at the side.
    let bars: (below: Bool, side: Bool)

    /// `pixels`: of the picture. `density`: pixels in a point here, 2 on Retina screens. `bar`: how wide a bar is.
    init(pixels: CGSize, room: CGSize, density: Double, isFitted: Bool, bar: Double) {
        var free = CGSize(width: max(room.width, 1), height: max(room.height, 1)), size = CGSize.zero, below = false, side = false
        if pixels.width > 0, pixels.height > 0 {
            if isFitted {
                let by = min(free.width / pixels.width, free.height / pixels.height)
                size = CGSize(width: pixels.width * by, height: pixels.height * by)
            } else {
                // One pixel there is one pixel here
                size = CGSize(width: pixels.width / density, height: pixels.height / density)
                below = size.width > free.width
                side = size.height > free.height - (below ? bar : 0)
                below = size.width > free.width - (side ? bar : 0)
                free = CGSize(width: max(free.width - (side ? bar : 0), 1), height: max(free.height - (below ? bar : 0), 1))
            }
        }
        sheet = CGSize(width: max(size.width, free.width), height: max(size.height, free.height))
        picture = CGRect(x: (sheet.width - size.width) / 2, y: (sheet.height - size.height) / 2, width: size.width, height: size.height)
        bars = (below, side)
    }
    /// As fractions of the picture; what is beside it comes to its edge.
    func nearest(_ p: CGPoint) -> (x: Double, y: Double) {
        guard picture.width > 0, picture.height > 0 else { return (0.5, 0.5) }
        return (min(max((p.x - picture.minX) / picture.width, 0), 1), min(max((p.y - picture.minY) / picture.height, 0), 1))
    }
    /// Nil beside the picture.
    func place(_ p: CGPoint) -> (x: Double, y: Double)? { picture.contains(p) ? nearest(p) : nil }
    static func == (a: Self, b: Self) -> Bool { a.sheet == b.sheet && a.picture == b.picture && a.bars == b.bars }
}

/// Keys that macOS or this app would keep, pressed together at the other computer.
struct SpecialKey: Equatable, Identifiable {
    let title: String, keys: [String]
    init(_ title: String, _ keys: String...) { (self.title, self.keys) = (title, keys) }
    var id: String { title }
    var inputs: [RemoteInput] { keys.map { .key($0, down: true) } + keys.reversed().map { .key($0, down: false) } }

    static func usual(_ system: String) -> [SpecialKey] {
        system == "mac"
            ? [.init("Command-Tab", "MetaLeft", "Tab"), .init("Command-Space", "MetaLeft", "Space"), .init("Control-Up Arrow (all windows)", "ControlLeft", "ArrowUp"), .init("Option-Command-Escape (force quit)", "AltLeft", "MetaLeft", "Escape")]
            : [.init("Ctrl+Alt+Del (where possible)", "ControlLeft", "AltLeft", "Delete"), .init("Alt+Tab", "AltLeft", "Tab"), .init("Alt+F4", "AltLeft", "F4"), .init(system == "windows" ? "Windows Key" : "Super Key", "MetaLeft"), .init("Print Screen", "PrintScreen"), .init("Insert", "Insert")]
    }
    static let single: [SpecialKey] = [.init("Escape", "Escape"), .init("Tab", "Tab"), .init("Ctrl", "ControlLeft"), .init("Alt", "AltLeft"), .init("Delete Forward", "Delete")]
    static let arrows: [SpecialKey] = [.init("Up", "ArrowUp"), .init("Down", "ArrowDown"), .init("Left", "ArrowLeft"), .init("Right", "ArrowRight"), .init("Home", "Home"), .init("End", "End"), .init("Page Up", "PageUp"), .init("Page Down", "PageDown")]
    static let functions: [SpecialKey] = (1...12).map { .init("F\($0)", "F\($0)") }
}
