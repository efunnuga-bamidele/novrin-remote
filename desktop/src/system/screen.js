// The screen of this computer as the source of a host (see host/session.js). A hidden window without any right but this one takes the pictures.
"use strict";
const { EventEmitter } = require("node:events");
const path = require("node:path");
const { Trouble } = require("../trouble");

const PATIENCE = 4000, CALM = 200, SHARED = "shared", CLOSE = 3;
const isWayland = (env = process.env) => process.platform === "linux" && (env.XDG_SESSION_TYPE === "wayland" || Boolean(env.WAYLAND_DISPLAY));

/**
 * `electron`: the module. `wayland`: the system itself asks at the computer which screen may be seen; the answer holds until close().
 * `choose(id)`: what the window is given for a screen; other than desktopCapturer's only when trying.
 * Event "screens": screens() is new.
 */
class ScreenSource extends EventEmitter {
  #electron; #wayland; #choose; #window = null; #gone = null; #asked = new Map(); #ids = 0; #opened = null; #opening = null; #wanted = null; #refused = false; #shared = null;
  #turn = 0; #line = Promise.resolve(); #lost = false; #calm = null; #watch;
  constructor({ electron, wayland = isWayland(), choose }) {
    super();
    this.#electron = electron; this.#wayland = wayland; this.#choose = choose ?? ((id) => this.#find(id));
    this.#watch = () => { clearTimeout(this.#calm); this.#calm = setTimeout(() => this.emit("screens"), CALM); };
    for (const event of ["display-added", "display-removed", "display-metrics-changed"]) electron.screen.on(event, this.#watch);
  }

  /* ---------------- for the host ---------------- */

  screens() {
    const all = this.#displays();
    if (!this.#wayland) return all;
    // Which screen was chosen is not told. Its size says it, unless two are equally large.
    const { width, height } = this.#shared ?? {}, near = (one) => Math.abs(one.width - width) <= CLOSE && Math.abs(one.height - height) <= CLOSE;
    const here = all.find((one) => near(one) || near(one.bounds)) ?? all.find((one) => one.main) ?? all[0];
    return here ? [{ ...here, id: SHARED, name: "Shared screen", main: true, ...(this.#shared && { width, height }) }] : [];
  }
  layout() { return this.#displays(); }
  /** Where the system asks, it asks now. */
  async prepare() {
    if (!this.#wayland) return;
    const turn = this.#turn;
    try { await this.#open(SHARED); } catch (error) { if (this.#window || turn === this.#turn) throw error; }
  }
  /** One at a time. When a newer one or stop() came meanwhile, the older one gives null, and the next picture is a whole one. */
  grab(what) {
    const turn = ++this.#turn, done = this.#line.then(() => (turn === this.#turn ? this.#take(what, turn) : null));
    this.#line = done.catch(() => {});
    return done;
  }
  /** Ends the capture, unless a new grab() follows at once. Under Wayland it stays, or the system would ask again. */
  stop() {
    const turn = ++this.#turn;
    this.#lost = true;
    if (!this.#wayland) this.#line = this.#line.then(() => { if (turn === this.#turn && this.#opened !== null) { this.#opened = null; return this.#ask("shut"); } }).catch(() => {});
  }
  /** The host is off: nothing of the screen is taken any more, and the window is gone. */
  close() { this.#turn += 1; this.#window?.destroy(); this.#leave(); }

  /* ---------------- pictures ---------------- */

  async #take({ screen, maxSide, quality, whole }, turn) {
    const id = this.#wayland ? SHARED : screen;
    if (this.#opened !== id) {
      this.#lost = true;
      const opening = this.#open(id);
      let timer;
      // Nobody may be there to answer the system's question. The viewer is told; the question stays.
      const late = new Promise((_, failed) => { if (this.#wayland) timer = setTimeout(() => failed(new Trouble("no_screen_permission")), PATIENCE); });
      try { await Promise.race([opening, late]); } finally { clearTimeout(timer); }
    }
    if (turn !== this.#turn) return null;
    const all = whole || this.#lost, picture = await this.#ask("grab", { maxSide, quality, whole: all });
    if (turn !== this.#turn) { this.#lost = true; return null; }
    if (!picture) return null;
    if (all) this.#lost = false;
    const { from, parts, ...rest } = picture;
    this.#size(from);
    return { ...rest, parts: parts.map(({ jpeg, ...place }) => ({ ...place, jpeg: Buffer.from(jpeg) })) };
  }
  #size({ width, height }) {
    if (!this.#wayland || (this.#shared?.width === width && this.#shared.height === height)) return;
    this.#shared = { width, height };
    this.#watch();
  }
  /** Two that want the same share one question. */
  #open(id) {
    if (this.#opening?.id === id) return this.#opening.done;
    const done = (async () => {
      const page = await this.#page();
      this.#opened = null;
      this.#wanted = id;
      this.#refused = false;
      let size;
      try { size = await Promise.race([page.webContents.executeJavaScript("openScreen().then((size) => ({ size }), (error) => ({ name: error.name }))", true), this.#gone]); } finally { this.#wanted = null; }
      if (size.name) throw this.#refused || size.name === "NotAllowedError" ? new Trouble("no_screen_permission") : new Trouble("internal", `The screen could not be taken: ${size.name}`);
      this.#opened = id;
      this.#size(size.size);
    })();
    const opening = this.#opening = { id, done };
    done.catch(() => {}).finally(() => { if (this.#opening === opening) this.#opening = null; });
    return done;
  }
  async #ask(what, options) {
    const page = await this.#page(), id = ++this.#ids;
    return Promise.race([new Promise((done, failed) => { this.#asked.set(id, { done, failed }); page.webContents.send("ask", id, what, options); }), this.#gone]).finally(() => this.#asked.delete(id));
  }

  /* ---------------- the hidden window ---------------- */

  async #page() {
    if (this.#window) { await this.#window.ready; return this.#window; }
    const { BrowserWindow, session } = this.#electron, own = session.fromPartition("novrin-remote-screen");
    // Electron calls a screen "media" too, but names no camera and no microphone then.
    own.setPermissionRequestHandler((page, right, answer, { mediaTypes = [] }) => answer(["media", "display-capture"].includes(right) && !mediaTypes.length && this.#wanted !== null && page === window.webContents));
    own.setDisplayMediaRequestHandler(async (request, answer) => {
      let video = null;
      try { if (this.#wanted !== null && request.frame === window.webContents.mainFrame) video = await this.#choose(this.#wanted); } catch { /* no is the answer */ }
      this.#refused = !video;
      try { answer(video ? { video } : null); } catch { /* the window hears of it by itself */ }
    });
    const window = new BrowserWindow({ show: false, width: 200, height: 200, skipTaskbar: true, focusable: false, webPreferences: { session: own, preload: path.join(__dirname, "capture-preload.js"), sandbox: true, contextIsolation: true, nodeIntegration: false, backgroundThrottling: false } });
    const { webContents } = window;
    this.#window = window;
    this.#gone = new Promise((_, failed) => {
      const over = () => { failed(new Trouble("stopped")); if (this.#window === window) this.#leave(); };
      window.on("closed", over);
      webContents.on("render-process-gone", () => { over(); window.destroy(); });
    });
    this.#gone.catch(() => {});
    webContents.setWindowOpenHandler(() => ({ action: "deny" }));
    webContents.on("will-navigate", (event) => event.preventDefault());
    webContents.ipc.on("answer", (_, id, name, result) => { const one = this.#asked.get(id); if (name) one?.failed(new Trouble("internal", `The picture could not be made: ${name}`)); else one?.done(result); });
    // The screen was unplugged, or the person ended it in the system's own window.
    webContents.ipc.on("ended", () => { this.#opened = null; });
    window.ready = Promise.race([window.loadFile(path.join(__dirname, "capture.html")), this.#gone]);
    window.ready.catch(() => {});
    await window.ready;
    return window;
  }
  #leave() { this.#window = this.#opened = this.#opening = this.#shared = null; this.#lost = true; }

  /* ---------------- screens ---------------- */

  /** Windows wants places in real pixels; Linux desktops lay their screens out in their own units, and only the proportions count. */
  #displays() {
    const { screen } = this.#electron, main = screen.getPrimaryDisplay().id;
    return screen.getAllDisplays().map((one, i) => {
      const { x, y, width, height } = process.platform === "win32" ? screen.dipToScreenRect(null, one.bounds) : one.bounds;
      return { id: String(one.id), name: one.label || `Screen ${i + 1}`, width: Math.round(one.bounds.width * one.scaleFactor), height: Math.round(one.bounds.height * one.scaleFactor), main: one.id === main, bounds: { x, y, width, height } };
    });
  }
  async #find(id) {
    const sources = await this.#electron.desktopCapturer.getSources({ types: ["screen"], thumbnailSize: { width: 0, height: 0 } }), all = this.#electron.screen.getAllDisplays();
    if (this.#wayland) return sources[0];
    return sources.find((one) => one.display_id === id) ?? (sources.length === all.length ? sources[all.findIndex((one) => String(one.id) === id)] : undefined);
  }
}
module.exports = { ScreenSource, isWayland };
