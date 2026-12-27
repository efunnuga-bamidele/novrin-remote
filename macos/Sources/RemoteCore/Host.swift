import Foundation
import Network
import NovrinKit

enum Refusal: String, Error {
    case unauthorized, wrongCode = "wrong_code", codeExpired = "code_expired", tooManyTries = "too_many_tries", notHome = "not_home_network", busy, noScreen = "no_screen_permission", trouble = "internal"
    var message: Message {
        let words = switch self {
        case .unauthorized: "This device is not paired with this computer any more. Pair it again."
        case .wrongCode: "This code is wrong. Look at the computer and type it again."
        case .codeExpired: "This code is not valid any more. Make a new one on the computer."
        case .tooManyTries: "There were too many wrong tries. Make a new code on the computer."
        case .notHome: "This computer only answers on the home network or its VPN."
        case .busy: "Another device is connected to this computer."
        case .noScreen: "This Mac may not record its screen yet. Allow it in System Settings, Privacy & Security."
        case .trouble: "Something went wrong on this computer."
        }
        return Message("error", ["code": .text(rawValue), "message": .text(words)])
    }
}

public struct Device: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var name: String
    public let kind: String
    public var rights: Set<Right>
    public let paired: Date
    public var lastSeen: Date?
    let tokenHash: String
}
/// One past connection: who, when, how long. Never what was done.
public struct PastConnection: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let name, kind: String
    /// Only to wake another computer; nothing was seen.
    public let onlyWake: Bool
    public let began: Date
    public var ended: Date?
    /// The id of the device. Lists of earlier versions do not have it.
    var device: String?
}
public struct WakeTarget: Codable, Sendable, Equatable { public let name, mac: String }
public struct OpenCode: Sendable, Equatable {
    public let code: String
    public let expires: Date
    public let links: [PairLink]
    public var shown: String { PairingCode.shown(code) }
    public init(code: String, expires: Date, links: [PairLink]) { (self.code, self.expires, self.links) = (code, expires, links) }
}

