// Under native Wayland a window can neither choose its place nor stay on top, so other windows could cover the sign that somebody is watching.
// Under X11 (Xwayland) it can. Electron picks between the two before the first line of the app runs: only the real command line decides.
"use strict";
const { ownAppImage } = require("../appimage");

const X11 = "--ozone-platform=x11", ONCE = "NOVRIN_REMOTE_RELAUNCHED";
const REFUSAL = "This computer cannot be shown: under Wayland other windows could cover the sign that somebody is watching. Install Xwayland, or sign in with X11, and start Novrin Remote again.";
const isWayland = (env = process.env, platform = process.platform) => platform === "linux" && (env.XDG_SESSION_TYPE === "wayland" || Boolean(env.WAYLAND_DISPLAY));
/** What the command line says, as Chromium reads it: one dash or two, the last one counts, nothing after "--". Undefined when it says nothing. */
function ozone(argv) {
  const end = argv.indexOf("--"), found = argv.slice(1, end < 0 ? undefined : end).map((one) => /^--?ozone-platform(?:=(.*))?$/s.exec(one)).filter(Boolean).at(-1);
  return found && (found[1] ?? "");
}

/**
 * `relaunch`: what app.relaunch() is to be given, or null when the app goes on as it is. Without DISPLAY it does: it can still see others.
 * `refusal`: null, or why this computer cannot be shown.
 */
function decide({ platform = process.platform, env = process.env, argv = process.argv, execPath = process.execPath } = {}) {
  const wayland = isWayland(env, platform), said = ozone(argv), again = wayland && Boolean(env.DISPLAY) && said === undefined && !env[ONCE];
  const program = ownAppImage(env, execPath);
  return {
    // In front: what comes after a link or a "--" may not count.
    relaunch: again ? { args: [X11, ...argv.slice(1)], ...(program && { execPath: program }) } : null,
    refusal: wayland && said !== "x11" ? REFUSAL : null,
  };
}
/** True when the app starts anew under X11 and this one ends. The mark goes on to the new one: should the switch get lost on the way, it stops there. */
function restartOnX11(app, { platform, env = process.env, argv } = {}) {
  const { relaunch } = decide({ platform, env, argv });
  if (!relaunch) return false;
  env[ONCE] = "1";
  app.relaunch(relaunch);
  app.exit(0);
  return true;
}
module.exports = { decide, isWayland, restartOnX11 };
