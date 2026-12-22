// The host: off until its owner turns it on, one viewer at a time, and never without the sign that somebody is watching.
"use strict";
const { EventEmitter } = require("node:events");
const path = require("node:path");
const { openIdentity } = require("./certificate");
const { openBook } = require("./book");
const { createDoor } = require("./door");
const { createPairing } = require("./pairing");
const { Session, publicScreen } = require("./session");
const { PORT, makeLink } = require("../protocol/links");
const { ownAddresses, ownMacs } = require("../protocol/networks");
const { hostProof, isName } = require("../protocol/proofs");
const { normaliseMac, sendWake } = require("../protocol/wake");
const { Trouble } = require("../trouble");

const KINDS = ["mac", "windows", "linux", "android"], WAKE_LINES = 8;
const SYSTEM = { win32: "windows", linux: "linux", darwin: "mac" };

/**
 * Needed: `folder` for its files, `name` of this computer, `source` and `sink` (see session.js), `clipboard`, `act(name)`, and
 * `sign`: { show({ name, kind, since }), hide() }, the visible sign. If it cannot be shown, nobody gets in.
 * `lock`: { locked(), on("change") }, and start() and stop() where it has to be asked for. `knownMacs()`: cards of the computers this one is paired with. The rest is for tests.
 * Events: "change" (something in state() is new), "paired" (device), "trouble" (Error).
 */
class Host extends EventEmitter {
  #book; #identity; #pairing; #door = null; #port = null; #session = null; #ended = null; #options; #wakes = new Set(); #lastWake = -Infinity; #turning = Promise.resolve();

