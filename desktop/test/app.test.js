"use strict";
const assert = require("node:assert/strict");
const { test } = require("node:test");
const { FakeSink, FakeSource, temporary } = require("./helpers");

test("the tray says that this computer can be seen when it can", async (t) => {
  /** Electron, of which nothing is real: whatever is asked of it gives more of the same. */
  const any = (own = {}) => new Proxy(function () {}, { get: (_target, name) => (name in own ? own[name] : name === "then" ? undefined : any()), apply: () => any(), construct: () => any() });
  require.cache[require.resolve("electron")] = { exports: any({ app: any({ isPackaged: false, whenReady: () => Promise.resolve() }) }) };
  t.mock.method(console, "error", () => {});
  const asked = [], sink = new FakeSink(), { start } = require("../src/app");
  sink.start = () => { throw new Error("no helper"); }; // the door is open by then
  const novrin = start({ hidden: true, folder: temporary(), ask: async (_win, options) => { asked.push(options.message); }, parts: { port: 0, bind: "127.0.0.1", interfaces: {}, source: new FakeSource(), sink, clipboard: {}, act() {}, viewer: { platform: "linux", interfaces: {}, safeStorage: { isEncryptionAvailable: () => false } } } });
  await novrin.ready;
  t.after(() => novrin.host().turnOff());
  const turn = async () => { const { length } = asked; novrin.trayMenu().find((one) => one.type === "checkbox").click(); for (let i = 0; i < 200 && asked.length === length; i++) await new Promise((done) => setTimeout(done, 5)); };
  await turn();
  assert.deepEqual([novrin.host().state().on, asked], [true, ["This computer can be seen"]]);
});
