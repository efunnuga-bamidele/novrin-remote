"use strict";
const assert = require("node:assert/strict");
const { EventEmitter } = require("node:events");
const fs = require("node:fs");
const path = require("node:path");
const { test } = require("node:test");
const { ARGUMENTS, createBridge, listen } = require("../src/bridge");
const { createLinks, createQuit, watchWindow } = require("../src/life");
const { openMeeting } = require("../src/meeting/address");
const { makeLink } = require("../src/protocol");
const { Viewer } = require("../src/viewer");
const { fakeHost, temporary, until, wait } = require("./helpers");

const safeStorage = { isEncryptionAvailable: () => true, getSelectedStorageBackend: () => "gnome_libsecret", encryptString: (text) => Buffer.from(text), decryptString: (data) => data.toString() };
const START = { can: true, isOn: () => false, set() {} };
/** A real host and viewer over 127.0.0.1 with the bridge between them; `ask` gives the data or throws the problem. */
async function bridged(t) {
  const meeting = openMeeting(temporary(t)), fake = await fakeHost(t, { meeting }), events = [], board = { text: "from here", read() { return this.text; }, write(text) { this.text = text; } };
  const viewer = new Viewer({ folder: temporary(t), safeStorage, name: "My laptop", platform: "win32", interfaces: {}, wake: async () => 0, meeting });
  t.after(() => viewer.close());
  const bridge = createBridge({ host: fake.host, viewer, meeting, start: START, clipboard: board, send: (event) => events.push(event) });
  const ask = async (name, ...args) => { const { data, problem } = await bridge.answer(name, args); if (problem) throw Object.assign(new Error(problem.message), problem); return data; };
  const { code } = await ask("startPairing"), id = await ask("pair", { address: `127.0.0.1:${fake.port}`, code });
  const session = () => bridge.state().session, open = async () => { const number = await ask("connect", id, { view: { maxSide: 800 } }); await until(() => session().status === "open", "open"); return number; };
  return { fake, viewer, bridge, ask, events, board, id, open, session, did: fake.sink.did, all: (event) => events.filter((one) => one.event === event) };
}

test("only the main frame of our own window, showing our own page, gets an answer", () => {
  let handler;
  const mainFrame = { url: "app://remote/" }, contents = { mainFrame }, asked = [];
  listen({ handle: (_channel, answer) => { handler = answer; } }, "remote", { home: "app://remote/", contents: () => [contents] }, (name, args) => { asked.push([name, args]); return "yes"; });
  assert.equal(handler({ senderFrame: mainFrame }, "state", []), "yes");
  for (const senderFrame of [null, undefined, { url: "app://remote/" }, { url: "https://example.org/" }]) assert.throws(() => handler({ senderFrame }, "state", []), /Refused/);
  mainFrame.url = "https://example.org/";
  assert.throws(() => handler({ senderFrame: mainFrame }, "state", []), /Refused/);
  mainFrame.url = "app://remote/";
  for (const [name, args] of [[1, []], ["state"], ["state", "x"], [undefined, []], ["state", { length: 0 }]]) assert.throws(() => handler({ senderFrame: mainFrame }, name, args), /Refused/);
  assert.equal(asked.length, 1);
});

test("the page can ask for exactly what the bridge checks", () => {
  const given = {}, file = path.join(__dirname, "../src/preload.js");
  new Function("require", fs.readFileSync(file, "utf8"))(() => ({ contextBridge: { exposeInMainWorld: (_name, api) => Object.assign(given, api) }, ipcRenderer: {} }));
  assert.deepEqual(Object.keys(given).filter((name) => name !== "onEvent").sort(), Object.keys(ARGUMENTS).sort());
});

