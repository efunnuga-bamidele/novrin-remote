// The app for a hidden run of the pages: a web page is the screen, a list takes the input, and everything stays on 127.0.0.1.
"use strict";
const electron = require("electron");
const path = require("node:path");
const { start } = require("../src/app");
const { ScreenSource } = require("../src/system/screen");

const { app, BrowserWindow, session } = electron, folder = process.env.NOVRIN_REMOTE_TRY;
const wait = (ms) => new Promise((done) => setTimeout(done, ms));
async function until(check, what) { for (const end = Date.now() + 10000; Date.now() < end; await wait(20)) { const value = await check(); if (value) return value; } throw new Error(`Never happened: ${what}`); }

/** Starts it and gives { novrin, win, page(code), did }. */
async function standIn({ width, height }) {
  app.commandLine.appendSwitch("use-mock-keychain");
  app.setPath("userData", path.join(folder, "electron"));
  app.setActivationPolicy?.("accessory");
  let screenPage = null;
  const display = { id: 1, label: "A web page", bounds: { x: 0, y: 0, width, height }, scaleFactor: 1 }, did = [];
  const board = { text: "text of this app", read() { return this.text; }, write(text) { this.text = text; } };
  const sink = { state: () => ({ ready: true, localWins: false, problem: null }), move: (x, y) => did.push(["move", x, y]), button: (name, down) => did.push([name, down]), scroll: (dx, dy) => did.push(["scroll", dx, dy]), key: (code, down) => { did.push([code, down]); return true; }, text: (text) => did.push(["text", text]) };
  const source = new ScreenSource({ electron: { BrowserWindow, session, screen: { on() {}, getPrimaryDisplay: () => display, getAllDisplays: () => [display] } }, wayland: false, choose: () => screenPage.webContents.mainFrame });
  const novrin = start({ hidden: true, folder: path.join(folder, "app"), ask: async () => false, parts: { system: "linux", port: 0, bind: "127.0.0.1", interfaces: {}, source, sink, clipboard: board, act: (name) => did.push(["act", name]),
    viewer: { platform: "linux", interfaces: {}, wake: async () => 0, safeStorage: { isEncryptionAvailable: () => true, getSelectedStorageBackend: () => "gnome_libsecret", encryptString: (text) => Buffer.from(text), decryptString: (data) => data.toString() } } } });
  await novrin.ready;
  screenPage = new BrowserWindow({ show: false, width, height, useContentSize: true, frame: false, webPreferences: { sandbox: true, backgroundThrottling: false, partition: "try-screen" } });
  await screenPage.loadURL(`data:text/html,${encodeURIComponent("<!doctype html><body style='margin:0;background:linear-gradient(120deg,#246,#7ac);font:40px sans-serif;color:#fff'><p style='margin:15% 10%'>The other computer")}`);
  const win = novrin.window(), page = (code) => win.webContents.executeJavaScript(code);
  await until(() => page("!!document.querySelector('#main .page')"), "the page is there");
  return { novrin, win, page, did };
}
/** Runs it and ends the app: 0 when all of it worked. */
function finish(run, words) {
  const limit = setTimeout(() => { console.error("Took too long"); app.exit(2); }, 60000);
  run().then(() => { clearTimeout(limit); console.log(words); app.exit(0); }, (error) => { console.error(error); app.exit(1); });
}
module.exports = { standIn, finish, wait, until };
