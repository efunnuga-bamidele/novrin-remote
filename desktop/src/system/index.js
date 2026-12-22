// The real parts of Windows and Linux for a Host. Call it after Electron's app is ready:
//   new Host({ folder, name, sign, knownMacs, ...systemParts(require("electron")) })
"use strict";
const { createAct, LinuxLock, WindowsLock } = require("./commands");
const { ScreenSource } = require("./screen");
const { HelperSink } = require("./sink");
const { decide } = require("./wayland");

/** `refusal`: null, or a sentence why this computer cannot be shown. Then the host may not be turned on. */
function systemParts(electron, platform = process.platform, { env = process.env, argv = process.argv } = {}) {
  if (!["win32", "linux"].includes(platform)) throw new Error("This app is for Windows and Linux");
  const { clipboard, powerMonitor } = electron;
  return {
    refusal: decide({ platform, env, argv }).refusal,
    source: new ScreenSource({ electron }), sink: new HelperSink({ platform }), act: createAct({ platform }), lock: platform === "win32" ? new WindowsLock({ powerMonitor }) : new LinuxLock(),
    clipboard: { read: () => clipboard.readText(), write: (text) => clipboard.writeText(text) },
  };
}
module.exports = { systemParts };
