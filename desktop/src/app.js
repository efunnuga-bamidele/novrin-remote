// The program behind the pages: window, tray, sign, links. The pages are page/, shown under app://remote/.
"use strict";
const electron = require("electron");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { createBridge, listen } = require("./bridge");
const { Host } = require("./host");
const { createLinks, createQuit, watchWindow } = require("./life");
const { openMeeting } = require("./meeting/address");
const { Sign } = require("./sign");
const { createStart, BACKGROUND } = require("./start");
const { systemParts } = require("./system");
const { Viewer } = require("./viewer");

const { app, BrowserWindow, dialog, ipcMain, Menu, nativeImage, protocol, safeStorage, session, Tray } = electron;
const HOME = "app://remote/", PAGES = path.join(__dirname, "../page"), asset = (name) => path.join(__dirname, "../assets", name);
const TYPES = { ".html": "text/html", ".js": "text/javascript", ".css": "text/css", ".svg": "image/svg+xml" };
const HEADERS = {
  "Content-Security-Policy": "default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
  "X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer",
};
const isLink = (text) => typeof text === "string" && /^novrinremote:/i.test(text);
const linkIn = (args) => args.find(isLink);
const computerName = () => [...os.hostname().split(".")[0]].slice(0, 60).join("") || "Computer";

/** Only the files of the pages, by name. */
function servePage(request) {
  const url = new URL(request.url), name = url.pathname === "/" ? "index.html" : url.pathname.slice(1);
  if (request.method !== "GET" || url.host !== "remote" || !/^[a-z]+\.(html|js|css|svg)$/.test(name)) return new Response(null, { status: 404 });
  try {
    return new Response(fs.readFileSync(path.join(PAGES, name)), { headers: { ...HEADERS, "Content-Type": `${TYPES[path.extname(name)]}; charset=utf-8` } });
  } catch { return new Response(null, { status: 404 }); }
}
const systemAsk = async (win, options) => (await (win ? dialog.showMessageBox(win, options) : dialog.showMessageBox(options))).response === 1;

/**
 * For hidden runs and tests: `hidden` never shows a window, a sign or a tray; `ask(win, options)` replaces the system's question; `folder` is where
 * everything is kept; `parts` replaces what systemParts() gives to the host, and `parts.viewer` adds to the viewer's options.
 */
