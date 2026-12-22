import Foundation
import os

/// How good, how large and how often, from how long the viewer takes to answer.
struct Pace: Equatable {
    let askedQuality, askedFPS: Int
    private(set) var quality: Int, scale = 1.0, fps: Int
    private var best = 0.3, fast = 0, changed = ContinuousClock.Instant.now - .seconds(60)
    init(quality: Int, fps: Int) { (askedQuality, askedFPS, self.quality, self.fps) = (quality, fps, quality, fps) }

    /// Quality goes down first (to 35), then size (to 0.5), then rate (to 4); up again the other way round, and slowly.
    mutating func answered(sent: ContinuousClock.Instant, now: ContinuousClock.Instant) {
        // says nothing about the present way
        guard sent >= changed else { return }
        let took = (now - sent) / .seconds(1)
        best = min(best, took)
        if took > best + 0.25 {
            fast = 0
            if quality > 35 { quality = max(35, quality - 10) } else if scale > 0.5 { scale -= 0.25 } else if fps > 4 { fps = max(4, fps / 2) } else { return }
            changed = now
        } else if took < best + 0.1 {
            fast += 1
            guard fast >= 10, now - changed > .seconds(3) else { return }
            if fps < askedFPS { fps = min(askedFPS, fps * 2) } else if scale < 1 { scale += 0.25 } else if quality < askedQuality { quality = min(askedQuality, quality + 5) } else { return }
            fast = 0
            changed = now
        } else { fast = 0 }
    }
}

enum Parts {
    /// Joins what touches or lies close, so that few parts are left and little is sent twice. One whole part when most of it changed.
    static func plan(_ changes: [PixelRect], width: Int, height: Int, most: Int = 6) -> [PixelRect] {
        var all = changes
        while all.count > 1 {
            var best = (extra: Int.max, i: 0, j: 0)
            // many small changes: joining neighbours is enough and stays quick
            for i in all.indices { for j in all.indices.dropFirst(i + 1).prefix(all.count > 64 ? 1 : 64) {
                let extra = all[i].union(all[j]).area - all[i].area - all[j].area
                if extra < best.extra { best = (extra, i, j) }
            } }
            guard all.count > most || best.extra <= 64 * 64 else { break }
            all[best.i] = all[best.i].union(all[best.j])
            all.remove(at: best.j)
        }
        return all.reduce(0) { $0 + $1.area } * 10 > width * height * 6 ? [PixelRect(x: 0, y: 0, w: width, h: height)] : all
    }
    /// The size of a screen inside `side`, in even numbers.
    static func fit(_ s: ScreenInfo, side: Int, scale: Double) -> (Int, Int) {
        let f = min(1, Double(side) / Double(max(s.width, s.height))) * scale
        func even(_ v: Int) -> Int { min(max(Int((Double(v) * f / 2).rounded()) * 2, 16), 65534) }
        return (even(s.width), even(s.height))
    }
}