test("every wrong kind of argument is refused before the engine sees it", async () => {
  const touched = [], engine = (name) => new Proxy({ on() {} }, { get: (own, key) => own[key] ?? ((...args) => { touched.push([name, key, args]); return Promise.resolve(); }) });
  const bridge = createBridge({ host: engine("host"), viewer: engine("viewer"), meeting: engine("meeting"), start: engine("start"), clipboard: engine("clipboard"), send() {}, quit: () => touched.push("quit") });
  const long = "x".repeat(101), odd = [null, 7, true, {}, [], "", long], wrong = {
    setRights: [["id"], ["id", "see"], ["id", ["root"]], ["id", ["see", 1]], ["id", ["see", "see", "see", "see"]], [["id"], ["see"]]],
    pair: [[], ["novrinremote://pair"], [null], [[]], [{}], [{ link: 1 }], [{ address: "a" }], [{ address: "a", code: 1 }], [{ link: "a", address: "a", code: "b" }], [{ link: "a", host: "b" }], [{ link: "x".repeat(1001) }]],
    rename: [["id"], ["id", 5], ["id", "x".repeat(1001)]],
    connect: [["id", null], ["id", "x"], ["id", { view: { screen: 1 } }], ["id", { view: { fps: 0 } }], ["id", { view: { fps: 1.5 } }], ["id", { view: { quality: 101 } }], ["id", { maxSide: 1e9 }], ["id", { takeOver: true }]],
    view: [[null], ["1"], [{ maxSide: "800" }], [{ maxSide: NaN }], [{ other: 1 }], [[]]],
    drawn: [[], [1], [0, 1], [1, "1"], [1, 1, "yes"], [1, -1]],
    move: [[], [0.5], ["0.5", 0.5], [NaN, 0], [-0.1, 0], [0, 1.1], [0, Infinity], [0, 0, 0]],
    button: [["left"], ["side", true], ["left", 1], ["left", true, null], ["left", true, { x: 0.5 }], ["left", true, { x: 0.5, y: 2 }], ["left", true, { x: 0, y: 0, clicks: 9 }], ["left", true, { x: 0, y: 0, z: 0 }]],
    scroll: [[1], ["1", 1], [NaN, 0], [0, 1e9]],
    key: [["KeyA"], ["KeyA", 1], [65, true], ["", true], ["Key A", true], ["../x", true], ["x".repeat(33), true]],
    text: [[], [""], [5], ["x".repeat(10001)]],
    action: [[], ["shutdown"], [["lock"]], [null]],
    forgetCard: [[], ["aa:bb:cc:dd:ee:ff:00"], [1]],
    setStart: [[], ["yes"], [1]], setAnywhere: [[], ["on"], [1], [null], [true, true]], setMeeting: [[], [1], [null], [{ relay: "a" }], ["a", "b"], ["x".repeat(1001)]],
    ...Object.fromEntries(["removeDevice", "forget", "check", "remember", "wake", "stopWake"].map((name) => [name, [[], ["a", "b"], ...odd.map((one) => [one])]])),
  };
  for (const name of Object.keys(ARGUMENTS)) if (ARGUMENTS[name].length === 0) wrong[name] = [[1], [undefined]];
  assert.deepEqual(Object.keys(wrong).sort(), Object.keys(ARGUMENTS).sort(), "every command is tried");
  Object.assign(wrong, { constructor: [[]], close: [[]], turn: [[]], on: [[]] });
  touched.length = 0;
  for (const [name, tries] of Object.entries(wrong)) for (const args of tries) assert.equal((await bridge.answer(name, args)).problem?.kind, "arguments", `${name} ${JSON.stringify(args)}`);
  assert.deepEqual(touched, []);
});

test("pictures come as copies, input arrives in order, and what people read is said in words", async (t) => {
  const { ask, bridge, open, all, did, session, id, fake } = await bridged(t);
  const number = await open(), first = await until(() => all("picture")[0], "a picture");
  assert.deepEqual([first.session, first.whole, first.width, first.parts.length], [number, true, 800, 1]);
  const [{ jpeg }] = first.parts;
  assert.ok(jpeg.constructor === Uint8Array && jpeg.buffer.byteLength === jpeg.length, "only its own bytes go to the page");
  assert.equal(await ask("drawn", number + 1, first.id), false);
  assert.equal(await ask("drawn", number, first.id), true);
  did.length = 0;
  await Promise.all([bridge.answer("key", ["KeyA", true]), bridge.answer("key", ["KeyA", false]), bridge.answer("text", ["hi"]), bridge.answer("button", ["left", true]), bridge.answer("button", ["left", false]), bridge.answer("scroll", [0, 3])]);
  await until(() => did.length === 6, "all input");
  assert.deepEqual(did, ["KeyA down", "KeyA up", "text hi", "left down", "left up", "scroll 0 3"]);
  await assert.rejects(ask("connect", "nobody"), { kind: "forgotten", message: "This computer is not in the list any more." });
  assert.equal(session().status, "open", "a connect that fails leaves the session alone");
  assert.ok(await ask("connect", id) > number, "one session at a time");
  await until(() => session().status === "open" && fake.host.state().connections.length >= 2, "the next one");
  await until(() => all("state").at(-1)?.state.session?.status === "open", "the page hears it");
});

