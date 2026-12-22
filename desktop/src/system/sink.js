// Moves the mouse and types, through one small program that is started once and reads lines. This file is the only one that writes them:
//   m X Y (0 to 65535 over all screens), b 0-2 0|1 (left, right, middle), s DX DY (120 = one notch), k CODE 0|1, u HEX (one character)
// Only numbers go in. When the line in closes, the program does nothing more, lets go of every key and button and ends.
"use strict";
const { spawn } = require("node:child_process");
const { EventEmitter } = require("node:events");
const path = require("node:path");
const { keyCode } = require("./keys");
const { windowsTool } = require("./commands");

const BUTTONS = ["left", "right", "middle"], NOTCH = 40, FULL = 1024 * 1024, AGAIN = 1000, KILL = 2000;
const WORDS = {
  win32: { missing: "Windows PowerShell was not found, so nothing can be moved or typed.", failed: "Windows did not start the part that moves the mouse and types. A rule of this computer may forbid it." },
  linux: { missing: "Python 3 was not found, so nothing can be moved or typed.", failed: "The part that moves the mouse and types did not start.", denied: "Novrin Remote may not use /dev/uinput yet. Put its udev rule in place and sign in again." },
};
const number = (value, low, high) => { if (!Number.isInteger(value) || value < low || value > high) throw new RangeError("Not a number for the helper"); return value + 0; };
const flag = (down) => (down ? 1 : 0);
const LINE = {
  move: (x, y) => `m ${number(x, 0, 65535)} ${number(y, 0, 65535)}\n`,
  button: (which, down) => `b ${number(which, 0, 2)} ${flag(down)}\n`,
  scroll: (dx, dy) => `s ${number(dx, -32767, 32767)} ${number(dy, -32767, 32767)}\n`,
  key: (code, down) => `k ${number(code, 1, 0xffff)} ${flag(down)}\n`,
  sign: (point) => `u ${number(point, 32, 0x10ffff).toString(16).toUpperCase()}\n`,
};
/** Files that other programs read cannot stay inside the packed app. */
const helper = (name) => path.join(__dirname, "helpers", name).replace(/app\.asar(?=[\\/])/, "app.asar.unpacked");
const COMMANDS = {
  win32: () => [windowsTool("WindowsPowerShell", "v1.0", "powershell.exe"), ["-NoLogo", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-InputFormat", "None", "-File", helper("input.ps1")]],
  linux: () => ["/usr/bin/python3", ["-I", helper("input.py")]],
};

/** The sink of a host (see host/session.js). Events: "local" (somebody at the computer itself, only Windows), "change" (state() is new). */
class HelperSink extends EventEmitter {
  #platform; #command; #child = null; #ready = false; #problem = null; #again = null; #rest = [0, 0]; #typed = false; #full = false;
  constructor({ platform = process.platform, command = COMMANDS[platform]?.() } = {}) {
    super();
    if (!command) throw new Error(`No helper for ${platform}`);
    this.#platform = platform; this.#command = command;
  }
  state() { return { ready: this.#ready, localWins: this.#platform === "win32", problem: this.#problem }; }
  start() {
    clearTimeout(this.#again);
    if (this.#child) return;
    const child = spawn(...this.#command, { stdio: ["pipe", "pipe", "ignore"], windowsHide: true }), mine = () => this.#child === child;
    let text = "", why = "failed", worked = false;
    this.#child = child;
    child.stdin.on("error", () => {});
    child.stdout.setEncoding("latin1").on("data", (data) => {
      const lines = (text + data).split("\n");
      text = lines.pop().slice(-100);
      for (const line of lines.map((one) => one.trim())) {
        if (!mine()) return;
        if (line === "ready") { worked = true; this.#set(true, null); } else if (line === "denied") why = line; else if (line === "local") this.emit("local");
      }
    });
    const gone = () => {
      if (!mine()) return;
      this.#child = null;
      this.#set(false, WORDS[this.#platform][why] ?? WORDS[this.#platform].failed);
      if (worked) this.#again = setTimeout(() => this.start(), AGAIN); // one that never worked waits for the next start()
    };
    child.on("error", () => { why = "missing"; gone(); });
    child.on("close", gone);
  }
  /** Closing the line lets go of everything; killing comes only when that did not end it. What still waits here is thrown away: end() would send it first. */
  stop() {
    clearTimeout(this.#again);
    const child = this.#child;
    this.#child = null;
    this.#typed = this.#full = false;
    this.#set(false, null);
    if (!child) return;
    child.stdin.destroy();
    const late = setTimeout(() => child.kill("SIGKILL"), KILL);
    child.on("close", () => clearTimeout(late));
  }
  /** For the end of a session, a lock, or a right that was taken away: what is left of a text is not typed any more. Linux types slowly and does not say when it is done, so there any text counts. */
  rest() { if (this.#typed || this.#child?.stdin.writableLength > 0) { this.stop(); this.start(); } }

  move(x, y) { this.#write(LINE.move(x, y)); }
  button(name, down) { this.#write(LINE.button(BUTTONS.indexOf(name), down), !down); }
  /** In lines, 40 of the 120 units of a notch each. To the right is negative here and positive on both systems. */
  scroll(dx, dy) {
    const units = [-dx, dy].map((lines, i) => { const all = this.#rest[i] + lines * NOTCH, whole = Math.trunc(all); this.#rest[i] = all - whole; return whole; });
    if (units[0] || units[1]) this.#write(LINE.scroll(...units));
  }
  key(code, down) {
    const at = keyCode(this.#platform, code);
    return at !== undefined && (this.#write(LINE.key(at, down), !down) || null);
  }
  get slow() { return this.#platform === "linux"; }
  text(text) {
    const press = (code) => LINE.key(keyCode(this.#platform, code), true) + LINE.key(keyCode(this.#platform, code), false);
    const signs = [...text.replace(/\r\n?/g, "\n")].filter((sign) => /[\n\t]|[^\p{Cc}\p{Cs}]/u.test(sign));
    if (!signs.length) return true;
    if (!this.#write(signs.map((sign) => (sign === "\n" ? press("Enter") : sign === "\t" ? press("Tab") : LINE.sign(sign.codePointAt(0)))).join(""))) return false;
    this.#typed = this.slow;
    return true;
  }
  /** Nobody wants to have typed later what cannot be typed now. Letting go always goes in. After a refusal nothing goes in until all is typed: an Enter would run a command that lost its end. */
  #write(lines, always = false) {
    if (!this.#ready) return false;
    const waits = this.#child.stdin.writableLength;
    this.#full = this.#full ? waits > 0 : !always && waits > FULL;
    if (this.#full && !always) return false;
    this.#child.stdin.write(lines);
    return true;
  }
  #set(ready, problem) {
    if (ready === this.#ready && problem === this.#problem) return;
    this.#ready = ready; this.#problem = problem;
    this.emit("change");
  }
}
module.exports = { HelperSink, LINE, COMMANDS };
