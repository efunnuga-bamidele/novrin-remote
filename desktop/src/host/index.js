// The host: off until its owner turns it on, one viewer at a time, and never without the sign that somebody is watching.
"use strict";
const { EventEmitter } = require("node:events");
const path = require("node:path");
const { openIdentity } = require("./certificate");
const { allowed, openBook } = require("./book");
const { createDoor } = require("./door");
const { createPairing } = require("./pairing");
const { Session, publicScreen } = require("./session");
const { codeSecret, deviceSecret, openSecret, roomOf } = require("../meeting/address");
const { Waiting } = require("../meeting/waiting");
const { PORT, makeLink } = require("../protocol/links");
const { ownAddresses, ownMacs } = require("../protocol/networks");
const { LONG, hostProof, isName } = require("../protocol/proofs");
const { normaliseMac, sendWake } = require("../protocol/wake");
const { Trouble } = require("../trouble");

const KINDS = ["mac", "windows", "linux", "android"], WAKE_LINES = 8, ROOMS = 16, JOINING = 2000;
const ANYWHERE = {
  calling: "Calling the meeting point…", waiting: "On. Your paired devices can reach this computer from any place.",
  lost: new Trouble("meeting").message, refused: new Trouble("locked_out").message,
};
const SYSTEM = { win32: "windows", linux: "linux", darwin: "mac" };

/**
 * Needed: `folder` for its files, `name` of this computer, `source` and `sink` (see session.js), `clipboard`, `act(name)`, and
 * `sign`: { show({ name, kind, since }), hide() }, the visible sign. If it cannot be shown, nobody gets in.
 * `lock`: { locked(), unknown, on("change") }, and start() (fulfilled once it was asked) and stop() where it has to be asked for. `refusal`: why this computer cannot be shown at all, or null. `knownMacs()`: cards of the computers this one is paired with. `meeting`: the address of the meeting point (see meeting/address.js). The rest is for tests.
 * Events: "change" (something in state() is new), "paired" (device), "trouble" (Error).
 */
class Host extends EventEmitter {
  #book = null; #identity = null; #pairing = null; #door = null; #port = null; #session = null; #ended = null; #options; #wakes = new Set(); #lastWake = -Infinity; #turning = Promise.resolve(); #waiting; #secret = null; #expiry = null;

