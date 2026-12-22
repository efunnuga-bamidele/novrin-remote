// Starting with the computer, and `novrinremote:` links for the AppImage, which nobody installs.
"use strict";
const { execFile } = require("node:child_process");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { ownAppImage } = require("./appimage");

const BACKGROUND = "--background";
/** A program for the Exec line of a .desktop file: quoted, and then escaped as every value there. */
const quoted = (program) => `"${program.replace(/["`$\\]/g, "\\$&").replaceAll("\\", "\\\\").replaceAll("%", "%%")}"`;
const entry = (program, argument, ...lines) => ["[Desktop Entry]", "Type=Application", "Name=Novrin Remote", "Icon=novrin-remote", "Terminal=false", `Exec=${quoted(program)} ${argument}`, ...lines, ""].join("\n");
const readOr = (file) => { try { return fs.readFileSync(file, "utf8"); } catch { return null; } };
/** Written next to it and then moved, so a full disk never leaves half a file. */
function put(file, text) {
  if (readOr(file) === text) return;
  const next = path.join(path.dirname(file), `.${path.basename(file)}.new`);
  fs.mkdirSync(path.dirname(file), { recursive: true });
  try { fs.writeFileSync(next, text); fs.renameSync(next, file); } catch (error) { fs.rmSync(next, { force: true }); throw error; }
}
/** Desktops switch an entry off by writing one of these lines into it. */
const isOff = (text) => /^\s*(?:Hidden\s*=\s*true|X-GNOME-Autostart-enabled\s*=\s*false)\s*$/im.test(text);

/** `prepare` never throws, because the app must open without it; `trouble` is then what to tell. */
function createStart({ app, platform = process.platform, env = process.env, home = os.homedir(), run = execFile, execPath = process.execPath }) {
  const image = ownAppImage(env, execPath), program = image ?? execPath;
  if (!app.isPackaged || !["win32", "linux"].includes(platform)) return { can: false, isOn: () => false, set() {}, prepare() {} };
  if (platform === "win32") {
    const login = { name: "Novrin Remote", path: process.execPath, args: [BACKGROUND] };
    return {
      can: true,
      isOn: () => app.getLoginItemSettings(login).openAtLogin,
      set: (on) => app.setLoginItemSettings({ ...login, openAtLogin: on }),
      prepare: () => app.setAsDefaultProtocolClient("novrinremote"),
    };
  }
  const file = path.join(env.XDG_CONFIG_HOME || path.join(home, ".config"), "autostart", "novrin-remote.desktop");
  const autostart = entry(program, BACKGROUND, "X-GNOME-Autostart-enabled=true");
  const isOn = () => { const text = readOr(file); return text !== null && !isOff(text); };
  const attempt = (what, work) => { try { work(); return null; } catch { return `The setting for ${what} could not be saved. Is the disk full, or its folder locked?`; } };
  return {
    can: true,
    trouble: null,
    isOn,
    set(on) { if (on) put(file, autostart); else fs.rmSync(file, { force: true }); this.trouble = null; },
    prepare() {
      const start = attempt("starting with the computer", () => { if (isOn()) put(file, autostart); }); // the AppImage may lie somewhere else now
      const links = image ? attempt("opening pairing links", () => { // the rpm brings its own entry
        const name = "novrin-remote-link.desktop";
        put(path.join(env.XDG_DATA_HOME || path.join(home, ".local", "share"), "applications", name), entry(program, "%u", "NoDisplay=true", "MimeType=x-scheme-handler/novrinremote;"));
        run("xdg-mime", ["default", name, "x-scheme-handler/novrinremote"], () => {});
      }) : null;
      this.trouble = [start, links].filter(Boolean).join(" ") || null;
    },
  };
}
module.exports = { createStart, BACKGROUND };
