// One viewer that was let in: pictures out, input in. The rights are looked at here, for every single message.
"use strict";
const { EventEmitter } = require("node:events");
const { Pace, between } = require("./pace");
const { Trouble } = require("../trouble");

const UNANSWERED = 2, INPUTS = 500, LOCAL_WINS = 1000, PAUSE = 1000, TEXT = 1000, TEXTS = 10_000, LINES = 50;
const BUTTONS = ["left", "right", "middle"], INPUT = new Set(["move", "button", "scroll", "key", "text", "clipboard", "get_clipboard", "action"]);
const isNumber = (value) => typeof value === "number" && !Number.isNaN(value);

/** How long a text takes on the slowest system, in ms: Linux types one sign after the other. */
const typing = (signs) => signs.reduce((ms, sign) => ms + (sign < "\x7f" ? 10 : 60), 0);

/** A place on one screen, 0 to 1, as a place on all screens together, 0 to 65535: what both systems want. The middle of the pixel. */
function onDesktop(screens, screen, x, y) {
  const all = screens.map((one) => one.bounds), here = screen.bounds;
  const along = (value, at, size) => {
    const low = Math.min(...all.map((one) => one[at])), length = Math.max(...all.map((one) => one[at] + one[size])) - low;
    const pixel = here[at] - low + Math.floor(between(value, 0, 1) * (here[size] - 1) + 0.5);
    return between(Math.floor(((pixel + 0.5) * 65536) / length), 0, 65535);
  };
  return [along(x, "x", "width"), along(y, "y", "height")];
}
const publicScreen = ({ id, name, width, height, main }) => ({ id, name, width, height, main: main === true });

/**
 * `source`: screens() -> [{ id, name, width, height, main, bounds: { x, y, width, height } }], all in pixels;
 *           layout() (optional) -> [{ bounds }] of all screens there are, when screens() does not hold them all;
 *           grab({ screen, maxSide, quality, whole }) -> null (nothing changed) or { width, height, whole, parts: [{ x, y, w, h, jpeg }] }; stop()
 * `sink`: move(x, y), button(name, down), scroll(dx, dy), key(code, down) -> false if it has no such key, null if it takes nothing now, text(text) -> false if it takes nothing now;
 *         slow (optional): false when a text is typed at once
 *         state() (optional) -> { ready, localWins, problem }: `problem` is null or says in words why nothing can be moved or typed;
 *         rest() (optional): stops a text that is still being typed
 * `clipboard`: read(), write(text). `act(name)`: lock or sleep.
 */
class Session extends EventEmitter {
  #line; #source; #sink; #clipboard; #act; #locked; #begun = Date.now(); #over = false; #open = false;
  #rights; #view = null; #screen = null; #limit; #pace = new Pace(); #whole = true; #size = ""; #number = 0; #sent = new Map(); #busy = false; #round = 0; #timer = null; #last = 0;
  #held = new Map(); #told = true; #second = 0; #count = 0; #localUntil = 0; #texts = []; #lost = null;

