// The whole app in a hidden run: `npm run try:app`. Host and viewer are one app and speak over 127.0.0.1; the screen is a small web page and the
// input goes into a list, so nothing of this computer is taken, moved or typed, and no window comes up. Ends with code 0 when everything worked.
"use strict";
const electron = require("electron");
const assert = require("node:assert/strict");
const path = require("node:path");
const { start } = require("../src/app");
const { ScreenSource } = require("../src/system/screen");

const { app, BrowserWindow, session } = electron, folder = process.env.NOVRIN_REMOTE_TRY;
app.commandLine.appendSwitch("use-mock-keychain");
app.setPath("userData", path.join(folder, "electron"));
app.setActivationPolicy?.("accessory");
const wait = (ms) => new Promise((done) => setTimeout(done, ms));
async function until(check, what) { for (const end = Date.now() + 10000; Date.now() < end; await wait(20)) { const value = await check(); if (value) return value; } throw new Error(`Never happened: ${what}`); }

const WIDTH = 640, HEIGHT = 384, display = { id: 1, label: "A web page", bounds: { x: 0, y: 0, width: WIDTH, height: HEIGHT }, scaleFactor: 1 };
let screenPage = null;
const did = [], board = { text: "text of this app", read() { return this.text; }, write(text) { this.text = text; } }, asked = [];
const sink = { state: () => ({ ready: true, localWins: false, problem: null }), move: (x, y) => did.push(`move ${x} ${y}`), button: (name, down) => did.push(`${name} ${down}`), scroll: (dx, dy) => did.push(`scroll ${dx} ${dy}`), key: (code, down) => { did.push(`${code} ${down}`); return true; }, text: (text) => did.push(`text ${text}`) };
const source = new ScreenSource({ electron: { BrowserWindow, session, screen: { on() {}, getPrimaryDisplay: () => display, getAllDisplays: () => [display] } }, wayland: false, choose: () => screenPage.webContents.mainFrame });
const novrin = start({
  hidden: true, folder: path.join(folder, "app"), ask: async (_win, options) => { asked.push(options); return false; },
  parts: { system: "linux", port: 0, bind: "127.0.0.1", interfaces: {}, source, sink, clipboard: board, act: (name) => did.push(`act ${name}`), viewer: { platform: "linux", interfaces: {}, wake: async () => 0, safeStorage: { isEncryptionAvailable: () => true, getSelectedStorageBackend: () => "gnome_libsecret", encryptString: (text) => Buffer.from(text), decryptString: (data) => data.toString() } } },
});

async function run() {
  await novrin.ready;
  screenPage = new BrowserWindow({ show: false, width: WIDTH, height: HEIGHT, useContentSize: true, frame: false, webPreferences: { sandbox: true, backgroundThrottling: false, partition: "try-screen" } }); // the app's own session loads nothing but its pages
  await screenPage.loadURL(`data:text/html,${encodeURIComponent("<!doctype html><body style='margin:0;background:#246'>")}`);
  const win = novrin.window(), page = (code) => win.webContents.executeJavaScript(code);
  const call = async (name, ...args) => { const { data, problem } = await page(`window.novrinRemote[${JSON.stringify(name)}](...${JSON.stringify(args)})`); if (problem) throw new Error(`${name}: ${problem.message}`); return data; };
  await page(`window.got = []; window.novrinRemote.onEvent((one) => { if (one.event === "picture") window.novrinRemote.drawn(one.session, one.id); window.got.push(one); }); 0`);

  assert.equal((await call("state")).host.on, false, "off until somebody turns it on");
  await call("turnOn");
  const { port } = novrin.host().state(), { code } = await call("startPairing");
  const id = await call("pair", { address: `127.0.0.1:${port}`, code });
  assert.equal((await call("state")).start.can, false);
  await call("connect", id, { view: { maxSide: WIDTH, fps: 30, quality: 80 } });
  const picture = await until(() => page(`(() => { const one = window.got.find((each) => each.event === "picture"); return one && { whole: one.whole, width: one.width, height: one.height, start: [...one.parts[0].jpeg.slice(0, 2)], own: one.parts[0].jpeg.length === one.parts[0].jpeg.buffer.byteLength }; })()`), "a picture in the page");
  assert.deepEqual(picture, { whole: true, width: WIDTH, height: HEIGHT, start: [0xff, 0xd8], own: true });

  const bars = novrin.sign().contents();
  assert.equal(bars.length, electron.screen.getAllDisplays().length, "a sign on every display");
  assert.match(await bars[0].executeJavaScript("document.body.innerText"), new RegExp(`^${novrin.host().state().connected.name.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")} sees this computer`));
  assert.deepEqual(await bars[0].executeJavaScript("[Object.keys(window.novrinSign), typeof window.novrinRemote]"), [["disconnect"], "undefined"]);
  assert.ok(novrin.trayMenu().some((one) => one.label === "Disconnect"));

  // All in one go, as fast as a page can: the order holds.
  await page(`Promise.all([["move", 0.5, 0.5], ["key", "KeyA", true], ["key", "KeyA", false], ["text", "hello"], ["button", "left", true], ["button", "left", false], ["scroll", 0, 2]].map(([name, ...args]) => window.novrinRemote[name](...args)))`);
  await until(() => did.includes("scroll 0 2"), "the input arrives");
  assert.deepEqual(did.filter((one) => !one.startsWith("move")), ["KeyA true", "KeyA false", "text hello", "left true", "left false", "scroll 0 2"]);
  await call("key", "ShiftLeft", true);
  await until(() => did.includes("ShiftLeft true"), "a key is down");
  win.emit("blur");
  await until(() => did.includes("ShiftLeft false"), "the window lost the keyboard, so the key is up");
  win.emit("focus");

  await novrin.openLink(`novrinremote://pair?h=127.0.0.1&p=${port}&f=${"a".repeat(64)}&c=ABCDE12345`);
  assert.deepEqual([asked.length, asked[0].type, novrin.viewer().computers().length], [1, "question", 1]);

  await bars[0].executeJavaScript(`document.getElementById("disconnect").click()`);
  await until(() => !novrin.host().state().connected, "disconnected from the sign");
  assert.equal(novrin.sign().contents().length, 0);
  await until(async () => (await call("state")).session.status === "ended", "the page knows");
  assert.ok(BrowserWindow.getAllWindows().every((one) => !one.isVisible()), "nothing came on the screen");

  // Connected again, and then the real way out: goodbye first, the end after it.
  await call("connect", id, { view: { maxSide: WIDTH } });
  await until(async () => (await call("state")).session.status === "open", "connected again");
  screenPage.destroy();
  app.quit();
  await until(() => !novrin.host().state().connected && !novrin.host().state().on, "the host is closed");
}
const limit = setTimeout(() => { console.error("Took too long"); app.exit(2); }, 50000);
let worked = false;
app.on("will-quit", (event) => { if (!worked) { event.preventDefault(); setTimeout(() => app.exit(worked ? 0 : 1), 500); } });
app.on("quit", (_event, code) => { if (worked && code === 0) console.log("The app works: a picture came, input arrived, and it said goodbye."); });
run().then(() => { worked = true; clearTimeout(limit); }, (error) => { console.error(error); app.exit(1); });
