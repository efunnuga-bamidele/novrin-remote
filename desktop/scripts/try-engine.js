// A hidden run inside Electron: `npm run try:engine`. The screen part gets a small web page in place of a screen, so nothing of this computer is taken,
// nothing is moved or typed, and host and viewer speak over 127.0.0.1. Ends with code 0 when one changed tile arrived.
"use strict";
const electron = require("electron");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { Host } = require("../src/host");
const { ScreenSource } = require("../src/system/screen");
const { Viewer } = require("../src/viewer");

const { app, BrowserWindow, nativeImage, session } = electron, folder = fs.mkdtempSync(path.join(os.tmpdir(), "novrin-remote-try-"));
app.commandLine.appendSwitch("use-mock-keychain");
app.setPath("userData", path.join(folder, "electron"));
app.setActivationPolicy?.("accessory");
app.on("window-all-closed", () => {});
const wait = (ms) => new Promise((done) => setTimeout(done, ms));
async function until(check, what) { for (const end = Date.now() + 10000; Date.now() < end; await wait(20)) { const value = await check(); if (value) return value; } throw new Error(`Never happened: ${what}`); }

const WIDTH = 640, HEIGHT = 384, PAGE = `<!doctype html><style>*{margin:0}body{background:#234}div{position:absolute;left:140px;top:76px;width:30px;height:30px;background:#fff}</style><div></div>`;
const display = { id: 1, label: "A web page", bounds: { x: 0, y: 0, width: WIDTH, height: HEIGHT }, scaleFactor: 1 };

async function run() {
  const page = new BrowserWindow({ show: false, width: WIDTH, height: HEIGHT, useContentSize: true, frame: false, webPreferences: { sandbox: true, backgroundThrottling: false } });
  await page.loadURL(`data:text/html,${encodeURIComponent(PAGE)}`);
  const color = (value) => page.webContents.executeJavaScript(`document.querySelector("div").style.background = "${value}"`);
  let chosen = 0, no = false;
  const source = new ScreenSource({ electron: { BrowserWindow, session, screen: { on() {}, getPrimaryDisplay: () => display, getAllDisplays: () => [display] } }, wayland: false, choose: () => { chosen += 1; return no ? null : page.webContents.mainFrame; } });
  const nothing = () => {}, signs = [];
  const host = new Host({ folder: path.join(folder, "host"), name: "Try", system: "linux", port: 0, bind: "127.0.0.1", interfaces: {}, source, sink: { move: nothing, button: nothing, scroll: nothing, key: () => false, text: nothing }, clipboard: { read: () => "", write: nothing }, act: nothing, sign: { show: () => signs.push("show"), hide: () => signs.push("hide") } });
  const plain = { isEncryptionAvailable: () => true, getSelectedStorageBackend: () => "gnome_libsecret", encryptString: (text) => Buffer.from(text), decryptString: (data) => data.toString() };
  const viewer = new Viewer({ folder: path.join(folder, "viewer"), safeStorage: plain, name: "Try viewer", platform: "linux", interfaces: {}, wake: async () => 0 });
  host.on("trouble", (error) => console.error("trouble:", error));
  await host.turnOn();
  const id = await viewer.pair({ address: `127.0.0.1:${host.state().port}`, code: host.startPairing().code });
  const seen = viewer.connect(id, { view: { maxSide: WIDTH, fps: 30, quality: 80 } }), pictures = [];
  seen.on("picture", (picture) => { pictures.push(picture); seen.drawn(picture.id); });
  const first = await until(() => pictures[0], "the first picture");
  assert.deepEqual([first.whole, first.width, first.height, first.parts.length], [true, WIDTH, HEIGHT, 1]);
  await wait(1000);
  const quiet = pictures.length;
  await wait(500);
  assert.equal(pictures.length, quiet, "nothing changed, but a picture came");
  await color("#f00");
  const next = await until(() => pictures[quiet], "the changed tile");
  assert.equal(next.whole, false);
  assert.deepEqual(next.parts.map(({ x, y, w, h }) => ({ x, y, w, h })), [{ x: 128, y: 64, w: 64, h: 64 }]);
  const image = nativeImage.createFromBuffer(next.parts[0].jpeg), [blue, green, red] = image.toBitmap().subarray((27 * image.getSize().width + 27) * 4); // the middle of the box
  assert.ok(red > 200 && green < 60 && blue < 60, `not red: ${red} ${green} ${blue}`);
  seen.end();
  await until(() => signs.at(-1) === "hide", "the sign goes away");

  // Without a session: a second grab() while one runs, stop() in the middle, and what was dropped comes with the next one.
  const what = { screen: "1", maxSide: WIDTH, quality: 60, whole: true };
  const [older, newer] = await Promise.all([source.grab(what), source.grab(what)]);
  assert.ok(older === null && newer.whole);
  await color("#0f0");
  await wait(300);
  const dropped = source.grab({ ...what, whole: false });
  source.stop();
  assert.equal(await dropped, null);
  assert.ok((await source.grab({ ...what, whole: false })).whole);
  assert.equal(chosen >= 2, true);
  const late = source.grab(what);
  source.close();
  assert.equal(await late.catch((error) => error.kind) ?? "stopped", "stopped");
  no = true; // as when somebody says no to the system's question
  await assert.rejects(source.grab(what), { kind: "no_screen_permission" });
  no = false;
  assert.ok((await source.grab(what)).whole);
  await host.close();
  viewer.close();
  page.destroy();
  assert.equal(BrowserWindow.getAllWindows().length, 0);
  console.log("The engine works: one changed tile arrived.");
}
const limit = setTimeout(() => { console.error("Took too long"); app.exit(2); }, 50000);
app.whenReady().then(run).then(() => 0, (error) => { console.error(error); return 1; }).then((code) => { clearTimeout(limit); fs.rmSync(folder, { recursive: true, force: true }); app.exit(code); });