  constructor({ line, device, hello, source, sink, clipboard, act, locked }) {
    super();
    Object.assign(this, { device: { id: device.id, name: device.name, kind: device.kind }, since: this.#begun });
    this.#line = line; this.#source = source; this.#sink = sink; this.#clipboard = clipboard; this.#act = act; this.#locked = locked;
    this.#rights = new Set(device.rights);
    this.#limit = isNumber(hello.max_side) ? between(Math.round(hello.max_side), 320, 8192) : 8192;
    line.on("message", (message) => this.#message(message));
    line.on("close", () => this.#finish());
  }
  get over() { return this.#over; }
  /** The sign is on the screen. Before this, nothing the device sends is looked at, and nothing is told to it. */
  begin() { this.#open = true; }

  /* ---------------- what the host does ---------------- */

  setRights(rights) {
    this.#rights = new Set(rights);
    if (!this.#rights.has("control")) this.#letGo();
    if (!this.#open) return; // `welcome` tells it
    this.#restart();
    this.#line.send({ t: "rights", rights: [...rights] });
    this.inputChanged();
  }
  setLocked(locked) {
    if (this.#over || locked === this.#locked) return;
    this.#locked = locked;
    if (locked) this.#letGo();
    if (!this.#open) return;
    this.#restart();
    this.#line.send({ t: "state", ...this.condition() });
  }
  /** The fields `state` and `input` of `welcome` and `state`. Without `input` the device can control, or may not anyway. */
  condition() {
    this.#told = !this.#rights.has("control") || !this.#sink.state?.().problem;
    return { state: this.#locked ? "locked" : "open", ...(!this.#told && { input: false }) };
  }
  /** Perhaps the computer lets the app move and type now, or not any more. */
  inputChanged() {
    const told = this.#told, now = this.condition();
    if (this.#open && !this.#over && told !== this.#told) this.#line.send({ t: "state", ...now });
  }
  screensChanged() {
    if (this.#over || !this.#open) return;
    this.#line.send({ t: "screens", screens: this.#source.screens().map(publicScreen) });
    this.#restart();
  }
  /** Somebody at the computer itself moved the mouse or typed. */
  local() { this.#localUntil = Date.now() + LOCAL_WINS; this.#letGo(); if (this.#lost !== null) this.#lost = this.#localUntil; }
  sendClipboard() { if (this.#open && this.#rights.has("clipboard")) this.#giveClipboard(); }
  end(why) { this.#line.end({ t: "bye", why }); this.#finish(); }

  #finish() {
    if (this.#over) return;
    this.#over = true;
    clearTimeout(this.#timer);
    try { this.#letGo(); this.#source.stop(); } finally { this.emit("end"); } // the sign and the list wait for it
  }
  #message(message) {
    if (this.#over || !this.#open) return;
    if (INPUT.has(message.t)) this.#input(message);
    else if (message.t === "seen") this.#seen(message.number);
    else if (message.t === "view") this.#look(message);
    else if (message.t === "pause") { this.#view = null; this.#restart(); }
    else if (message.t === "bye") { this.#line.end(); this.#finish(); }
    else this.emit("other", message);
  }

  /* ---------------- pictures ---------------- */

  #look({ screen, max_side: side, quality, fps }) {
    const all = this.#source.screens();
    this.#screen = (all.find((one) => one.id === screen) ?? all.find((one) => one.main) ?? all[0])?.id ?? null;
    this.#view = { side: isNumber(side) ? between(Math.round(side), 320, this.#limit) : this.#limit };
    this.#pace.ask({ quality, fps });
    this.#restart();
  }
  #showing() { return !this.#over && this.#view !== null && !this.#locked && this.#rights.has("see"); }
  /** Whatever is being made now is not sent any more, and the next picture is a whole one. */
  #restart() {
    this.#round += 1;
    this.#whole = true;
    if (this.#showing()) this.#next(); else { clearTimeout(this.#timer); this.#source.stop(); }
  }
  #next() {
    clearTimeout(this.#timer);
    if (!this.#showing() || this.#busy || this.#sent.size >= UNANSWERED) return;
    this.#timer = setTimeout(() => this.#picture(), Math.max(0, this.#last + 1000 / this.#pace.fps - Date.now()));
  }
  async #picture() {
    const round = this.#round, { scale, quality } = this.#pace, maxSide = Math.round(this.#view.side * scale);
    if (`${this.#screen} ${maxSide}` !== this.#size) this.#whole = true;
    const whole = this.#whole;
    this.#busy = true;
    this.#last = Date.now();
    const wanted = () => round === this.#round && this.#showing();
    let trouble = null;
    try {
      const picture = await this.#source.grab({ screen: this.#screen, maxSide, quality, whole });
      if (wanted() && picture?.parts.length && (picture.whole || !whole)) {
        this.#send(picture);
        this.#whole = false;
        this.#size = `${this.#screen} ${maxSide}`;
      }
    } catch (error) { trouble = error; }
    this.#busy = false;
    if (trouble && wanted()) {
      this.#view = null; // until the viewer asks again
      const code = trouble.kind === "no_screen_permission" ? trouble.kind : "internal";
      this.#line.send({ t: "error", code, message: new Trouble(code).message });
      this.emit("trouble", trouble);
      return this.#restart();
    }
    this.#next();
  }
  #send({ width, height, whole, parts }) {
    const number = ++this.#number, screen = Math.max(0, this.#source.screens().findIndex((one) => one.id === this.#screen)), ms = Date.now() - this.#begun;
    parts.forEach(({ jpeg, ...place }, i) => this.#line.sendPicture({ number, screen, whole, last: i === parts.length - 1, width, height, ...place, ms }, jpeg));
    this.#sent.set(number, Date.now()); // only what really went out can be answered
  }
  /** `seen` for one picture also answers the ones before it. */
  #seen(number) {
    const at = this.#sent.get(number);
    if (at === undefined) return;
    this.#pace.seen(at, Date.now());
    for (const one of [...this.#sent.keys()]) if (one <= number) this.#sent.delete(one);
    this.#next();
  }

  /* ---------------- input ---------------- */

  #input(message) {
    const { t } = message, now = Date.now(), held = `${t} ${t === "key" ? message.key : message.button}`;
    // Letting go always gets through: a key that stays down is worse than any limit.
    if ((t === "key" || t === "button") && message.down === false) {
      if (t === "button" && this.#held.has(held)) this.#move(message); // the end of a drag
      return this.#release(held);
    }
    if (now - this.#second >= 1000) { this.#second = now; this.#count = 0; }
    const typed = t === "text" || t === "key";
    if (++this.#count > INPUTS) { if (typed) this.#keyboard(false, now); return; }
    if (t === "clipboard" || t === "get_clipboard") {
      if (!this.#rights.has("clipboard") || this.#locked) return;
      if (t === "get_clipboard") this.#giveClipboard(); else if (typeof message.text === "string") this.#clipboard.write(message.text);
      return;
    }
    if (!this.#rights.has("control") || this.#locked) return;
    if (typed ? !this.#keyboard(now >= this.#localUntil, now) : now < this.#localUntil) return;
    if (t === "move") this.#move(message);
    else if (t === "button" && message.down === true && BUTTONS.includes(message.button)) {
      this.#move(message);
      this.#held.set(held, () => this.#sink.button(message.button, false));
      this.#sink.button(message.button, true);
    } else if (t === "scroll") {
      const [dx, dy] = [message.dx, message.dy].map((lines) => (isNumber(lines) ? between(lines, -LINES, LINES) : 0));
      if (dx || dy) this.#sink.scroll(dx, dy);
    } else if (t === "key" && message.down === true && typeof message.key === "string") {
      const done = this.#sink.key(message.key, true);
      if (done === null) this.#lost = now; else if (done !== false) this.#held.set(held, () => this.#sink.key(message.key, false));
    } else if (t === "text") { if (typeof message.text !== "string" || message.text.length > 2 * TEXT || [...message.text].length > TEXT || !this.#type(message.text, now)) this.#lost = now; }
    else if (t === "action" && ["lock", "sleep"].includes(message.action)) { this.#letGo(); this.#act(message.action); }
  }
  #move({ x, y }) {
    if (!isNumber(x) || !isNumber(y)) return;
    const all = this.#source.screens(), screen = all.find((one) => one.id === this.#screen) ?? all.find((one) => one.main) ?? all[0];
    if (screen) this.#sink.move(...onDesktop(this.#source.layout?.() ?? all, screen, x, y));
  }
  #release(what) { const up = this.#held.get(what); this.#held.delete(what); up?.(); }
  /** Every key and button is up, and a text that is still being typed stops. */
  #letGo() {
    for (const what of [...this.#held.keys()]) this.#release(what);
    if (this.#waiting(Date.now())) this.#lost = Date.now();
    this.#texts = [];
    this.#sink.rest?.();
  }
  /** How many characters still wait to be typed. */
  #waiting(now) { this.#texts = this.#texts.filter((one) => one.until > now); return this.#texts.reduce((sum, one) => sum + one.length, 0); }
  /** Whether a text or a key goes in. After one was lost, all that follows is lost too until the device paused and nothing waits: an Enter would run what is left of a command. */
  #keyboard(may, now) {
    if (may && this.#lost !== null && now - this.#lost >= PAUSE && !this.#waiting(now)) this.#lost = null;
    if (may && this.#lost === null) return true;
    this.#lost = Math.max(now, this.#lost ?? 0);
    return false;
  }
  /** At most 10000 characters, as many as the viewer lets its user paste at once, wait to be typed; what goes beyond is ignored whole, like a text that is too long. */
  #type(text, now) {
    const signs = [...text];
    if (this.#waiting(now) + signs.length > TEXTS || this.#sink.text(text) === false) return false;
    if (this.#sink.slow !== false) this.#texts.push({ length: signs.length, until: Math.max(now, this.#texts.at(-1)?.until ?? 0) + typing(signs) });
    return true;
  }
  #giveClipboard() {
    const text = this.#clipboard.read();
    try { this.#line.send({ t: "clipboard", text }); } catch { this.#line.send({ t: "clipboard", text: "" }); } // longer than a message may be
  }
}
module.exports = { Session, onDesktop, publicScreen };
