import CoreGraphics
import Foundation
import ImageIO

/// Joins the parts that come into one picture, away from the main thread.
actor Canvas {
    enum Outcome { case more, shown(CGImage), lost }
    /// The header alone could ask for 17 GB.
    static let mostSide = 8192, mostPixels = 8192 * 4608
    static func takes(_ w: Int, _ h: Int) -> Bool { w <= mostSide && h <= mostSide && w * h <= mostPixels }

    private var context: CGContext?, screen: UInt8 = 0, number: UInt32 = 0, complete = true

    /// After `lost` everything is lost until a whole picture comes.
    func take(_ h: PictureHeader, _ jpeg: Data) -> Outcome {
        guard let c = place(h), let part = Self.image(jpeg, Int(h.w), Int(h.h)) else { context = nil; return .lost }
        c.draw(part, in: CGRect(x: Int(h.x), y: c.height - Int(h.y) - Int(h.h), width: Int(h.w), height: Int(h.h)))
        (number, complete) = (h.number, h.last)
        guard h.last else { return .more }
        return c.makeImage().map(Outcome.shown) ?? .lost
    }
    private func place(_ h: PictureHeader) -> CGContext? {
        let w = Int(h.width), height = Int(h.height), fits = context.map { $0.width == w && $0.height == height } ?? false
        guard h.whole else { return fits && h.screen == screen && h.number == (complete ? number &+ 1 : number) ? context : nil }
        screen = h.screen
        if fits { return context }
        guard Self.takes(w, height) else { return nil }
        context = CGContext(data: nil, width: w, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        context?.interpolationQuality = .none
        return context
    }
    /// Only a sound JPEG of just this size; its own size is looked at before it is unpacked.
    private static func image(_ d: Data, _ w: Int, _ h: Int) -> CGImage? {
        guard let s = CGImageSourceCreateWithData(d as CFData, nil), CGImageSourceGetType(s) as String? == "public.jpeg",
              let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any], p[kCGImagePropertyPixelWidth] as? Int == w, p[kCGImagePropertyPixelHeight] as? Int == h,
              let i = CGImageSourceCreateImageAtIndex(s, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary), CGImageSourceGetStatusAtIndex(s, 0) == .statusComplete else { return nil }
        return i
    }
}