  constructor(options) {
    super();
    if (typeof options.sign?.show !== "function" || typeof options.sign.hide !== "function") throw new TypeError("A host needs a visible sign");
    this.#options = { port: PORT, system: SYSTEM[process.platform], knownMacs: () => [], interfaces: undefined, wake: sendWake, now: Date.now, ...options };
    this.#book = openBook(options.folder, { now: this.#options.now });
    this.#identity = openIdentity(path.join(options.folder, "identity.json"));
    this.#pairing = createPairing({ fingerprint: this.#identity.fingerprint, now: this.#options.now });
    options.source.on?.("screens", () => this.#session?.screensChanged());
    options.sink.on?.("local", () => this.#session?.local());
    options.sink.on?.("change", () => { this.#session?.inputChanged(); this.emit("change"); });
    options.lock?.on("change", () => this.#session?.setLocked(options.lock.locked()));
  }

  /* ---------------- for the window ---------------- */

  /** Everything the window shows; no token, no hash, no key. */
  state() {
    const { name, sink } = this.#options, code = this.#door && this.#pairing.current(), addresses = ownAddresses(this.#options.interfaces);
    return {
      on: this.#door !== null, wanted: this.#book.on, name, port: this.#port, fingerprint: this.#identity.fingerprint, addresses,
      pairing: code && { ...code, links: addresses.map((host) => ({ address: host, link: makeLink({ host, port: this.#port, fingerprint: this.#identity.fingerprint, code: code.code }) })) },
      devices: this.#book.devices(), connected: this.#session && { ...this.#session.device, since: this.#session.since },
      connections: this.#book.past(), cards: this.#book.cards(), input: sink.state?.() ?? { ready: true, localWins: false, problem: null },
    };
  }
  /** Goes on as it was when the app was closed. */
  start() { return this.#book.on ? this.turnOn() : Promise.resolve(); }
  turnOn() { return this.#turn(async () => { await this.#open(); this.#book.on = true; }); }
  turnOff() { return this.#turn(async () => { this.#book.on = false; await this.#shut(); }); }
  /** The app quits; the switch stays as it is. */
  close() { return this.#turn(() => this.#shut()); }
  startPairing() {
    if (!this.#door) throw new Trouble("off");
    this.#pairing.start();
    this.emit("change");
    return this.state().pairing;
  }
  stopPairing() { this.#pairing.stop(); this.emit("change"); }
  setRights(id, rights) {
    const now = this.#book.setRights(id, rights);
    if (this.#session?.device.id === id) this.#session.setRights(now);
    this.emit("change");
  }
  removeDevice(id) {
    this.#book.remove(id);
    if (this.#session?.device.id === id) this.#session.end("removed");
    for (const line of this.#wakes) if (line.device === id) line.end({ t: "bye", why: "removed" });
    this.emit("change");
  }
  forgetCard(mac) { this.#book.forgetCard(mac); this.emit("change"); }
  disconnect() { this.#session?.end("disconnected"); }
  /** Only after the person at this computer pressed the button. */
  sendClipboard() { this.#session?.sendClipboard(); }

  #turn(what) { const done = this.#turning.then(what); this.#turning = done.catch(() => {}); return done.finally(() => this.emit("change")); }
  async #open() {
    if (this.#door) return;
    const { port, bind, limits, times, peerOf, source, sink, lock } = this.#options;
    const door = createDoor({ identity: this.#identity, limits, times, peerOf, greet: (line) => this.#greet(line) });
    try { this.#port = await door.listen(port, bind); } catch (error) {
      if (!["EADDRINUSE", "EACCES"].includes(error.code)) throw error; // Windows says EACCES when another program keeps the port to itself
      throw new Trouble("port", `Port ${port} is already in use on this computer, so your devices cannot get in. Most likely Novrin Remote is already running here for another person who is signed in. Quit it there, or restart this computer, and turn this on again.`, { cause: error });
    }
    this.#door = door;
    // Where the system asks at the computer (Wayland), it asks now, while the owner is there. A "no" is told to the viewer later.
    source.prepare?.().catch((error) => this.emit("trouble", error));
    sink.start?.();
    lock?.start?.();
  }
  async #shut() {
    this.#pairing.stop();
    this.#session?.end("off");
    for (const line of this.#wakes) line.end({ t: "bye", why: "off" });
    const door = this.#door;
    this.#door = this.#port = null;
    await door?.close();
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
    try { code = this.#pairing.use(name, proof); } finally { this.emit("change"); }
    const { id, token } = this.#book.add({ name, kind }), { fingerprint } = this.#identity;
    line.end({ t: "paired", token, device_id: id, ...this.#self(), proof: hostProof({ code, fingerprint, token }) });
    this.emit("paired", { id, name, kind });
    this.emit("change");
  }
  #self() { return { host_name: this.#options.name, system: this.#options.system, mac: ownMacs(this.#options.interfaces) }; }

  #hello(line, hello) {
    const device = this.#book.byToken(hello.token);
    if (!device) throw new Trouble("unauthorized");
    if (hello.for === "wake") return this.#helper(line, device);
    if (Array.isArray(hello.codecs) && !hello.codecs.includes("jpeg")) throw new Trouble("internal", "This device cannot show the pictures of this computer.");
    const old = this.#session, { source, sink, clipboard, act, lock, sign } = this.#options, locked = lock?.locked() === true;
    if (old && old.device.id !== device.id && hello.take_over !== true) throw new Trouble("busy");
    old?.end("taken_over");
    const session = new Session({ line, device, hello, source, sink, clipboard, locked, act: (name) => this.#act(session, name, act) });
    this.#session = session;
    this.#ended = this.#book.connected(device, "session");
    session.on("end", () => this.#over(session));
    session.on("trouble", (error) => this.emit("trouble", error));
    session.on("other", (message) => this.#wakeMessage(line, message));
    this.emit("change");
    // The sign comes first. Until it is on the screen this device hears nothing, sees nothing and moves nothing.
    Promise.resolve().then(() => sign.show({ ...session.device, since: session.since })).then(() => {
      if (session.over) return;
      sink.start?.();
      session.begin();
      line.welcomed();
      line.send({ t: "welcome", ...this.#self(), rights: [...device.rights], screens: source.screens().map(publicScreen), ...session.condition() });
      this.emit("change");
    }).catch((error) => { line.end({ t: "error", code: "internal", message: new Trouble("internal").message }); this.emit("trouble", error); });
  }
  #over(session) {
    if (this.#session !== session) return;
    this.#session = null;
    this.#ended();
    this.#options.sink.rest?.(); // a long text that is still being typed ends with the session
    this.#options.sign.hide();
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
    line.device = device.id;
    this.#wakes.add(line);
    line.on("close", () => { this.#wakes.delete(line); ended(); this.emit("change"); });
    line.on("message", (message) => { if (message.t === "bye") line.end(); else this.#wakeMessage(line, message); });
    line.welcomed();
    line.send({ t: "welcome", ...this.#self(), rights: [], screens: [], state: "open" });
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