/// Sends pictures of one screen: never more than two unanswered, always the newest, only what changed.
actor Streamer {
    struct Wish: Equatable { let screen: ScreenInfo, index: Int, side, quality, fps: Int }
    private let source: any ScreenSource, limit: Double
    private let began = ContinuousClock.now
    private let send: @Sendable (Frame) -> Void
    private let newest = OSAllocatedUnfairLock<(shot: any Shot, screen: String)?>(initialState: nil)
    private var wish: Wish?, pace = Pace(quality: 60, fps: 15)
    private var running: CaptureSetup?, settling = false, settled: [CheckedContinuation<Void, Never>] = [], failed = false
    private var pending: (any Shot)?, last: (any Shot)?, whole = true
    private var number: UInt32 = 0, unanswered: [(number: UInt32, sent: ContinuousClock.Instant)] = []
    private var sentAt = ContinuousClock.now - .seconds(60), restarted = ContinuousClock.now - .seconds(60), timer: Task<Void, Never>?

    private var turn = 0

    init(_ source: any ScreenSource, limit: Double = Timing().capture, send: @escaping @Sendable (Frame) -> Void) { (self.source, self.limit, self.send) = (source, limit, send) }

    private var setup: CaptureSetup? {
        guard let w = wish, !failed else { return nil }
        let (width, height) = Parts.fit(w.screen, side: w.side, scale: pace.scale)
        return CaptureSetup(screen: w.screen.id, width: width, height: height, fps: pace.fps)
    }
    /// Shows this, or nothing. False when the source cannot. Of two that overtook each other the one with the higher `turn` counts.
    func show(_ w: Wish?, turn: Int = .max) async -> Bool {
        guard turn >= self.turn else { return true }
        self.turn = turn
        if w?.quality != wish?.quality || w?.fps != wish?.fps, let w { pace = Pace(quality: w.quality, fps: w.fps) }
        let other = w?.screen.id != wish?.screen.id
        wish = w
        failed = false
        whole = true
        // what stood still would not come again by itself
        pending = other ? nil : pending ?? last
        last = nil
        if w == nil { timer?.cancel(); timer = nil }
        await settle()
        pump()
        return !failed
    }
    /// The source stopped by itself. Tries once more, but not again and again.
    func restart() async -> Bool {
        running = nil
        whole = true
        failed = seconds(since: restarted) < 5
        restarted = .now
        await settle()
        return !failed
    }
    /// Starting and stopping take time; one at a time, until what runs is what is wanted now.
    /// Everybody waits until then: the source must be free when the next session begins. One that never answers is given up.
    private func settle() async {
        guard !settling else { return await withCheckedContinuation { settled.append($0) } }
        settling = true
        defer { settling = false; settled.forEach { $0.resume() }; settled = [] }
        while running != setup {
            let want = setup
            if let want {
                do {
                    try await within(limit) { [weak self, newest, source] in
                        try await source.start(want) { [weak self] shot in
                            let first = newest.withLock { n in defer { n = (shot, want.screen) }; return n == nil }
                            if first { Task { await self?.take() } }
                        }
                    }
                } catch { failed = true; await stop(); running = nil; continue }
            } else { await stop() }
            running = want
        }
    }
    private func stop() async { try? await within(limit) { [source] in await source.stop() } }
    private func take() {
        guard let new = newest.withLock({ n in defer { n = nil }; return n }), wish?.screen.id == new.screen else { return }
        pending = new.shot
        pump()
    }
    func seen(_ n: UInt32, at now: ContinuousClock.Instant) async {
        guard let i = unanswered.firstIndex(where: { $0.number == n }) else { return }
        pace.answered(sent: unanswered[i].sent, now: now)
        unanswered.removeFirst(i + 1)
        await settle()
        pump()
    }
    private func pump() {
        guard let w = wish, let setup, unanswered.count < 2, let shot = pending, shot.width == setup.width, shot.height == setup.height else { return }
        let wait = 1 / Double(pace.fps) - seconds(since: sentAt)
        if wait > 0.004 {
            if timer == nil { timer = Task { try? await Task.sleep(for: .seconds(wait)); if !Task.isCancelled { self.timer = nil; self.pump() } } }
            return
        }
        pending = nil
        var parts = [PixelRect(x: 0, y: 0, w: shot.width, h: shot.height)]
        if !whole, let last, last.width == shot.width, last.height == shot.height { parts = Parts.plan(shot.changes(since: last), width: shot.width, height: shot.height) }
        last = shot
        guard !parts.isEmpty else { return }
        let now = ContinuousClock.now
        let jpegs = parts.compactMap { p in shot.jpeg(p, quality: pace.quality).map { (p, $0) } }
        guard jpegs.count == parts.count, jpegs.allSatisfy({ $0.1.count + PictureHeader.size <= Frame.pictureLimit }) else { last = nil; whole = true; return }
        number &+= 1
        for (i, (p, jpeg)) in jpegs.enumerated() {
            let all = p.w == shot.width && p.h == shot.height
            send(.picture(PictureHeader(number: number, screen: UInt8(clamping: w.index), whole: all, last: i == jpegs.count - 1, width: UInt16(shot.width), height: UInt16(shot.height),
                                        x: UInt16(p.x), y: UInt16(p.y), w: UInt16(p.w), h: UInt16(p.h), ms: UInt32(clamping: Int(seconds(since: began) * 1000))), jpeg: jpeg))
        }
        whole = false
        sentAt = now
        unanswered.append((number, now))
    }
}
