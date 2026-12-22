// The visible sign: a bar on every display for as long as somebody sees this computer. No bar, no connection.
"use strict";
const path = require("node:path");
const { Trouble } = require("./trouble");

const WIDTH = 460, HEIGHT = 44, TRIES = 3;
const wait = (ms) => new Promise((done) => setTimeout(done, ms));
const placeOn = ({ workArea: area }) => { const width = Math.min(WIDTH, area.width); return { x: Math.round(area.x + (area.width - width) / 2), y: area.y, width, height: HEIGHT }; };

class Sign {
  #options; #bars = new Map(); #who = null; #turn = 0; #losses = 0;

  /** `electron`: { BrowserWindow, screen }; `page`: the address of the bar; `disconnect()` ends the connection; `hidden`: nothing comes on the screen, for hidden runs. */
  constructor({ electron, page, disconnect, hidden = false, limit = 2000 }) {
    this.#options = { ...electron, page, disconnect, hidden, limit };
    for (const event of ["display-added", "display-removed", "display-metrics-changed"]) electron.screen.on(event, () => this.#keep());
  }

  /** The bars that may ask for the end of the connection. */
  contents() { return [...this.#bars.values()].map(({ win }) => win.webContents); }

  /** Resolves when the bars are really there, on every display. */
  async show(who) {
    this.hide();
    const turn = this.#turn;
    this.#who = who;
    this.#losses = 0;
    try {
      this.#follow();
      for (let coming; (coming = [...this.#bars.values()].filter((bar) => !bar.up)).length > 0;) await Promise.all(coming.map((bar) => bar.ready)); // a display may come meanwhile
      if (turn !== this.#turn) throw new Trouble("stopped");
      if (this.#bars.size === 0) throw new Error("There is no display for the sign");
    } catch (error) {
      if (turn === this.#turn) this.hide();
      throw error;
    }
  }
  hide() {
    this.#turn += 1;
    this.#who = null;
    for (const bar of this.#bars.values()) bar.drop(new Trouble("stopped")); // the other device left: nothing went wrong
    this.#bars.clear();
  }

  /** One bar for each display that is there now. */
  #follow() {
    const displays = this.#options.screen.getAllDisplays();
    for (const [id, bar] of this.#bars) if (!displays.some((one) => one.id === id)) { this.#bars.delete(id); bar.drop(null); }
    for (const display of displays) {
      const bar = this.#bars.get(display.id);
      if (bar) bar.win.setBounds(placeOn(display)); else this.#put(display);
    }
  }
  /** The same while somebody is connected: what cannot be put back ends the connection. */
  #keep() {
    if (!this.#who) return;
    const turn = this.#turn, fail = (error) => { if (turn === this.#turn) { console.error(error); this.#options.disconnect(); } };
    try { this.#follow(); } catch (error) { return fail(error); }
    for (const bar of this.#bars.values()) if (!bar.up) bar.ready.catch(fail);
  }
  #put(display) {
    const { BrowserWindow, page, hidden } = this.#options, bounds = placeOn(display);
    const win = new BrowserWindow({
      ...bounds, show: false, frame: false, title: "Novrin Remote", backgroundColor: "#7a1f1f", alwaysOnTop: true, focusable: false, skipTaskbar: true,
      closable: false, minimizable: false, maximizable: false, resizable: false, movable: false, fullscreenable: false,
      webPreferences: { preload: path.join(__dirname, "sign-preload.js"), contextIsolation: true, sandbox: true, nodeIntegration: false, webviewTag: false, spellcheck: false, backgroundThrottling: false, devTools: false },
    });
    const bar = { win, up: false }, id = display.id;
    const gone = new Promise((done, fail) => { bar.drop = (error) => { if (error) fail(error); else done(); if (!win.isDestroyed()) win.destroy(); }; });
    this.#bars.set(id, bar);
    win.on("close", (event) => { if (this.#bars.get(id) === bar) event.preventDefault(); });
    win.on("closed", () => this.#lost(id, bar));
    win.webContents.on("render-process-gone", () => this.#lost(id, bar));
    if (!hidden) for (const event of ["hide", "minimize"]) win.on(event, () => { if (bar.up && this.#bars.get(id) === bar) this.#raise(win).catch(() => this.#lost(id, bar)); });
    // The name comes from the other device: it goes along as data, and the page shows it as text.
    const load = async () => { await win.loadURL(`${page}#${encodeURIComponent(this.#who.name)}`); if (!hidden) await this.#raise(win); bar.up = true; };
    bar.ready = Promise.race([load(), gone]);
    bar.ready.catch(() => {}); // whoever waits for it hears it too
  }
  async #raise(win) {
    win.setAlwaysOnTop(true, "screen-saver");
    win.setVisibleOnAllWorkspaces(true);
    win.showInactive();
    for (const end = Date.now() + this.#options.limit; !win.isVisible(); await wait(20)) if (Date.now() > end) throw new Error("The sign does not come on the screen");
  }
  #lost(id, bar) {
    if (this.#bars.get(id) !== bar) return;
    this.#bars.delete(id);
    bar.drop(new Error("The bar is gone"));
    if (!bar.up) return; // it was still coming, and whoever waits for it knows now
    this.#losses += 1;
    if (this.#losses > TRIES) { console.error("The sign was lost too often"); this.#options.disconnect(); } else this.#keep();
  }
}
module.exports = { Sign };
