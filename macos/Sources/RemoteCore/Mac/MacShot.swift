import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One picture as it came from the system (BGRA). Nobody writes to it any more, so it may be read from anywhere.
struct MacShot: Shot, @unchecked Sendable {
    static let tile = 32
    let buffer: CVPixelBuffer
    var width: Int { CVPixelBufferGetWidth(buffer) }
    var height: Int { CVPixelBufferGetHeight(buffer) }

    private func reading<T>(_ use: (UnsafeRawPointer, Int) -> T?) -> T? {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        return CVPixelBufferGetBaseAddress(buffer).flatMap { use($0, CVPixelBufferGetBytesPerRow(buffer)) }
    }
    /// Against the picture that was sent last, however many were dropped in between.
    func changes(since earlier: any Shot) -> [PixelRect] {
        let all = [PixelRect(x: 0, y: 0, w: width, h: height)]
        guard let old = earlier as? MacShot, old.width == width, old.height == height else { return all }
        if old.buffer === buffer { return [] }
        return reading { a, rowA in old.reading { b, rowB in Self.compare(a, rowA, b, rowB, width, height) } } ?? all
    }
    private static func compare(_ a: UnsafeRawPointer, _ rowA: Int, _ b: UnsafeRawPointer, _ rowB: Int, _ width: Int, _ height: Int) -> [PixelRect] {
        var done: [PixelRect] = [], growing: [PixelRect] = []
        for top in stride(from: 0, to: height, by: tile) {
            let h = min(tile, height - top)
            var changed = [Bool](repeating: false, count: (width + tile - 1) / tile)
            for y in top..<top + h where memcmp(a + y * rowA, b + y * rowB, width * 4) != 0 {
                for i in changed.indices where !changed[i] {
                    let x = i * tile
                    changed[i] = memcmp(a + y * rowA + x * 4, b + y * rowB + x * 4, min(tile, width - x) * 4) != 0
                }
            }
            var row: [PixelRect] = []
            for i in changed.indices where changed[i] {
                let x = i * tile, w = min(tile, width - x)
                if let l = row.last, l.x + l.w == x { row[row.count - 1].w += w } else { row.append(PixelRect(x: x, y: top, w: w, h: h)) }
            }
            // goes on below what is just as wide
            for i in row.indices { if let g = growing.first(where: { $0.x == row[i].x && $0.w == row[i].w }) { row[i] = g.union(row[i]) } }
            done += growing.filter { g in !row.contains { $0.x == g.x && $0.w == g.w } }
            growing = row
        }
        return done + growing
    }
    func jpeg(_ part: PixelRect, quality: Int) -> Data? { jpeg(part, quality: quality, limit: Frame.pictureLimit - PictureHeader.size) }
    /// Worse rather than too long.
    func jpeg(_ p: PixelRect, quality: Int, limit: Int) -> Data? {
        guard p.w > 0, p.h > 0, p.x >= 0, p.y >= 0, p.x + p.w <= width, p.y + p.h <= height else { return nil }
        let image: CGImage? = reading { base, row in
            CGContext(data: UnsafeMutableRawPointer(mutating: base + p.y * row + p.x * 4), width: p.w, height: p.h, bitsPerComponent: 8, bytesPerRow: row, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?.makeImage()
        }
        guard let image else { return nil }
        for q in [quality, quality * 2 / 3, quality / 3, 5] {
            let out = NSMutableData()
            guard let to = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(to, image, [kCGImageDestinationLossyCompressionQuality: Double(q) / 100] as CFDictionary)
            guard CGImageDestinationFinalize(to) else { return nil }
            if out.length <= limit { return out as Data }
        }
        return nil
    }
}
