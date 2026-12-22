// Lock and sleep by fixed commands, and whether the computer is locked. Nothing that came over the network gets in here except the choice between the two.
"use strict";
const { execFile } = require("node:child_process");
const { EventEmitter } = require("node:events");
const path = require("node:path");

const windowsTool = (...parts) => path.win32.join(/^[A-Za-z]:\\[^"%]*$/.test(process.env.SystemRoot ?? "") ? process.env.SystemRoot : "C:\\Windows", "System32", ...parts);
const LOGINCTL = "/usr/bin/loginctl", POLL = 2000, LIMIT = 3000;
const runFile = (file, args) => new Promise((done, failed) => execFile(file, args, { windowsHide: true, timeout: 10000 }, (error, out) => (error ? failed(error) : done(out.trim()))));

/** The session of this person at the screen. An app that the desktop started is not always inside it itself. */
async function sessionId(run, env = process.env) {
  const id = env.XDG_SESSION_ID ?? await run(LOGINCTL, ["show-user", String(process.getuid()), "-p", "Display", "--value"]);
  if (!/^[A-Za-z0-9]{1,32}$/.test(id)) throw new Error("No session at the screen was found");
  return id;
}
const ACTS = {
  win32: {
    lock: async () => [windowsTool("rundll32.exe"), ["user32.dll,LockWorkStation"]],
    // Not powrprof through rundll32: that hibernates where hibernation is on.
    sleep: async () => [windowsTool("WindowsPowerShell", "v1.0", "powershell.exe"), ["-NoProfile", "-NonInteractive", "-Command", "Add-Type -AssemblyName System.Windows.Forms; if (-not [System.Windows.Forms.Application]::SetSuspendState('Suspend', $false, $false)) { exit 1 }"]],
  },
  linux: { lock: async (run, env) => [LOGINCTL, ["lock-session", await sessionId(run, env)]], sleep: async () => ["/usr/bin/systemctl", ["suspend"]] },
};
/** `act` of a host: act("lock") or act("sleep"). */
function createAct({ platform = process.platform, run = runFile, env } = {}) {
  const acts = new Map(Object.entries(ACTS[platform] ?? {}));
  return async (name) => { if (!acts.has(name)) throw new Error("No such action"); await run(...await acts.get(name)(run, env)); };
}

/**
 * Whether this computer is locked. `unknown`: it cannot be found out, or nobody has answered yet; locked() is then true, so that nobody takes it for open.
 * "change": one of the two is new. start() is fulfilled, never rejected, once there was a first answer or it is clear that none comes.
 */
class Lock extends EventEmitter {
  #is = null;
  get unknown() { return this.#is === null; }
  locked() { return this.#is !== false; }
  /** true, false, or null for unknown. */
  tell(is) { if (is !== this.#is) { this.#is = is; this.emit("change"); } }
  /** Without an event. */
  forget() { this.#is = null; }
}
/** Windows tells. But a screen saver looks like a lock when it is asked, and its end is not told: so it is asked again until it says open. */
class WindowsLock extends Lock {
  #power; #again; #timer = null;
  constructor({ powerMonitor, again = 5000 }) {
    super();
    this.#power = powerMonitor; this.#again = again;
    this.#ask();
    powerMonitor.on("lock-screen", () => this.tell(true));
    powerMonitor.on("unlock-screen", () => this.tell(false));
  }
  async start() { this.stop(); this.#timer = setInterval(() => { if (this.locked()) this.#ask(); }, this.#again); this.#ask(); }
  stop() { clearInterval(this.#timer); }
  #ask() { const said = this.#power.getSystemIdleState(60); this.tell(said === "locked" ? true : ["active", "idle"].includes(said) ? false : null); }
}
/** Linux is asked every two seconds while the host is on. Where the desktop does not set the hint, systemd answers "no", and nothing tells that from an open screen. */
class LinuxLock extends Lock {
  #timer = null; #run; #env; #limit; #round = 0;
  constructor({ run = runFile, env, limit = LIMIT } = {}) { super(); this.#run = run; this.#env = env; this.#limit = limit; }
  start() { this.stop(); return this.#ask(this.#round); }
  /** What was true then may not be true at the next start. */
  stop() { this.#round += 1; clearTimeout(this.#timer); this.forget(); }
  async #ask(round) {
    let late;
    const said = await Promise.race([this.#hint().catch(() => null), new Promise((done) => { late = setTimeout(done, this.#limit, null); })]);
    clearTimeout(late);
    if (round !== this.#round) return;
    this.#timer = setTimeout(() => this.#ask(round), POLL);
    this.tell(said === "yes" ? true : said === "no" ? false : null);
  }
  async #hint() { return this.#run(LOGINCTL, ["show-session", await sessionId(this.#run, this.#env), "-p", "LockedHint", "--value"]); }
}
module.exports = { createAct, WindowsLock, LinuxLock, windowsTool };
