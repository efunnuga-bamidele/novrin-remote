// One session with one computer: its latest picture, what is typed for it, and coming back after the line was cut.
"use strict";
const { EventEmitter } = require("node:events");
const { setTimeout: sleep } = require("node:timers/promises");
const { FAR, ask, macsOf, reach, troubleFrom } = require("./connection");
const { anywhereOf } = require("../meeting/address");
const { Trouble } = require("../trouble");

const TIMES = { limit: 10_000, again: 60_000, rests: [500, 1000, 2000, 3000], move: 8 };
const MOST = 48 * 1024 * 1024, TEXT = 1000; // more bytes of undrawn pictures than any honest host sends; characters in one message
const COMES_BACK = ["unreachable", "refused", "no_way", "slow", "meeting", "absent", "crowded"];
const ENDS = {
  you: () => "Disconnected.",
  off: (name) => `${name} does not let your devices see it any more.`,
  disconnected: (name) => `${name} ended the connection.`,
  taken_over: (name) => `Another device took over ${name}.`,
  removed: (name) => `${name} removed this device from its list. Pair again to use it.`,
  sleep: (name) => `${name} is going to sleep.`,
};
const covers = (a, b) => a.x <= b.x && a.y <= b.y && a.x + a.w >= b.x + b.w && a.y + a.h >= b.y + b.h;
const sizeOf = (parts) => parts.reduce((sum, { jpeg }) => sum + jpeg.length, 0);

/**
 * Events: "change" (state() is new), "clipboard" ({ text, asked }; `asked`: after getClipboard()), and
 * "picture" ({ id, screen, whole, width, height, ms, parts: [{ x, y, w, h, jpeg }] }): draw the parts in order over the last picture, then call
 * drawn(id). The next picture comes only then, so there is never more than one to draw. `jpeg` is a view into a larger buffer: copy it before it
 * goes to another process.
 */
class Session extends EventEmitter {
  #computer; #token; #side; #times; #welcomed; #status = "connecting"; #reason = null; #words = null; #until = null; #problem = null;
  #line = null; #stop = new AbortController(); #rights = []; #screens = []; #locked = false; #allowed = true; #view = null; #paused = false; #sleeping = false; #asking = false;
  #coming = null; #base = null; #waiting = null; #given = null; #wanted = false; #ids = 0;
  #held = new Map(); #place = null; #moving = null;

  constructor({ computer, token, view = null, maxSide = 2560, times, welcomed = () => {} }) {
    super();
    this.#computer = computer; this.#token = token; this.#view = view; this.#side = maxSide; this.#times = { ...TIMES, ...times }; this.#welcomed = welcomed;
    this.#open(false);
  }

  /* ---------------- for the window ---------------- */