test("a connected device could click in this window: it finds no code there and gets no more rights", async (t) => {
  const { ask, fake, open, bridge } = await bridged(t), device = () => fake.host.state().devices[0], set = (...rights) => ask("setRights", device().id, rights);
  await ask("startPairing");
  await open();
  await until(() => fake.host.state().connected && !bridge.state().host.pairing, "the code that was shown is gone");
  await assert.rejects(ask("startPairing"), { kind: "connected", message: "My laptop is connected and could use this window too. Disconnect it first, then show a code." });
  await assert.rejects(set("see", "control", "clipboard"), { kind: "connected" });
  assert.deepEqual(device().rights, ["see", "control"]);
  await set("see");
  assert.deepEqual(device().rights, ["see"], "less is always possible");
  await ask("disconnect");
  await until(() => !fake.host.state().connected, "it is gone");
  await set("see", "control", "clipboard");
  assert.ok((await ask("startPairing")).code);
});
test("a connected device can neither turn on Connect from anywhere nor change the meeting point, but turning off works", async (t) => {
  const { ask, fake, open, bridge } = await bridged(t), anywhere = () => fake.host.state().anywhere.on, first = "ws://127.0.0.1:9", refused = { kind: "connected" };
  await assert.rejects(ask("setAnywhere", true), { kind: "no_meeting" });
  await ask("setMeeting", first);
  await open();
  await assert.rejects(ask("setAnywhere", true), { ...refused, message: "My laptop is connected and could use this window too. Disconnect it first, then turn on “Connect from anywhere”." });
  await assert.rejects(ask("setMeeting", "ws://127.0.0.1:10"), refused);
  assert.deepEqual([anywhere(), bridge.state().meeting.relay], [false, first]);
  await ask("disconnect");
  await until(() => !fake.host.state().connected, "it is gone");
  await ask("setAnywhere", true);
  await open();
  await assert.rejects(ask("setMeeting", "ws://127.0.0.1:10"), refused);
  assert.equal(anywhere(), true);
  await ask("setAnywhere", false);
  assert.deepEqual([anywhere(), bridge.state().meeting.relay], [false, first]);
});
test("the key of the meeting point never appears in any state, event or answer for the page", async (t) => {
  const { ask, bridge, events, all } = await bridged(t), said = [], tell = async (...what) => said.push(await bridge.answer(what[0], what.slice(1)));
  await tell("setMeeting", "http://a.example#sesame");
  await tell("setMeeting", "ws://127.0.0.1:9#sesame");
  await tell("setAnywhere", true);
  await tell("startPairing");
  await until(() => all("state").at(-1)?.state.host.pairing, "the page hears it");
  await tell("state");
  assert.deepEqual((await ask("state")).meeting, { relay: "ws://127.0.0.1:9", key: true, builtIn: false });
  assert.deepEqual([said[0].problem.kind, said[1].problem], ["relay", undefined]);
  assert.ok(!JSON.stringify([said, events]).includes("sesame"));
});
test("the clipboard goes past the page, never through it", async (t) => {
  const { ask, fake, open, board, events, all } = await bridged(t);
  await ask("setRights", fake.host.state().devices[0].id, ["see", "control", "clipboard"]);
  await open();
  assert.equal(await ask("sendClipboard"), true);
  await until(() => fake.board.text === "from here", "it is there");
  fake.board.text = "a secret from there";
  assert.equal(await ask("getClipboard"), true);
  await until(() => board.text === "a secret from there", "it is here");
  await until(() => all("notice").some((one) => one.what === "clipboard"), "the page hears that it came");
  assert.ok(!/a secret|from here/.test(JSON.stringify(events)));
  board.text = "";
  await assert.rejects(ask("sendClipboard"), { kind: "empty" });
});

