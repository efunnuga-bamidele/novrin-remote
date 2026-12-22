"use strict";
const assert = require("node:assert/strict");
const { EventEmitter } = require("node:events");
const { test } = require("node:test");
const { Sign } = require("../src/sign");
const { fakeHost, hello, newDevice, until, wait } = require("./helpers");

const WHO = { name: "Phone <b>&", kind: "android", since: 1 };
const display = (id, x = 0) => ({ id, workArea: { x, y: 25, width: 1000, height: 700 } });
/** Windows that load when told to. `ways`: { load, visible, make } for what goes wrong. */
function newSign(options = {}) {
  const all = [], ways = { load: async () => {}, visible: true, make: () => {} }, ends = [], screen = Object.assign(new EventEmitter(), { list: [display(1), display(2, 1000)], getAllDisplays() { return this.list; } });
  class BrowserWindow extends EventEmitter {
    webContents = new EventEmitter(); shown = 0; gone = false; bounds = null; level = null;
    constructor(how) { super(); ways.make(); this.how = how; all.push(this); }
    loadURL(url) { this.url = url; return ways.load(this); }
    setAlwaysOnTop(_on, level) { this.level = level; }
    setVisibleOnAllWorkspaces() {}
    setBounds(bounds) { this.bounds = bounds; }
    showInactive() { this.shown += 1; }
    isVisible() { return this.shown > 0 && ways.visible; }
    isDestroyed() { return this.gone; }
    destroy() { if (!this.gone) { this.gone = true; this.emit("closed"); } }
  }
  const sign = new Sign({ electron: { BrowserWindow, screen }, page: "app://remote/sign.html", disconnect: () => { ends.push("disconnect"); options.disconnect?.(); }, limit: 60 });
  return { sign, screen, ways, ends, all, there: () => all.filter((one) => !one.gone) };
}
const quietly = async (t, work) => { t.mock.method(console, "error", () => {}); await work(); };

test("nobody is welcomed before the bar is on the screen, on every display", async (t) => {
  let host, open;
  const made = newSign({ disconnect: () => host.disconnect() }), fake = await fakeHost(t, { sign: made.sign });
  ({ host } = fake);
  made.ways.load = () => new Promise((done) => { open = [...(open ?? []), done]; });
  const { token } = await newDevice(t, fake), coming = hello(t, fake, token);
  await until(() => open?.length === 2, "both bars load");
  open[0]();
  await wait(60);
  assert.equal(fake.source.grabs.length, 0);
  let early = true;
  coming.then(() => { early &&= made.all.every((one) => one.shown === 1); });
  open[1]();
  assert.equal((await coming).got[0].t, "welcome");
  assert.ok(early, "welcomed only when both were shown");
  assert.deepEqual(made.all.map(({ how, level }) => [how.frame, how.closable, how.focusable, how.alwaysOnTop, how.show, level]), Array(2).fill([false, false, false, true, false, "screen-saver"]));
  host.disconnect();
  await until(() => made.there().length === 0, "the bars go with the connection");
});

test("no bar, nobody gets in: it does not load, does not show, or there is no display", async (t) => {
  for (const spoil of [({ ways }) => { ways.load = async () => { throw new Error("no page"); }; }, ({ ways }) => { ways.visible = false; }, ({ screen }) => { screen.list = []; }, ({ ways }) => { ways.make = () => { throw new Error("no window"); }; }]) {
    const made = newSign();
    spoil(made);
    await assert.rejects(made.sign.show(WHO));
    assert.equal(made.there().length, 0);
  }
  const made = newSign(), fake = await fakeHost(t, { sign: made.sign });
  made.ways.load = async () => { throw new Error("no page"); };
  const { token } = await newDevice(t, fake), { got } = await hello(t, fake, token);
  assert.equal(got[0].t, "error");
  assert.equal(fake.source.grabs.length, 0);
});

test("hide() while the bars still load rejects show()", async () => {
  const made = newSign();
  made.ways.load = () => new Promise(() => {});
  const showing = made.sign.show(WHO);
  made.sign.hide();
  await assert.rejects(showing, { kind: "stopped" });
  assert.equal(made.there().length, 0);
});

test("a bar cannot be closed, and a lost one is put back", async () => {
  const made = newSign(), { sign, all, there, ends } = made;
  await sign.show(WHO);
  assert.equal(all[0].url, `app://remote/sign.html#${encodeURIComponent(WHO.name)}`);
  let kept = 0;
  all[0].emit("close", { preventDefault: () => { kept += 1; } });
  assert.equal(kept, 1);
  all[0].webContents.emit("render-process-gone");
  assert.equal(there().length, 2);
  await until(() => all[2].shown === 1, "a new one");
  all[2].destroy();
  await until(() => all[3]?.shown === 1, "and again");
  all[3].emit("minimize");
  assert.equal(all[3].shown, 2);
  assert.deepEqual(ends, []);
  assert.deepEqual(sign.contents(), there().map((one) => one.webContents));
  sign.hide();
  assert.equal(all.length, 4, "hide() puts nothing back");
});

test("a bar that cannot be put back ends the connection", (t) => quietly(t, async () => {
  for (const spoil of [(ways) => { ways.load = async () => { throw new Error("no"); }; }, (ways) => { ways.visible = false; }, (ways) => { ways.make = () => { throw new Error("no"); }; }]) {
    const { sign, ways, all, ends } = newSign();
    await sign.show(WHO);
    spoil(ways);
    all[0].webContents.emit("render-process-gone");
    await until(() => ends.length > 0, "disconnected");
    sign.hide();
  }
  const { sign, there, ends } = newSign();
  await sign.show(WHO);
  for (let i = 0; i < 4; i += 1) { assert.deepEqual(ends, []); there().at(-1).webContents.emit("render-process-gone"); await wait(10); }
  assert.deepEqual(ends, ["disconnect"], "lost again and again");
}));

test("the bars follow the displays", async () => {
  const { sign, screen, all, there, ends } = newSign();
  screen.emit("display-added");
  assert.equal(all.length, 0, "nobody is connected");
  await sign.show(WHO);
  screen.list = [display(1), display(2, 1000), display(3, 2000)];
  screen.emit("display-added");
  await until(() => all[2]?.shown === 1, "a bar on the new display");
  assert.equal(all[2].how.x, 2270);
  screen.list = [display(1, 500), display(3, 2000)];
  screen.emit("display-removed");
  assert.deepEqual(there(), [all[0], all[2]]);
  assert.equal(all[0].bounds.x, 770);
  assert.deepEqual(ends, []);
});