  /** `status`: connecting, open, again (connecting again, `until` a time), busy (a question: takeOver() or end()), ended (`reason`). */
  state() {
    const { name, id } = this.#computer, open = this.#status === "open", screens = this.#screens;
    const words = this.#status === "connecting" ? `Connecting to ${name}…` : this.#status === "again" ? "Connecting again…"
      : this.#status === "busy" ? `Another device is connected to ${name}. Disconnect it and take over?` : this.#status === "ended" ? this.#words
        : this.#locked ? `${name} is locked. Its screen can be seen again when somebody unlocks it there.` : !this.#rights.includes("see") ? `${name} does not let this device see its screen.` : this.#problem ?? (this.#may("control") && !this.#allowed ? "This computer does not allow control yet. Allow it there in the settings." : null);
    return {
      computer: id, name, status: this.#status, reason: this.#reason, words, until: this.#until, locked: this.#locked, paused: this.#paused, screens: screens.map((one) => ({ ...one })),
      screen: (screens.find((one) => one.id === this.#view?.screen) ?? screens.find((one) => one.main) ?? screens[0])?.id ?? null,
      can: { see: open && this.#rights.includes("see"), control: this.#may("control") && this.#allowed, clipboard: this.#may("clipboard") },
    };
  }
  /** Starts the picture or changes it: { screen, maxSide, quality, fps }, each as it was when left out. Kept for the next connection. */
  view(change = {}) {
    this.#view = { ...this.#view, ...change };
    this.#paused = this.#wanted = false;
    this.#problem = null;
    this.#look();
    this.emit("change");
  }
  /** The window is hidden: no pictures until view(). */
  pause() {
    this.releaseAll();
    this.#paused = true;
    this.#line?.send({ t: "pause" });
    this.#clear();
    this.emit("change");
  }
  /** `well` false: it could not be drawn, so a whole picture is needed. */
  drawn(id, well = true) {
    if (this.#given?.id !== id) return;
    this.#seen(this.#given.number);
    this.#given = null;
    if (!well && !this.#waiting?.whole) this.#lost();
    this.#give();
  }
  takeOver() { if (this.#status === "busy") this.#open(true); }
  end() { this.#finish("you", "disconnected"); }

  /* Input gives false when it was not sent. It never waits for a later connection: nobody wants yesterday's keys. */

  /** Positions are fractions of the screen, 0 to 1. */
  move(x, y) {
    if (!this.#may("control")) return false;
    this.#place = { x, y };
    if (!this.#moving) this.#flush();
    return true;
  }
  button(button, down, { x, y, clicks = 1 } = {}) { return this.#press(`button ${button}`, { t: "button", button, down, x, y, clicks }); }
  /** `key`: KeyboardEvent.code */
  key(key, down) { return this.#press(`key ${key}`, { t: "key", key, down }); }
  scroll(dx, dy) { return this.#input({ t: "scroll", dx, dy }); }
  text(text) {
    const signs = [...text];
    let sent = signs.length > 0;
    for (let i = 0; i < signs.length; i += TEXT) sent = this.#input({ t: "text", text: signs.slice(i, i + TEXT).join("") }) && sent;
    return sent;
  }
  /** The window lost the keyboard: nothing stays down over there. */
  releaseAll() { for (const [what, message] of [...this.#held]) this.#press(what, { ...message, down: false }); }
  /** "lock" or "sleep" */
  action(action) { const sent = this.#input({ t: "action", action }); if (sent && action === "sleep") this.#sleeping = true; return sent; }
  /** Both only after the user pressed the button for it. */
  sendClipboard(text) {
    if (!this.#may("clipboard")) return false;
    try { this.#line.send({ t: "clipboard", text }); } catch (error) { throw error instanceof RangeError ? new Trouble("too_long") : error; }
    return true;
  }
  getClipboard() { return this.#may("clipboard") && (this.#asking = true) && this.#send({ t: "get_clipboard" }); }

  /* ---------------- the line ---------------- */

  #set(status, { reason = null, words = null, until = null } = {}) {
    this.#status = status; this.#reason = reason; this.#words = words; this.#until = until;
    this.emit("change");
  }
  async #open(takeOver) {
    this.#set("connecting");
    try { await this.#dial(takeOver, this.#times.limit); } catch (error) { this.#failed(error); }
  }
  async #dial(takeOver, limit, left = FAR) {
    const { signal } = this.#stop, options = { limit, far: Math.min(FAR, left), signal, times: this.#times.line }, { line } = await reach(this.#computer, options);
    line.on("message", (message) => this.#message(line, message));
    line.on("picture", (part) => { if (line === this.#line) this.#part(part); });
    line.on("close", (trouble) => { if (line === this.#line) this.#cut(trouble); });
    try {
      await ask(line, { t: "hello", v: 1, token: this.#token, codecs: ["jpeg"], max_side: this.#side, ...(takeOver && { take_over: true }) }, "welcome", options);
    } catch (error) { line.cut(); throw error; }
  }
  #failed(error) {
    if (this.#status === "ended") return;
    const trouble = error instanceof Trouble ? error : new Trouble("internal", undefined, { cause: error });
    if (trouble.kind === "busy") this.#set("busy"); else this.#finish(trouble.kind, null, trouble.message);
  }
  /** A cut line comes back by itself; a goodbye does not come this way. */
  #cut(trouble) {
    this.#leave();
    if (!COMES_BACK.includes(trouble?.kind)) return this.#failed(trouble ?? new Trouble("internal"));
    this.#again();
  }
  async #again() {
    const { again, rests, limit } = this.#times, end = Date.now() + again, { signal } = this.#stop;
    this.#set("again", { until: end });
    for (let i = 0; ; i++) {
      await sleep(Math.min(rests[Math.min(i, rests.length - 1)], Math.max(0, end - Date.now())), null, { signal }).catch(() => {});
      if (signal.aborted) return;
      if (Date.now() >= end) return this.#failed(new Trouble("gone"));
      try { return await this.#dial(false, Math.min(limit, end - Date.now()), end - Date.now()); } catch (error) {
        if (signal.aborted) return;
        if (!COMES_BACK.includes(error.kind)) return this.#failed(error);
      }
    }
  }
  #leave() {
    this.#line = null;
    this.#coming = this.#base = this.#waiting = this.#given = this.#place = null;
    this.#asking = false;
    this.#held.clear();
    clearTimeout(this.#moving);
    this.#moving = null;
  }
  #finish(reason, why, words = ENDS[reason](this.#computer.name)) {
    if (this.#status === "ended") return;
    const line = this.#line;
    this.#leave();
    this.#stop.abort();
    if (why) line?.end({ t: "bye", why }); else line?.end();
    this.#set("ended", { reason, words });
  }

  #message(line, message) {
    const { t } = message;
    if (t === "welcome" && !this.#line && !line.over && this.#status !== "ended") {
      this.#line = line;
      line.open();
      this.#take(message);
      this.#problem = null;
      this.#wanted = this.#sleeping = false;
      const anywhere = anywhereOf(message.anywhere);
      if (anywhere !== undefined) this.#computer = { ...this.#computer, anywhere }; // when it leaves home now, it comes back this way
      this.#welcomed({ mac: macsOf(message.mac), anywhere });
      this.#look();
      return this.#set("open");
    }
    if (line !== this.#line) return;
    if (t === "bye") return this.#finish(this.#sleeping ? "sleep" : ["off", "taken_over", "removed"].includes(message.why) ? message.why : "disconnected");
    if (t === "clipboard") {
      const asked = this.#asking;
      this.#asking = false;
      if (typeof message.text === "string") this.emit("clipboard", { text: message.text, asked });
      return;
    }
    if (t === "error") this.#problem = troubleFrom(message).message; // the session goes on; view() tries again
    else if (["screens", "rights", "state"].includes(t)) this.#take(message);
    else return;
    this.emit("change");
  }
  #take({ screens, rights, state, input }) {
    if (Array.isArray(screens)) this.#screens = screens.filter((one) => typeof one?.id === "string").map(({ id, name, width, height, main }) => ({ id, name: typeof name === "string" ? name : id, width, height, main: main === true }));
    if (Array.isArray(rights)) this.#rights = rights.filter((one) => typeof one === "string");
    if (state !== undefined) { this.#locked = state === "locked"; this.#allowed = input !== false; }
    if (this.#locked) this.#clear();
    if (!this.#may("control")) this.#held.clear(); // the host let go of them already
  }

  /* ---------------- pictures ---------------- */

  #look() {
    if (!this.#line || !this.#view || this.#paused) return;
    const { screen, maxSide, quality, fps } = this.#view;
    this.#line.send({ t: "view", screen, max_side: maxSide, quality, fps });
  }
  #seen(number) { this.#line?.send({ t: "seen", number }); }
  #part({ number, last, screen, whole, width, height, ms, ...part }) {
    if (this.#coming?.number !== number) {
      const base = this.#base, size = `${screen} ${width} ${height}`;
      const fits = whole || (base !== null && !this.#coming && number === (base.number + 1) >>> 0 && size === base.size);
      this.#coming = { number, size, fits, screen, whole, width, height, ms, parts: [] };
    }
    const now = this.#coming;
    if (now.fits) now.parts.push(part);
    if (sizeOf(now.parts) + sizeOf(this.#waiting?.parts ?? []) > MOST) return this.#line.cut(new Trouble("strange"));
    if (!last) return;
    this.#coming = null;
    if (this.#paused || this.#locked) { this.#base = null; return this.#seen(number); }
    if (!now.fits) { this.#seen(number); return this.#lost(); }
    this.#base = { number, size: now.size };
    if (whole) this.#wanted = false;
    // Parts that nobody drew yet are still needed under the newer ones, unless those cover them.
    const older = whole || !this.#waiting ? null : this.#waiting;
    this.#waiting = older ? { ...now, whole: older.whole, parts: [...older.parts.filter((old) => !now.parts.some((one) => covers(one, old))), ...now.parts] } : now;
    this.#give();
  }
  #give() {
    if (this.#given || !this.#waiting) return;
    const { size, fits, ...picture } = this.#waiting;
    this.#waiting = null;
    this.#given = { id: ++this.#ids, number: picture.number };
    if (this.#problem) { this.#problem = null; this.emit("change"); }
    this.emit("picture", { id: this.#given.id, ...picture });
  }
  /** Something is missing under the next parts. Asks once for a whole picture; until it comes, parts are answered and thrown away. */
  #lost() {
    this.#base = null;
    if (this.#waiting && !this.#waiting.whole) { this.#seen(this.#waiting.number); this.#waiting = null; }
    if (!this.#wanted) { this.#wanted = true; this.#look(); }
  }
  /** Forgets what was not drawn, but answers it: the host waits for that. */
  #clear() {
    const last = this.#waiting ?? this.#given;
    if (last) this.#seen(last.number);
    this.#base = this.#waiting = this.#given = null;
  }

  /* ---------------- input ---------------- */

  #may(right) { return this.#status === "open" && !this.#locked && this.#rights.includes(right); }
  #send(message) { this.#line.send(message); return true; }
  #input(message) {
    if (!this.#may("control")) return false;
    this.#flush();
    return this.#send(message);
  }
  #press(what, message) {
    if (message.down) { const sent = this.#input(message); if (sent) this.#held.set(what, message); return sent; }
    if (!this.#held.delete(what) || !this.#line) return false;
    this.#flush();
    return this.#send(message);
  }
  /** The host takes 500 messages a second, and a fast mouse must not cost a key: only the latest place, every few milliseconds, in order with the rest. */
  #flush() {
    if (!this.#place) return;
    this.#send({ t: "move", ...this.#place });
    this.#place = null;
    clearTimeout(this.#moving);
    this.#moving = setTimeout(() => { this.#moving = null; this.#flush(); }, this.#times.move);
  }
}
module.exports = { Session };
