// Lock and sleep by fixed commands, and whether the computer is locked. Nothing that came over the network gets in here except the choice between the two.
"use strict";
const { execFile } = require("node:child_process");
const { EventEmitter } = require("node:events");
const path = require("node:path");

const windowsTool = (...parts) => path.win32.join(/^[A-Za-z]:\\[^"%]*$/.test(process.env.SystemRoot ?? "") ? process.env.SystemRoot : "C:\\Windows", "System32", ...parts);
const LOGINCTL = "/usr/bin/loginctl", POLL = 2000;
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

/** Windows tells. */
class WindowsLock extends EventEmitter {
  #is;
  constructor({ powerMonitor }) {
    super();
    this.#is = powerMonitor.getSystemIdleState(60) === "locked";
    for (const [event, is] of [["lock-screen", true], ["unlock-screen", false]]) powerMonitor.on(event, () => { if (this.#is !== is) { this.#is = is; this.emit("change"); } });
  }
  locked() { return this.#is; }
}
/** Linux is asked every two seconds while the host is on. Where the desktop does not set the hint, this never says "locked". */
class LinuxLock extends EventEmitter {
  #is = false; #timer = null; #run; #env; #round = 0;
  constructor({ run = runFile, env } = {}) { super(); this.#run = run; this.#env = env; }
  locked() { return this.#is; }
  start() { this.stop(); this.#ask(this.#round); }
  stop() { this.#round += 1; clearTimeout(this.#timer); }
  async #ask(round) {
    let is = false;
    try { is = await this.#run(LOGINCTL, ["show-session", await sessionId(this.#run, this.#env), "-p", "LockedHint", "--value"]) === "yes"; } catch { is = this.#is; }
    if (round !== this.#round) return;
    this.#timer = setTimeout(() => this.#ask(round), POLL);
    if (is !== this.#is) { this.#is = is; this.emit("change"); }
  }
}
module.exports = { createAct, WindowsLock, LinuxLock, windowsTool };