function start({ hidden = false, parts = null, ask = systemAsk, folder = null } = {}) {
  let win = null, loaded = null, tray = null, drawn = null, quitting = false, host, viewer, sign, bridge, leave, openLink;

  app.setName("Novrin Remote");
  app.setAppUserModelId("org.novrin.remote.desktop");
  if (!app.requestSingleInstanceLock()) { app.quit(); return null; }
  protocol.registerSchemesAsPrivileged([{ scheme: "app", privileges: { standard: true, secure: true } }]);

  /* ---------------- window ---------------- */

  function createWindow() {
    win = new BrowserWindow({
      show: false, width: 1180, height: 800, minWidth: 340, minHeight: 420, title: "Novrin Remote", icon: asset("icon.png"), backgroundColor: "#35071F", autoHideMenuBar: true,
      webPreferences: { preload: path.join(__dirname, "preload.js"), contextIsolation: true, sandbox: true, nodeIntegration: false, webviewTag: false, spellcheck: false, devTools: !app.isPackaged, offscreen: hidden },
    });
    const { webContents } = win;
    watchWindow(win, bridge);
    win.on("close", (event) => { if (!quitting) { event.preventDefault(); win.hide(); } });
    win.on("session-end", () => { quitting = true; });
    win.on("closed", () => { win = null; loaded = null; bridge.lost(); });
    webContents.on("render-process-gone", () => { if (!quitting && !webContents.isDestroyed()) loaded = webContents.loadURL(HOME).catch(() => {}); });
    webContents.on("context-menu", (_event, { isEditable, selectionText }) => {
      if (isEditable || selectionText) Menu.buildFromTemplate((isEditable ? ["cut", "copy", "paste", "selectAll"] : ["copy"]).map((role) => ({ role }))).popup({ window: win });
    });
    loaded = win.loadURL(HOME);
  }
  async function show() {
    if (!win) createWindow();
    if (!hidden) { if (win.isMinimized()) win.restore(); win.show(); win.focus(); }
    await loaded;
  }
  const send = (what) => { if (win && !win.isDestroyed()) win.webContents.send("remote-event", what); };
  function lockDown() {
    protocol.handle("app", servePage);
    const ses = session.defaultSession;
    ses.setPermissionRequestHandler((_contents, _what, done) => done(false));
    ses.setPermissionCheckHandler(() => false);
    ses.setDevicePermissionHandler(() => false);
    ses.webRequest.onBeforeRequest(({ url }, done) => done({ cancel: !url.startsWith(HOME) && !url.startsWith("devtools:") }));
    ses.on("will-download", (event) => event.preventDefault());
  }
  app.on("web-contents-created", (_event, contents) => {
    for (const what of ["will-navigate", "will-frame-navigate", "will-redirect", "will-attach-webview"]) contents.on(what, (event) => event.preventDefault());
    contents.setWindowOpenHandler(() => ({ action: "deny" }));
  });
  listen(ipcMain, "remote", { home: HOME, contents: () => (win ? [win.webContents] : []) }, (name, args) => bridge.answer(name, args));
  listen(ipcMain, "remote-sign", { home: `${HOME}sign.html`, contents: () => sign?.contents() ?? [] }, (name) => { if (name === "disconnect") host.disconnect(); });

  /* ---------------- tray ---------------- */

  function trayMenu() {
    const { on, connected } = host.state();
    return [
      ...(connected ? [{ label: `${connected.name} sees this computer`.replaceAll("&", "&&"), enabled: false }, { label: "Disconnect", click: () => host.disconnect() }, { type: "separator" }] : []),
      { label: "Open Novrin Remote", click: () => show() },
      { label: "Let my devices see this computer", type: "checkbox", checked: on, click: () => turn(!on) },
      { label: "Quit", click: () => app.quit() },
    ];
  }
  async function turn(on) {
    const { problem } = await bridge.answer(on ? "turnOn" : "turnOff", []);
    drawn = null; // the click has moved the check mark already
    drawTray();
    if (problem) await ask(win, { type: "warning", message: host.state().on ? "This computer can be seen" : "This computer cannot be seen", detail: problem.message, buttons: ["Close"] });
  }
  /** Only when it says something else: a new menu closes the one that is open. */
  function drawTray() {
    if (!tray) return;
    const items = trayMenu(), says = JSON.stringify(items), { connected } = host.state();
    if (says === drawn) return;
    drawn = says;
    tray.setImage(nativeImage.createFromPath(asset(connected ? "tray-connected.png" : "tray.png")));
    tray.setToolTip(connected ? `Novrin Remote: ${connected.name} sees this computer` : "Novrin Remote");
    tray.setContextMenu(Menu.buildFromTemplate(items));
  }

  /* ---------------- life ---------------- */

  app.on("second-instance", (_event, argv) => ready.then(() => { const link = linkIn(argv); if (link) openLink(link); else show(); }));
  app.on("open-url", (event, link) => { event.preventDefault(); ready.then(() => openLink(link)); });
  app.on("before-quit", (event) => { quitting = true; leave?.(event); });
  app.on("window-all-closed", () => {});
  app.on("activate", () => ready.then(() => show()));

  const ready = app.whenReady().then(async () => {
    if (process.platform !== "darwin") Menu.setApplicationMenu(null);
    lockDown();
    const { viewer: viewerParts, ...hostParts } = parts ?? systemParts(electron), kept = folder ?? app.getPath("userData"), name = computerName(), meeting = openMeeting(kept);
    const starter = createStart({ app });
    starter.prepare();
    viewer = new Viewer({ folder: path.join(kept, "viewer"), safeStorage, name, meeting, ...viewerParts });
    sign = new Sign({ electron: { BrowserWindow, screen: electron.screen }, page: `${HOME}sign.html`, hidden, disconnect: () => host.disconnect() });
    host = new Host({ folder: path.join(kept, "host"), name, sign, meeting, knownMacs: () => viewer.knownMacs(), ...hostParts });
    bridge = createBridge({ host, viewer, meeting, start: starter, clipboard: hostParts.clipboard, send, quit: () => app.quit() });
    leave = createQuit({ app, viewer, host });
    openLink = createLinks({ show, ask: (options) => ask(win, options), pair: async (link) => {
      const before = new Set(viewer.computers().map((one) => one.id)), answer = await bridge.answer("pair", [{ link }]);
      if (answer.data) send({ event: "added", id: answer.data, again: before.has(answer.data) });
      return answer;
    } });
    if (!hidden) {
      tray = new Tray(nativeImage.createFromPath(asset("tray.png")));
      tray.on("click", () => show());
      host.on("change", drawTray);
      drawTray();
    }
    bridge.startHost();
    const link = linkIn(process.argv);
    if (link) openLink(link); else if (!process.argv.includes(BACKGROUND)) await show();
  });
  return { ready, show, trayMenu, openLink: (link) => openLink(link), window: () => win, host: () => host, viewer: () => viewer, sign: () => sign };
}
module.exports = { start };