  constructor(options) {
    super();
    if (typeof options.sign?.show !== "function" || typeof options.sign.hide !== "function") throw new TypeError("A host needs a visible sign");
    this.#options = { port: PORT, system: SYSTEM[process.platform], knownMacs: () => [], interfaces: undefined, wake: sendWake, now: Date.now, meeting: { relay: null, key: "" }, ...options };
    this.#waiting = new Waiting(options.meetingTimes);
    this.#waiting.on("change", () => this.emit("change"));
    try { this.#load(); } catch { /* start() and turnOn() try again and tell it */ }
    options.source.on?.("screens", () => this.#session?.screensChanged());
    options.sink.on?.("local", () => this.#session?.local());
    options.sink.on?.("change", () => { this.#session?.inputChanged(); this.emit("change"); });
    options.lock?.on("change", () => { this.#session?.setLocked(options.lock.locked()); if (this.#door) this.emit("change"); });
  }

  /* ---------------- for the window ---------------- */

  /** Everything the window shows; no token, no hash, no key. */
  state() {
    const { name, sink } = this.#options, book = this.#book, code = this.#door && this.#pairing.current(), addresses = ownAddresses(this.#options.interfaces);
    return {
      on: this.#door !== null, wanted: book?.on === true, name, port: this.#port, fingerprint: this.#identity?.fingerprint ?? null, addresses,
      pairing: code && { ...code, links: addresses.map((host) => ({ address: host, link: makeLink({ host, port: this.#port, fingerprint: this.#identity.fingerprint, code: code.code }) })) },
      anywhere: this.#anywhere(),
      devices: book?.devices() ?? [], connected: this.#session && { ...this.#session.device, since: this.#session.since },
      connections: book?.past() ?? [], cards: book?.cards() ?? [], input: sink.state?.() ?? { ready: true, localWins: false, problem: null },
      lockUnknown: this.#door !== null && this.#options.lock?.unknown === true,
    };
  }
  /** Goes on as it was when the app was closed. */
  async start() { this.#load(); if (this.#book.on) await this.turnOn(); }
  turnOn() { return this.#turn(async () => { await this.#open(); this.#book.on = true; }); }
  turnOff() {
    return this.#turn(async () => {
      const shutting = this.#shut(); // the door is shut and everybody is gone before anything is written down
      try { this.#load(); this.#book.on = false; } finally { await shutting; }
    });
  }
  /** The app quits; the switch stays as it is. */
  close() { return this.#turn(() => this.#shut()); }
  startPairing() {
    if (!this.#door) throw new Trouble("off");
    this.#pairing.start(this.#book.anywhere ? LONG : undefined);
    this.#meet();
    this.emit("change");
    return this.state().pairing;
  }
  /** Whether paired devices, and whoever has the code, may come through the meeting point. Off: they are gone at once. */
  setAnywhere(on) {
    this.#load();
    if (on && !this.#door) throw new Trouble("off");
    if (on && !this.#options.meeting.relay) throw new Trouble("no_meeting");
    if (on) this.#keepSecret();
    this.#pairing.stop(); // the next code has another length
    if (!on && this.#session && this.#waiting.has(this.#session.port)) this.#session.end("disconnected");
    if (!on) this.#waiting.close();
    try { this.#book.anywhere = on; } finally { this.#meet(); this.emit("change"); }
  }
  /** The address of the meeting point is another one. */
  meetingChanged() { this.#waiting.close(); this.#meet(); this.emit("change"); }
  stopPairing() { this.#pairing?.stop(); this.#meet(); this.emit("change"); }
  setRights(id, rights) {
    this.#load();
    if (this.#session?.device.id === id) this.#session.setRights(allowed(rights));
    this.#book.setRights(id, rights);
    this.emit("change");
  }
  removeDevice(id) {
    this.#load();
    if (this.#session?.device.id === id) this.#session.end("removed");
    for (const line of this.#wakes) if (line.device === id) line.end({ t: "bye", why: "removed" });
    this.#book.remove(id);
    if (this.#secret) this.#waiting.leave(deviceSecret(this.#secret, id));
    this.#meet(); // another one may have its place
    this.emit("change");
  }
  forgetCard(mac) { this.#load(); this.#book.forgetCard(mac); this.emit("change"); }
  disconnect() { this.#session?.end("disconnected"); }
  /** Only after the person at this computer pressed the button. */
  sendClipboard() { this.#session?.sendClipboard(); }

  /* ---------------- the meeting point ---------------- */

  #keepSecret() {
    try { this.#secret ??= openSecret(path.join(this.#options.folder, "room.json")); } catch (cause) { throw new Trouble("files", "The room for the meeting point could not be saved. Is the disk full, or the folder of this app locked?", { cause }); }
  }
  /** Waits in the rooms that belong to the state of things: those of the devices seen last, and the one of the code while it is shown. */
  #meet() {
    clearTimeout(this.#expiry);
    const { meeting: { relay, key }, now } = this.#options, code = this.#door && this.#pairing.current();
    if (code) this.#expiry = setTimeout(() => { this.#meet(); this.emit("change"); }, Math.max(0, code.expires - now()) + 50).unref();
    if (!this.#door || !this.#book.anywhere || !relay || !this.#secret) return this.#waiting.close();
    const last = ({ seen, paired }) => seen ?? paired, devices = this.#book.devices().sort((a, b) => last(b) - last(a)).slice(0, ROOMS);
    this.#waiting.wait({ relay, key, port: this.#port }, [...devices.map(({ id }) => deviceSecret(this.#secret, id)), ...(code?.code.length === LONG ? [codeSecret(code.code)] : [])]);
  }
  #anywhere() {
    const on = this.#book?.anywhere === true, state = this.#waiting.state();
    return { on, state, words: state && ANYWHERE[state] };
  }
  /** What this paired device keeps of it. */
  #told(id) { const { relay } = this.#options.meeting; return this.#book.anywhere && relay && this.#secret ? { relay, room: roomOf(deviceSecret(this.#secret, id)) } : null; }

  #turn(what) { const done = this.#turning.then(what); this.#turning = done.catch(() => {}); return done.finally(() => this.emit("change")); }
  /** What is kept, and the certificate. A file that cannot be read now is not a missing one: nothing new is made in its place. */
  #load() {
    if (this.#book) return;
    const { folder, now } = this.#options;
    try {
      const identity = openIdentity(path.join(folder, "identity.json")), book = openBook(folder, { now, trouble: (error) => this.emit("trouble", error) });
      this.#identity = identity;
      this.#pairing = createPairing({ fingerprint: identity.fingerprint, now });
      this.#book = book;
    } catch (cause) {
      throw new Trouble("files", "The files of this app cannot be opened, so your devices cannot get in. Another program may be using them, the disk may be full, or their folder may be locked. Turn this on again after that is mended.", { cause });
    }
  }
  async #open() {
    if (this.#door) return;
    if (this.#options.refusal) throw new Trouble("off", this.#options.refusal);
    this.#load();
    const { port, bind, limits, times, peerOf, source, sink, lock } = this.#options;
    await lock?.start?.(); // before anybody can get in
    const door = createDoor({ identity: this.#identity, limits, times, peerOf, greet: (line) => this.#greet(line) });
    try { this.#port = await door.listen(port, bind); } catch (error) {
      lock?.stop?.();
      if (!["EADDRINUSE", "EACCES"].includes(error.code)) throw error; // Windows says EACCES when another program keeps the port to itself
      throw new Trouble("port", `Port ${port} is already in use on this computer, so your devices cannot get in. Most likely Novrin Remote is already running here for another person who is signed in. Quit it there, or restart this computer, and turn this on again.`, { cause: error });
    }
    this.#door = door;
    if (this.#book.anywhere) try { this.#keepSecret(); } catch (error) { this.emit("trouble", error); }
    this.#meet();
    // Where the system asks at the computer (Wayland), it asks now, while the owner is there. A "no" is told to the viewer later.
    source.prepare?.().catch((error) => this.emit("trouble", error));
    sink.start?.();
  }
  async #shut() {
    const door = this.#door;
    this.#door = this.#port = null;
    this.#pairing?.stop();
    let closed;
    try {
      this.#meet();
      this.#session?.end("off");
      for (const line of this.#wakes) line.end({ t: "bye", why: "off" });
    } finally {
      this.#options.sign.hide();
      closed = door?.close();
    }
    await closed;
    this.#options.source.close?.();
    this.#options.sink.stop?.();
    this.#options.lock?.stop?.();
  }

  /* ---------------- for the ones who call ---------------- */

  #greet(line) {
    let answered = false;
    line.on("message", (message) => {
      if (!this.#door) return line.cut();
      if (answered || !["pair", "hello"].includes(message.t)) return;
      answered = true;
      try {
        if (message.v !== 1) throw new Trouble("internal", "This version of Novrin Remote is too old or too new for the other one.");
        if (message.t === "pair") this.#pair(line, message); else this.#hello(line, message);
      } catch (error) {
        const known = error instanceof Trouble;
        line.end({ t: "error", code: known ? error.kind : "internal", message: known ? error.message : new Trouble("internal").message });
        if (!known) this.emit("trouble", error);
      }
    });
  }
  #pair(line, { name, kind, proof }) {
    if (!isName(name) || !KINDS.includes(kind)) throw new Trouble("internal", "This device did not tell a proper name.");
    let code;
    try { code = this.#pairing.use(name, proof); } finally { this.#meet(); this.emit("change"); }
    const { id, token } = this.#book.add({ name, kind }), { fingerprint } = this.#identity;
    this.#meet();
    const tell = () => line.end({ t: "paired", token, device_id: id, ...this.#self(id), proof: hostProof({ code, fingerprint, token }) });
    // Who came through the meeting point comes back that way, maybe at once: its room waits before it hears of it.
    if (this.#waiting.has(line.port)) this.#waiting.settled(deviceSecret(this.#secret, id), JOINING).then(tell); else tell();
    this.emit("paired", { id, name, kind });
    this.emit("change");
  }
  #self(id) { return { host_name: this.#options.name, system: this.#options.system, mac: ownMacs(this.#options.interfaces), anywhere: this.#told(id) }; }

  #hello(line, hello) {
    const device = this.#book.byToken(hello.token);
    if (!device) throw new Trouble("unauthorized");
    if (hello.for === "wake") return this.#helper(line, device);
    if (Array.isArray(hello.codecs) && !hello.codecs.includes("jpeg")) throw new Trouble("internal", "This device cannot show the pictures of this computer.");
    const old = this.#session, { source, sink, clipboard, act, lock, sign } = this.#options, locked = lock?.locked() === true;
    if (old && old.device.id !== device.id && hello.take_over !== true) throw new Trouble("busy");
    old?.end("taken_over");
    const session = new Session({ line, device, hello, source, sink, clipboard, locked, act: (name) => this.#act(session, name, act) });
    session.port = line.port;
    this.#session = session;
    session.on("end", () => this.#over(session));
    session.on("trouble", (error) => this.emit("trouble", error));
    session.on("other", (message) => this.#wakeMessage(line, message));
    this.#ended = this.#book.connected(device, "session");
    this.#meet(); // it is the one seen last now
    this.emit("change");
    // The sign comes first. Until it is on the screen this device hears nothing, sees nothing and moves nothing.
    // It may be over before that: then there is nobody to show, and a sign that came too late goes away again.
    Promise.resolve().then(() => (session.over ? null : sign.show({ ...session.device, since: session.since }))).then(() => {
      if (session.over) { if (!this.#session) sign.hide(); return; }
      sink.start?.();
      session.begin();
      line.welcomed();
      line.send({ t: "welcome", ...this.#self(device.id), rights: [...device.rights], screens: source.screens().map(publicScreen), ...session.condition() });
      this.emit("change");
    }).catch((error) => { line.end({ t: "error", code: "internal", message: new Trouble("internal").message }); this.emit("trouble", error); });
  }
  #over(session) {
    if (this.#session !== session) return;
    this.#session = null;
    this.#options.sign.hide();
    this.#ended?.();
    this.emit("change");
  }
  #act(session, name, act) {
    if (name === "sleep") session.end("disconnected");
    Promise.resolve(act(name)).catch((error) => this.emit("trouble", error));
  }

  /* ---------------- waking others ---------------- */

  #helper(line, device) {
    if (this.#wakes.size >= WAKE_LINES) throw new Trouble("busy");
    const ended = this.#book.connected(device, "wake");
    this.#meet();
    line.device = device.id;
    this.#wakes.add(line);
    line.on("close", () => { this.#wakes.delete(line); ended(); this.emit("change"); });
    line.on("message", (message) => { if (message.t === "bye") line.end(); else this.#wakeMessage(line, message); });
    line.welcomed();
    line.send({ t: "welcome", ...this.#self(device.id), rights: [], screens: [], state: "open" });
    this.emit("change");
  }
  #wakeMessage(line, message) {
    const refuse = (code, words) => line.send({ t: "error", code, message: words }), mac = normaliseMac(message.mac);
    if (message.t === "remember") {
      if (!mac || !isName(message.name)) return refuse("internal", "This is not a name and a network card address.");
      try { this.#book.remember(message.name, mac); } catch (error) { return refuse("internal", error.message); }
      line.send({ t: "remembered" });
      this.emit("change");
    } else if (message.t === "wake") {
      if (!mac || ![...this.#options.knownMacs(), ...this.#book.cards().map((one) => one.mac)].includes(mac)) return refuse("unauthorized", "This computer does not know the one that should wake up.");
      if (Date.now() - this.#lastWake < 1000) return refuse("busy", "One at a time. Try again in a second.");
      this.#lastWake = Date.now();
      Promise.resolve(this.#options.wake(mac, { interfaces: this.#options.interfaces })).then((sent) => (sent ? line.send({ t: "woken" }) : refuse("internal", "This computer is in no home network.")), () => refuse("internal", "The packet could not be sent."));
    }
  }
}
module.exports = { Host };
