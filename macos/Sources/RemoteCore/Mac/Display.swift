import CoreGraphics

/// One screen in the space of all screens: points, from the top left corner of the main one, so others may lie at negative places.
struct Display: Sendable, Equatable {
    let id: UInt32, bounds: CGRect, scale: Double, main: Bool

    /// Never outside this screen: a hair further would already be the next one.
    func point(_ x: Double, _ y: Double) -> CGPoint {
        func place(_ f: Double, _ from: Double, _ size: Double) -> Double { min(max(from + f * size, from), from + size - 1 / scale) }
        return CGPoint(x: place(x, bounds.minX, bounds.width), y: place(y, bounds.minY, bounds.height))
    }
    /// The main one first, then from left to right. Two of the same name get numbers.
    static func list(_ all: [Display], names: [UInt32: String]) -> [ScreenInfo] {
        var used: [String: Int] = [:]
        return all.sorted { ($0.main ? 0 : 1, $0.bounds.minX, $0.bounds.minY, $0.id) < ($1.main ? 0 : 1, $1.bounds.minX, $1.bounds.minY, $1.id) }.enumerated().map { i, d in
            let name = cleaned(names[d.id] ?? "", or: "Screen \(i + 1)")
            used[name, default: 0] += 1
            return ScreenInfo(id: String(d.id), name: used[name] == 1 ? name : "\(name) (\(used[name]!))", width: Int((d.bounds.width * d.scale).rounded()), height: Int((d.bounds.height * d.scale).rounded()), main: d.main)
        }
    }
}
