// The viewer: the paired computers with their state in words, sessions with them, and waking. Everything a window needs starts here.
"use strict";
const { EventEmitter } = require("node:events");
const { pair, reach, seldom } = require("./connection");
const { openStore, UNREAD } = require("./store");
const { Session } = require("./session");
const { Waking, teach } = require("./waking");
const { addressOf } = require("../protocol/links");
const { sendWake } = require("../protocol/wake");
const { Trouble } = require("../trouble");

const SYSTEM = { win32: "windows", linux: "linux", darwin: "mac" };
/** The state of a computer: what it is called, and the troubles that mean it. */
const STATES = {
  unknown: ["Not checked yet", []], ready: ["Ready", ["ready"]], asleep: ["Asleep or off", ["unreachable", "absent"]], away: ["Not reached", ["refused", "no_way", "slow", "gone", "meeting", "crowded", "no_address"]],
  forgotten: ["Pair again", ["unauthorized", "removed", "no_token"]], other: ["Another computer answers", ["certificate", "strange"]],
};
const PAIR_AGAIN = STATES.forgotten[1], MINUTE = 60_000;

/**
 * Needed: `folder` for its file, `safeStorage` (Electron's, after the app is ready) and `name` of this device. The rest is for tests.
 * Event: "change" (computers() is new). Methods throw a Trouble: `message` is for people, `kind` for the program.
 */
class Viewer extends EventEmitter {
  #store; #options; #found = new Map(); #session = new Map(); #visits = new Map(); #wakings = new Set();

  constructor({ folder, safeStorage, platform = process.platform, ...options }) {
    super();
    this.#options = { kind: SYSTEM[platform], wake: sendWake, interfaces: undefined, checkLimit: 5000, times: {}, meeting: { relay: null }, ...options };
    this.#store = openStore(folder, safeStorage, platform, options.now);
  }

  /** What the window should say about the list itself, or null. */
  get notice() {
    return this.#store.unread ? UNREAD : this.#store.damaged ? "The list of your computers was damaged. What could not be read was put aside; pair those computers again."
      : this.#store.safe ? null : "This system has no safe place for keys, so computers paired now have to be paired again after the next start of the app.";
  }
  /** No token in here. `state`: unknown, ready, asleep, away, forgotten or other; `words` and `detail` say it to people. */
  computers() {
    return this.#store.all().map(({ id, name, system, host, port, mac }) => {
      const kind = this.#store.token(id) ? this.#found.get(id) : "no_token", [state, [words]] = Object.entries(STATES).find(([, [, kinds]]) => kinds.includes(kind)) ?? ["unknown", STATES.unknown];
      return { id, name, system, address: host === null ? "From anywhere" : addressOf({ host, port }), state, words, detail: ["unknown", "ready"].includes(state) ? null : new Trouble(kind === "removed" ? "unauthorized" : kind).message, canConnect: system !== "waker", canWake: system !== "waker" && mac.length > 0 };
    });
  }
  /** { link }, or { address, code }; with an empty address the code alone, through the meeting point. Gives the id. */
  async pair(how) {
    const { name, kind, times, meeting } = this.#options, found = await pair(how, { name, kind, relay: meeting.relay, limit: times.limit, far: times.far }), id = this.#store.add(found);
    this.#session.get(id)?.end();
    this.#set(id, "ready", true);
    return id;
  }
  rename(id, name) { this.#store.rename(id, name); this.emit("change"); }
  forget(id) {
    this.#store.remove(id);
    this.#session.get(id)?.end();
    this.#found.delete(id);
    this.#visits.delete(id);
    this.emit("change");
  }
  /** Looks whether a computer answers, and with the right certificate. Nothing is sent to it, so it does not count as a visit there. The meeting point is asked at most once a minute; until then what it said last stays. */
  async check(id) {
    const computer = this.#store.get(id);
    if (!this.#visits.has(id)) this.#visits.set(id, seldom(MINUTE, this.#options.now));
    let asked = true;
    const visit = () => (asked = this.#visits.get(id)?.() === true);
    try { (await reach(computer, { limit: this.#options.checkLimit, visit })).line.cut(); this.#set(id, "ready"); } catch (error) { if (asked) this.#set(id, error.kind); }
  }
  async checkAll() { await Promise.all(this.#store.all().map(({ id }) => this.check(id).catch(() => {}))); }

  /** A Session (see session.js). `view`: { screen, maxSide, quality, fps } for the first picture; without it none comes until session.view(). */
  connect(id, { view, maxSide } = {}) {
    const computer = this.#store.get(id), token = this.#store.token(id);
    if (computer.system === "waker") throw new Trouble("waker");
    if (!token) throw new Trouble("no_token");
    this.#session.get(id)?.end();
    const session = new Session({ computer, token, view, maxSide, times: this.#options.times, welcomed: (told) => { if (this.#has(id)) { this.#store.learn(id, told); this.#set(id, "ready", true); } } });
    this.#session.set(id, session);
    session.on("change", () => {
      const { status, reason } = session.state();
      if (status !== "ended" || this.#session.get(id) !== session) return;
      this.#session.delete(id);
      this.#set(id, reason);
    });
    return session;
  }

  /** A Waking (see waking.js): "step" events, `done` and stop(). */
  wake(id) {
    const computer = this.#store.get(id), { wake, interfaces, now, pause, times } = this.#options;
    if (!computer.mac.length) throw new Trouble("no_card");
    const waking = new Waking({ computer, helpers: this.#helpers(id), wake, interfaces, now, pause, times: times.waking, trouble: (helper, { kind }) => this.#set(helper, kind) });
    this.#wakings.add(waking);
    waking.done.then(({ awake, reason }) => { this.#wakings.delete(waking); this.#set(id, awake ? "ready" : reason); });
    return waking;
  }
  /** Tells every waker the network cards of this computer, so that other devices can wake it too. Gives [{ name, done, words }], one for each waker; empty without one. */
  remember(id) {
    const computer = this.#store.get(id);
    if (!computer.mac.length) throw new Trouble("no_card");
    return Promise.all(this.#helpers(id).filter((one) => one.system === "waker").map((waker) => teach(waker, computer, { limit: this.#options.times.limit })
      .then(() => ({ name: waker.name, done: true, words: `${waker.name} can wake ${computer.name} now.` }), (error) => { this.#set(waker.id, error.kind); return { name: waker.name, done: false, words: `${waker.name}: ${error.message}` }; })));
  }
  /** For the host in the same app: the cards it may wake for others. */
  knownMacs() { return this.#store.all().flatMap((one) => one.mac); }
  /** The app quits. */
  close() { for (const one of [...this.#session.values()]) one.end(); for (const one of this.#wakings) one.stop(); }

  #helpers(id) { return this.#store.all().filter((one) => one.id !== id).map((one) => ({ ...one, token: this.#store.token(one.id) })).filter((one) => one.token); }
  #has(id) { return this.#store.all().some((one) => one.id === id); }
  /** That a computer forgot this device stays true until it lets it in again (`proven`), whatever else is found. */
  #set(id, kind, proven = false) {
    if (!this.#has(id) || !Object.values(STATES).some(([, kinds]) => kinds.includes(kind))) return;
    if (!proven && kind === "ready" && PAIR_AGAIN.includes(this.#found.get(id))) return;
    if (this.#found.get(id) === kind) return;
    this.#found.set(id, kind);
    this.emit("change");
  }
}
module.exports = { Viewer };