test("a window that loses the keyboard lets everything go; hidden it gets no pictures until it is back", async (t) => {
  const { bridge, open, did, session, ask } = await bridged(t), win = Object.assign(new EventEmitter(), { webContents: new EventEmitter() });
  watchWindow(win, bridge);
  await open();
  await ask("key", "ShiftLeft", true);
  await ask("button", "left", true, { x: 0, y: 0 });
  await until(() => did.includes("left down"), "pressed");
  did.length = 0;
  win.emit("blur");
  await until(() => did.includes("left up") && did.includes("ShiftLeft up"), "both let go");
  assert.equal(await ask("key", "KeyB", true), false, "it was on its way when the window lost the keyboard");
  win.emit("focus");
  assert.equal(await ask("key", "KeyB", true), true);
  win.emit("minimize");
  assert.equal(session().paused, true);
  await until(() => did.includes("KeyB up"), "let go when hidden too");
  await ask("view", { maxSide: 700 });
  assert.equal(session().paused, true, "a page nobody sees cannot ask for pictures");
  win.emit("restore");
  assert.equal(session().paused, false);
  await ask("pause");
  win.emit("hide");
  win.emit("show");
  assert.equal(session().paused, true, "the page itself wanted no pictures");
  win.webContents.emit("render-process-gone");
  assert.equal(session().status, "ended");
});

test("the app ends only after host and viewer are closed, or after the limit", async () => {
  for (const [close, end] of [[(done) => done, "quit"], [() => new Promise(() => {}), "exit"], [() => Promise.reject(new Error("no")), "exit"]]) {
    const said = [], errors = console.error, event = () => ({ preventDefault: () => said.push("wait") });
    let closed;
    const done = new Promise((yes) => { closed = yes; });
    const leave = createQuit({ limit: 40, viewer: { close: () => said.push("viewer") }, host: { close: () => { said.push("host"); return close(done); } }, app: { quit: () => { said.push("quit"); leave(event()); }, exit: () => said.push("exit") } });
    console.error = () => {};
    try {
      leave(event());
      leave(event());
      await wait(5);
      assert.ok(!said.includes("quit"), "not before the host is closed");
      closed();
      await until(() => said.includes(end), end);
    } finally { console.error = errors; }
    assert.deepEqual(said, ["wait", "viewer", "host", "wait", end]);
  }
});

test("a link only asks, one question at a time", async () => {
  const link = makeLink({ host: "127.0.0.1", port: 8687, fingerprint: "a".repeat(64), code: "ABCDE12345" }), asked = [], paired = [];
  let say;
  const open = createLinks({ show: async () => {}, ask: (options) => { asked.push(options); return new Promise((done) => { say = done; }); }, pair: async (what) => { paired.push(what); return { data: "id" }; } });
  const first = open(link);
  await until(() => asked.length === 1, "the question");
  await open(link);
  assert.deepEqual([asked.length, asked[0].type, asked[0].defaultId, asked[0].cancelId, paired.length], [1, "question", 0, 0, 0]);
  say(false);
  await first;
  assert.deepEqual(paired, []);
  const bad = open("novrinremote://pair?h=x");
  await until(() => asked.length === 2, "the warning");
  assert.equal(asked[1].type, "warning");
  say(true);
  await bad;
  assert.deepEqual(paired, [], "yes to a warning pairs nothing");
  const good = open(link);
  await until(() => asked.length === 3, "asked again");
  say(true);
  await good;
  assert.deepEqual(paired, [link]);
});
test("a port that is taken: words that name it, kept for a page that opens later", async (t) => {
  const first = await fakeHost(t), second = await fakeHost(t, { port: first.port, on: false }), viewer = new Viewer({ folder: temporary(t), safeStorage, name: "x", platform: "win32", interfaces: {} });
  const bridge = createBridge({ host: second.host, viewer, meeting: openMeeting(temporary(t)), start: START, clipboard: {}, send() {} }), { problem } = await bridge.answer("turnOn", []);
  assert.equal(problem.kind, "port");
  assert.ok(problem.message.includes(`Port ${first.port} is already in use`) && problem.message.includes("already running"), problem.message);
  assert.deepEqual([bridge.state().host.on, bridge.state().host.problem], [false, problem.message]);
  await first.host.close();
  await bridge.answer("turnOn", []);
  assert.deepEqual([bridge.state().host.on, bridge.state().host.problem], [true, null]);
});