/// Lets paired devices see this computer. Off until its owner turns it on here.
public actor RemoteHost {
    public struct Status: Sendable, Equatable {
        public var isOn = false, port: Int?, problem: Problem?
        public var viewer: ConnectedViewer?, code: OpenCode?
        /// `anywhere`: the owner wants it. `meeting`: how it stands with the meeting point, nil while it is not used. `waiting`: in all rooms there are to wait in, also when there is none yet.
        public var anywhere = false, meeting: Meeting?
        public var devices: [Device] = [], past: [PastConnection] = [], wakeTargets: [WakeTarget] = []
        public init() {}
    }
    public enum Meeting: Sendable, Equatable { case calling, waiting, trouble(Problem) }
    /// What the computer around it has to offer.
    public struct Parts: Sendable {
        let screen: any ScreenSource, input: any InputSink, clipboard: any ClipboardSink, indicator: any Indicator, magic: any MagicSender
        /// Hardware addresses of the computers this Mac is paired with itself.
        let known: @Sendable () async -> [String]
        public init(screen: any ScreenSource, input: any InputSink, clipboard: any ClipboardSink, indicator: any Indicator, magic: any MagicSender, known: @escaping @Sendable () async -> [String]) {
            (self.screen, self.input, self.clipboard, self.indicator, self.magic, self.known) = (screen, input, clipboard, indicator, magic, known)
        }
    }
    /// Places for connections that did not say yet who they are.
    struct Room {
        let most: Int
        private var all: [Peer: Int] = [:]
        init(_ most: Int) { self.most = most }
        var count: Int { all.values.reduce(0, +) }
        mutating func enter(_ p: Peer) -> Bool {
            guard count < most, all[p, default: 0] < RemoteHost.mostOfOne else { return false }
            all[p, default: 0] += 1
            return true
        }
        mutating func leave(_ p: Peer) { if let n = all[p] { all[p] = n > 1 ? n - 1 : nil } }
    }
    private struct Kept: Codable, Sendable { var on = false, devices: [Device] = [], past: [PastConnection] = [], targets: [WakeTarget] = [], anywhere: Bool? }
    static let mostWaiting = 8, mostStrangers = 4, mostOfOne = 3, perSecond = 4, mostTries = 5, mostPast = 200, mostTargets = 32, mostHelping = 8, mostRooms = 16

    public nonisolated let updates: AsyncStream<Status>
    /// Files that could not be understood at the start. They were kept under these names, and the devices have to pair again.
    public nonisolated let damaged: [URL]
    private let publish: AsyncStream<Status>.Continuation
    private let store: JSONStore<Kept>, parts: Parts, name: String, port: Int, timing: Timing, onlyThisMac: Bool
    private let allows: @Sendable (Peer) -> Bool, caller: @Sendable (NWEndpoint) -> Peer?
    private var kept = Kept()
    private var identity: HostIdentity?, listener: NWListener?, problem: Problem?
    private var listening: Int? { didSet { meet() } }
    /// `wanted`: from `resume` or `turnOn` until `stop`. `failures`: since it listened last.
    private var wanted = false, failures = 0, retry: Task<Void, Never>?
    private var code: OpenCode? { didSet { meet() } }
    private var tries = 0, expiry: Task<Void, Never>?
    /// For devices that are elsewhere. `rooms` holds who waits for each paired one, by its id; `coded` waits for the one with the code.
    private var place: MeetingPoint?, secret: Secret?, lines = Lines(), rooms: [String: Waiter] = [:], coded: (code: String, waiter: Waiter)?, trouble: Problem?
    /// Callers that are not from home are only told so, and never take a place of the others.
    private(set) var waiting = Room(mostWaiting), strangers = Room(mostStrangers)
    private var helping = 0, helped: [UUID: (device: String, channel: Channel)] = [:], recent: [Peer: [ContinuousClock.Instant]] = [:], open: [ObjectIdentifier: Channel] = [:]
    private var current: HostSession?, viewer: ConnectedViewer?, lastWake: ContinuousClock.Instant?

    public init(folder: AppFolder, name: String, parts: Parts, port: Int = Address.usualPort) throws { try self.init(folder: folder, name: name, parts: parts, port: port, timing: Timing(), onlyThisMac: false) { $0.isHome } }
    /// To try things out: a free port that only this Mac itself can reach.
    public init(onlyThisMac folder: AppFolder, name: String, parts: Parts) throws { try self.init(folder: folder, name: name, parts: parts, port: 0, timing: Timing(), onlyThisMac: true) { $0.isHome } }
    init(folder: AppFolder, name: String, parts: Parts, port: Int, timing: Timing, onlyThisMac: Bool, allows: @escaping @Sendable (Peer) -> Bool, caller: @escaping @Sendable (NWEndpoint) -> Peer? = { Peer($0) }) throws {
        (updates, publish) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        store = JSONStore(folder: folder, name: "host.json")
        (self.parts, self.name, self.port, self.timing, self.onlyThisMac, self.allows, self.caller) = (parts, name, port, timing, onlyThisMac, allows, caller)
        var aside: [URL] = []
        switch try store.load() { case .value(let k): kept = k; case .damaged(let at): aside = [at]; case .missing: break }
        damaged = aside + [HostIdentity.setAsideDamaged(in: folder)].compactMap(\.self)
    }

    public var status: Status {
        var s = Status()
        (s.isOn, s.port, s.problem, s.viewer, s.code) = (kept.on, listening, problem, viewer, code.flatMap { $0.expires > .now ? $0 : nil })
        s.anywhere = kept.anywhere == true
        s.meeting = meeting
        (s.devices, s.past, s.wakeTargets) = (kept.devices, kept.past, kept.targets)
        return s
    }
    private func tell() { publish.yield(status) }
    /// What was decided holds at once, also when it cannot be written down.
    private func save() throws { defer { tell() }; do { try store.save(kept) } catch { throw Problem.notSaved } }

    // MARK: for the owner

    /// After the start of the app: listens only when the owner had turned it on.
    public func resume() { if kept.on { wanted = true; listen() }; tell() }
    public func turnOn() throws {
        let before = kept.on
        kept.on = true
        do { try save() } catch { kept.on = before; tell(); throw error }
        wanted = true
        listen()
        tell()
    }
    /// Written down first: ending a connection takes a moment, and the app may quit meanwhile.
    public func turnOff() async throws {
        kept.on = false
        let saved = Result { try save() }
        await stop()
        try saved.get()
    }
    /// After sleep and when the network changed: when it should listen but does not, it tries at once and not only after the next pause.
    public func again() {
        guard kept.on, wanted else { return }
        func isStuck(_ w: Waiter) -> Bool { if case .trouble = w.state { w.stop(); return true } else { return false } }
        rooms = rooms.filter { !isStuck($0.value) }
        if let c = coded, isStuck(c.waiter) { coded = nil }
        meet()
        guard listener == nil else { return }
        failures = 0
        listen()
        tell()
    }
    /// Ends everything but stays turned on for next time. Has to be waited for before the app quits.
    public func stop() async {
        listener?.cancel()
        retry?.cancel()
        (listener, listening, code, problem, retry, wanted, failures) = (nil, nil, nil, nil, nil, false, 0)
        tell()
        // who is elsewhere still hears why; turned on again meanwhile, it has new lines
        let old = lines
        lines = Lines()
        await current?.end("off")
        old.stop()
        open.values.forEach { $0.cancel() }
        tell()
    }
    public func disconnect() async { await current?.end("disconnected") }
    public func newCode() throws -> OpenCode {
        guard let identity, let listening else { throw Problem.notAllowed }
        let new = PairingCode.make(waitsAnywhere ? PairingCode.long : PairingCode.short)
        let c = OpenCode(code: new, expires: .now + timing.codeLives, links: (onlyThisMac ? ["127.0.0.1"] : OwnNetwork.addresses()).compactMap { Address(host: $0, port: listening) }.map { PairLink(address: $0, fingerprint: identity.fingerprint, code: new) })
        (code, tries) = (c, 0)
        expiry?.cancel()
        expiry = Task { [weak self, timing] in try? await Task.sleep(for: .seconds(timing.codeLives)); if !Task.isCancelled { await self?.expired(new) } }
        tell()
        return c
    }
    private func expired(_ old: String) { if code?.code == old { cancelCode() } }
    public func cancelCode() { code = nil; tell() }
    public func set(_ rights: Set<Right>, for id: String) async throws {
        guard let i = kept.devices.firstIndex(where: { $0.id == id }) else { return }
        kept.devices[i].rights = rights
        let saved = Result { try save() }
        if current?.deviceID == id { await current?.set(rights) }
        try saved.get()
    }
    public func remove(_ id: String) async throws {
        kept.devices.removeAll { $0.id == id }
        meet()
        let saved = Result { try save() }, room = secret.map { Secret(of: $0, device: id).room }, lines = lines
        if let room { lines.close(room, joined: false) }
        // whoever is still there hears why, before its lines are cut
        await withTaskGroup { g in
            for h in helped.values where h.device == id { g.addTask { await h.channel.finish(Message("bye", ["why": "removed"])) } }
            if let current, current.deviceID == id { g.addTask { await current.end("removed") } }
        }
        if let room { lines.close(room, joined: true) }
        try saved.get()
    }
    public func removeTarget(_ mac: String) throws { kept.targets.removeAll { $0.mac == mac }; try save() }
    public func send(clipboard text: String) async throws { try await current?.send(clipboard: text) }

    // MARK: from anywhere

    /// Off until the owner turns it on. A code that is shown belongs to the way it was before.
    public func set(anywhere on: Bool) throws {
        let before = kept.anywhere
        kept.anywhere = on
        do { try save() } catch {
            // off holds at once, on only when it can be kept
            if on { kept.anywhere = before; tell(); throw error }
            (code, trouble) = (nil, nil)
            throw error
        }
        code = nil
        tell()
    }
    /// The meeting point the owner chose. It is kept by `Computers`, because both roles use it.
    public func use(_ new: MeetingPoint?) {
        guard new != place else { return }
        leaveRooms()
        cutLines()
        place = new
        code = nil
        tell()
    }
    private var waitsAnywhere: Bool { kept.anywhere == true && place != nil }
    /// Waits in the rooms while it is on and listening, and nowhere otherwise.
    private func meet() {
        trouble = nil
        guard kept.anywhere == true else { leaveRooms(); return cutLines() }
        guard let port = listening else { return leaveRooms() }
        guard let place else { trouble = .noMeetingPoint; return }
        do { secret = try secret ?? Secret.own(in: store.folder) } catch { trouble = .notSaved }
        func wait(in s: Secret) -> Waiter { Waiter(place, s, port: port, lines: lines, timing: timing) { [weak self] in Task { await self?.tell() } } }
        if let secret {
            let wanted = Set(kept.devices.sorted { ($0.lastSeen ?? $0.paired) > ($1.lastSeen ?? $1.paired) }.prefix(Self.mostRooms).map(\.id))
            rooms = rooms.filter { id, w in if !wanted.contains(id) { w.stop() }; return wanted.contains(id) }
            for id in wanted where rooms[id] == nil { rooms[id] = wait(in: Secret(of: secret, device: id)) }
        }
        guard coded?.code != code?.code else { return }
        coded?.waiter.stop()
        coded = code.flatMap { c in PairingCode.worksAlone(c.code) ? (c.code, wait(in: Secret(code: c.code))) : nil }
    }
    private var meeting: Meeting? {
        if let trouble { return .trouble(trouble) }
        guard waitsAnywhere, listening != nil else { return nil }
        let all = (rooms.values + [coded?.waiter].compactMap(\.self)).map(\.state)
        let problems = all.compactMap { if case .trouble(let p) = $0 { p } else { nil } }
        if let p = problems.first(where: { $0 == .meetingRefused }) ?? problems.first { return .trouble(p) }
        return all.contains(.calling) ? .calling : .waiting
    }
    /// A device that was just paired may call at once, so somebody has to wait for it by then; but it does not wait long for that.
    private func waits(for id: String) async {
        let began = ContinuousClock.now
        while rooms[id]?.state == .calling, seconds(since: began) < 2 { try? await Task.sleep(for: .milliseconds(20)) }
    }
    private func leaveRooms() { rooms.values.forEach { $0.stop() }; coded?.waiter.stop(); (rooms, coded) = ([:], nil) }
    private func cutLines() { lines.stop(); lines = Lines() }
    /// What devices keep for the time when they are elsewhere.
    private func whereabouts(_ id: String) -> Json { waitsAnywhere ? secret.flatMap { s in place.flatMap { Anywhere(relay: $0.relay, room: Secret(of: s, device: id).room)?.json } } ?? .null : .null }

    // MARK: listening

    private func listen() {
        retry?.cancel()
        retry = nil
        guard listener == nil else { return }
        do {
            let me = try identity ?? HostIdentity.load(from: store.folder)
            identity = me
            let p = Channel.hosting(me), port = NWEndpoint.Port(rawValue: UInt16(self.port))!
            if onlyThisMac { p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port) }
            let l = onlyThisMac ? try NWListener(using: p) : try NWListener(using: p, on: port)
            l.newConnectionHandler = { [weak self] c in Task { if let self { await self.came(c) } else { c.cancel() } } }
            l.stateUpdateHandler = { [weak self, weak l] s in Task { if let l { await self?.listener(l, s) } } }
            listener = l
            l.start(queue: DispatchQueue(label: "org.novrin.remote.listener"))
        } catch { failed(error is NWError ? Self.why(error) : error as? Problem ?? .certificate) }
    }
    static func why(_ e: any Error) -> Problem { if case .posix(.EADDRINUSE) = e as? NWError { .portTaken } else { .cannotListen } }
    /// Tries again for as long as the owner wants it.
    private func failed(_ p: Problem) {
        problem = p
        let pause = timing.listenAgain[min(failures, timing.listenAgain.count - 1)]
        failures += 1
        retry = Task { [weak self] in try? await Task.sleep(for: .seconds(pause)); if !Task.isCancelled { await self?.retried() } }
    }
    private func retried() { if kept.on, wanted, listener == nil { listen(); tell() } }
    private func listener(_ l: NWListener, _ s: NWListener.State) {
        guard l === listener else { return }
        switch s {
        case .ready: (listening, problem, failures) = (l.port.map { Int($0.rawValue) }, nil, 0)
        case .failed(let e), .waiting(let e):
            l.cancel()
            (listener, listening) = (nil, nil)
            failed(Self.why(e))
        default: return
        }
        tell()
    }

    private func came(_ c: NWConnection) async {
        let now = ContinuousClock.now
        recent = recent.compactMapValues { t in let left = t.filter { now - $0 < .seconds(1) }; return left.isEmpty ? nil : left }
        guard listener != nil, let peer = caller(c.endpoint), recent[peer, default: []].count < Self.perSecond else { return c.cancel() }
        let isHome = allows(peer)
        guard isHome ? waiting.enter(peer) : strangers.enter(peer) else { return c.cancel() }
        recent[peer, default: []].append(now)
        let channel = Channel(c, FrameReader(total: 4096)), id = ObjectIdentifier(channel)
        open[id] = channel
        let late = channel.cancel(after: peer.bytes == [127, 0, 0, 1] ? max(timing.beforeWelcome, timing.far) : timing.beforeWelcome)
        var counted = true
        /// From now on it is no longer one of the unknown ones.
        func known() { if counted { counted = false; if isHome { waiting.leave(peer) } else { strangers.leave(peer) }; late.cancel() } }
        defer { known(); open[id] = nil }
        do {
            try await channel.start()
            guard isHome else { throw Refusal.notHome }
            while true {
                let m = try await channel.nextMessage()
                switch m.t {
                case "pair":
                    let answer = try pair(m)
                    if let id = answer["device_id"]?.text { await waits(for: id) }
                    return await channel.finish(answer)
                case "hello":
                    guard let token = m["token"]?.text, let i = kept.devices.firstIndex(where: { same($0.tokenHash, sha256(Data(token.utf8))) }) else { throw Refusal.unauthorized }
                    let device = kept.devices[i]
                    kept.devices[i].lastSeen = .now
                    meet()
                    if m["for"]?.text == "wake" {
                        guard helping < Self.mostHelping else { throw Refusal.busy }
                        helping += 1
                        defer { helping -= 1 }
                        known()
                        return await help(channel, device)
                    }
                    return try await see(channel, device, m, known)
                case "bye": return channel.cancel()
                default: continue
                }
            }
        } catch let r as Refusal { await channel.finish(r.message) } catch { channel.cancel() }
    }

    /// Nothing waits in here, so tries at the same time are counted one by one.
    private func pair(_ m: Message) throws -> Message {
        guard let open = code, open.expires > .now, let identity else { code = nil; throw Refusal.codeExpired }
        guard tries < Self.mostTries else { throw Refusal.tooManyTries }
        guard let given = m["name"]?.text, let proof = m["proof"]?.text, same(proof, Proof.viewer(code: open.code, fingerprint: identity.fingerprint, name: given)) else { tries += 1; throw Refusal.wrongCode }
        code = nil
        let token = Token.make(), kind = m["kind"]?.text ?? ""
        let device = Device(id: UUID().uuidString.lowercased(), name: cleaned(given, or: "Device"), kind: ["mac", "windows", "linux", "android"].contains(kind) ? kind : "other", rights: [.see, .control], paired: .now, tokenHash: sha256(Data(token.utf8)))
        kept.devices.append(device)
        do { try save() } catch { kept.devices.removeLast(); throw Refusal.trouble }
        meet()
        return Message("paired", ["token": .text(token), "device_id": .text(device.id), "host_name": .text(name), "system": "mac", "mac": .texts(OwnNetwork.macs()), "anywhere": whereabouts(device.id), "proof": .text(Proof.host(code: open.code, fingerprint: identity.fingerprint, token: token))])
    }
    private func welcome(_ id: String) -> Message { Message("welcome", ["host_name": .text(name), "system": "mac", "mac": .texts(OwnNetwork.macs()), "anywhere": whereabouts(id)]) }

    private func see(_ channel: Channel, _ device: Device, _ hello: Message, _ known: () -> Void) async throws {
        let screens = await parts.screen.screens()
        let new = HostSession(channel, device: device.id, rights: kept.devices.first { $0.id == device.id }?.rights ?? [], side: min(max(hello["max_side"]?.int ?? 2560, 160), 8192), screens: screens, screen: parts.screen, input: parts.input, clipboard: parts.clipboard, timing: timing) { [weak self] m, c in await self?.wake(m, c, device.id) }
        // the same device again is one whose line broke
        while let old = current {
            guard old.deviceID == device.id || hello["take_over"]?.bool == true else { throw Refusal.busy }
            await old.end("taken_over")
            if current === old { current = nil }
        }
        // the owner may remove it, or change its rights, during every wait: after the last one everything still has to be so
        var given: Set<Right>?
        while true {
            guard listener != nil, let now = kept.devices.first(where: { $0.id == device.id }) else { throw Refusal.unauthorized }
            guard current == nil else { throw Refusal.busy }
            if given == now.rights { break }
            given = now.rights
            await new.start(with: now.rights)
        }
        current = new
        let v = ConnectedViewer(deviceID: device.id, name: device.name, kind: device.kind, since: .now)
        viewer = v
        guard await parts.indicator.show(v) else {
            if current === new { (current, viewer) = (nil, nil) }
            await new.abandon()
            throw Refusal.trouble
        }
        known()
        let id = began(device, onlyWake: false)
        await new.run(welcome(device.id))
        if current === new { current = nil }
        if current == nil {
            viewer = nil
            await parts.indicator.hide()
            // somebody may have come while it was being hidden
            if let viewer, !(await parts.indicator.show(viewer)) { await current?.end("disconnected") }
        }
        ended(id)
    }
    private func began(_ d: Device, onlyWake: Bool) -> UUID {
        let p = PastConnection(id: UUID(), name: d.name, kind: d.kind, onlyWake: onlyWake, began: .now, device: d.id)
        // or a device that wakes others often would push everybody else out of the list
        if onlyWake { kept.past.removeAll { $0.onlyWake && $0.ended != nil && $0.device == d.id } }
        kept.past = Array(([p] + kept.past).prefix(Self.mostPast))
        try? save()
        return p.id
    }
    private func ended(_ id: UUID) {
        if let i = kept.past.firstIndex(where: { $0.id == id }) { kept.past[i].ended = .now }
        try? save()
    }

    // MARK: waking others

    /// It may have been removed while its line was open.
    private func isKnown(_ device: String) -> Bool { kept.devices.contains { $0.id == device } }
    private func help(_ channel: Channel, _ device: Device) async {
        let id = began(device, onlyWake: true)
        helped[id] = (device.id, channel)
        defer { helped[id] = nil }
        channel.reading { $0.total = nil }
        channel.send(welcome(device.id).adding(["rights": [], "screens": [], "state": "open"]))
        let alive = Task { [timing] in await channel.keepAlive(timing); channel.cancel() }
        while let m = try? await channel.nextMessage(), m.t != "bye" { await wake(m, channel, device.id) }
        alive.cancel()
        channel.cancel()
        ended(id)
    }
    private func wake(_ m: Message, _ channel: Channel, _ device: String) async {
        guard isKnown(device), let mac = m["mac"]?.text.flatMap(MagicPacket.normalise) else { return }
        if m.t == "remember" {
            var all = kept.targets.filter { $0.mac != mac }
            guard all.count < Self.mostTargets else { return channel.send(Refusal.trouble.message) }
            all.append(WakeTarget(name: cleaned(m["name"]?.text ?? "", or: mac), mac: mac))
            kept.targets = all
            do { try save() } catch { return channel.send(Refusal.trouble.message) }
            channel.send(Message("remembered"))
        } else if m.t == "wake" {
            let mine = await parts.known().compactMap(MagicPacket.normalise)
            guard isKnown(device) else { return }
            guard mine.contains(mac) || kept.targets.contains(where: { $0.mac == mac }) else { return channel.send(Refusal.unauthorized.message) }
            guard lastWake.map({ seconds(since: $0) >= timing.wakePause }) ?? true, let packet = MagicPacket.make(mac) else { return channel.send(Refusal.busy.message) }
            lastWake = .now
            channel.send(parts.magic.send(packet) > 0 ? Message("woken") : Refusal.trouble.message)
        }
    }
}
