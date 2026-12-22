"use strict";
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const tls = require("node:tls");
const { test } = require("node:test");
const { openIdentity } = require("../src/host/certificate");
const { FrameReader, hostProof, jsonFrame, makeLink, newToken, parseJson, pictureHeader, pictureFrame, sendWake } = require("../src/protocol");
const { Viewer } = require("../src/viewer");
const { fakeHost, temporary, until, wait } = require("./helpers");

const MAC = "aa:bb:cc:dd:ee:01", CODE = "ABCDE12345";
/** Turns the text around: enough to see that nothing is written down as it is. */
const keyring = (change = {}) => ({ isEncryptionAvailable: () => true, getSelectedStorageBackend: () => "gnome_libsecret", encryptString: (text) => Buffer.from([...text].reverse().join("")), decryptString: (data) => [...data.toString()].reverse().join(""), ...change });
const LIMITS = { limit: 1500, again: 1500, rests: [30, 60] };
function newViewer(t, { folder = temporary(t), ...options } = {}) {
  const viewer = new Viewer({ folder, safeStorage: keyring(), name: "My laptop", platform: "win32", checkLimit: 1500, times: LIMITS, interfaces: {}, wake: async () => 0, ...options });
  t.after(() => viewer.close());
  return Object.assign(viewer, { folder, file: path.join(folder, "computers.json"), one: (id) => viewer.computers().find((each) => each.id === id) });
}
const linkOf = (fake, change = {}) => makeLink({ host: "127.0.0.1", port: fake.port, fingerprint: fake.fingerprint, code: fake.host?.startPairing().code ?? CODE, ...change });
async function paired(t, options, viewerOptions) {
  const fake = await fakeHost(t, options), viewer = newViewer(t, viewerOptions), id = await viewer.pair({ link: linkOf(fake) });
  return { fake, viewer, id };
}
/** Connects, waits until it is open and keeps the pictures. `draw`: the window draws at once. */
async function opened(viewer, id, { draw = true, status = "open", ...options } = {}) {
  const session = viewer.connect(id, options), pictures = [];
  session.on("picture", (picture) => { pictures.push(picture); if (draw) session.drawn(picture.id); });
  await until(() => session.state().status === status, status);
  return { session, pictures, is: (what) => until(() => session.state().status === what, what) };
}
/** A TLS server that counts what it gets and answers as `on(message, send, socket)` says. */
async function rawServer(t, on = () => {}) {
  const { key, cert, fingerprint } = openIdentity(path.join(temporary(t), "identity.json")), sockets = new Set(), raw = { bytes: 0, visits: 0, got: [], fingerprint, on };
  const server = tls.createServer({ key, cert }, (socket) => {
    const reader = new FrameReader(), send = (message) => socket.write(Buffer.isBuffer(message) ? message : jsonFrame(message));
    socket.on("data", (data) => { raw.bytes += data.length; for (const { content } of reader.push(data)) { const message = parseJson(content); raw.got.push(message); raw.on(message, send, socket); } });
    socket.on("error", () => {});
  });
  server.on("tlsClientError", () => {});
  server.on("connection", (socket) => { raw.visits += 1; sockets.add(socket); socket.on("close", () => sockets.delete(socket)); });
  await new Promise((done) => server.listen(0, "127.0.0.1", done));
  t.after(() => { for (const one of sockets) one.destroy(); server.close(); });
  raw.empty = () => until(() => sockets.size === 0, "everybody left");
  return Object.assign(raw, { port: server.address().port });
}
const answerPair = (raw, change = {}) => (message, send) => {
  const token = newToken();
  if (message.t === "pair") send({ t: "paired", token, host_name: "Raw", system: "windows", mac: [MAC], proof: hostProof({ code: CODE, fingerprint: raw.fingerprint, token }), ...change });
};
const WELCOME = { t: "welcome", host_name: "Raw", system: "windows", rights: ["see", "control"], screens: [{ id: "1", name: "Main", width: 100, height: 100, main: true }], mac: [], state: "open" };
/** Paired with a raw server that then lets everybody in. */
async function rawPaired(t, on = () => {}, change, options) {
  const raw = await rawServer(t), viewer = newViewer(t, options);
  raw.on = answerPair(raw, change);
  const id = await viewer.pair({ link: linkOf(raw) });
  raw.on = (message, send, socket) => { if (message.t === "hello") send(WELCOME); on(message, send, socket); };
  return { raw, viewer, id };
}
const only = (raw, kind) => raw.got.filter((one) => one.t === kind);

/* ---------------- pairing and the list ---------------- */

test("pairing by link and by address; the token is kept only encrypted", async (t) => {
  const { fake, viewer, id } = await paired(t), [device] = fake.host.state().devices;
  assert.deepEqual([device.name, device.kind], ["My laptop", "windows"]);
  assert.deepEqual(viewer.one(id), { id, name: "Desk", system: "windows", address: `127.0.0.1:${fake.port}`, state: "ready", words: "Ready", detail: null, canConnect: true, canWake: false });
  viewer.rename(id, "Study");
  const { code } = fake.host.startPairing(), secretOf = () => JSON.parse(fs.readFileSync(viewer.file, "utf8")).computers[0].secret, before = secretOf();
  assert.equal(await viewer.pair({ address: ` 127.0.0.1:${fake.port}`, code: `${code.slice(0, 5).toLowerCase()} - ${code.slice(5)}` }), id, "the same certificate is the same computer");
  assert.notEqual(secretOf(), before);
  const again = newViewer(t, { folder: viewer.folder }), token = keyring().decryptString(Buffer.from(secretOf(), "base64"));
  assert.equal(again.one(id).name, "Study");
  assert.match(token, /^[\w-]{43}$/);
  assert.ok(!fs.readFileSync(viewer.file, "utf8").includes(token) && !JSON.stringify(again.computers()).includes(token));
  if (process.platform !== "win32") assert.equal(fs.statSync(viewer.file).mode & 0o777, 0o600);
  await opened(again, id);
});
test("another certificate gets not one byte: pairing, looking, connecting, waking", async (t) => {
  const { raw, viewer, id } = await rawPaired(t);
  await raw.empty();
  const saved = JSON.parse(fs.readFileSync(viewer.file, "utf8")), wrong = "0".repeat(64);
  assert.ok(raw.bytes > 0);
  Object.assign(raw, { bytes: 0, visits: 0 });
  saved.computers[0].fingerprint = wrong;
  fs.writeFileSync(viewer.file, JSON.stringify(saved));
  const other = newViewer(t, { folder: viewer.folder, wake: async () => 1 });
  await assert.rejects(newViewer(t).pair({ link: linkOf(raw, { fingerprint: wrong }) }), { kind: "certificate" });
  await other.check(id);
  assert.deepEqual([other.one(id).state, other.one(id).words], ["other", "Another computer answers"]);
  const { session } = await opened(other, id, { status: "ended" });
  assert.equal(session.state().reason, "certificate");
  assert.match(session.state().words, /nothing was sent/);
  assert.equal((await other.wake(id).done).reason, "certificate");
  await raw.empty();
  assert.deepEqual([raw.visits, raw.bytes], [4, 0]);
});
test("a host that cannot prove the code leaves nothing behind", async (t) => {
  const raw = await rawServer(t), viewer = newViewer(t), how = { address: `127.0.0.1:${raw.port}`, code: CODE };
  for (const change of [{ proof: "0".repeat(64) }, { proof: undefined }, { token: newToken() }, { token: "short" }]) {
    raw.on = answerPair(raw, change);
    await assert.rejects(viewer.pair(how), { kind: "proof" });
  }
  assert.deepEqual([viewer.computers(), fs.existsSync(viewer.file)], [[], false]);
  raw.on = answerPair(raw);
  await viewer.pair(how);
  assert.equal(viewer.computers().length, 1);
});
test("wrong codes, links, addresses and silence are told in words", async (t) => {
  const fake = await fakeHost(t), raw = await rawServer(t), viewer = newViewer(t), address = `127.0.0.1:${fake.port}`;
  fake.host.startPairing();
  await assert.rejects(viewer.pair({ address, code: "0000000000" }), { kind: "wrong_code", message: "That code is not right." });
  await assert.rejects(viewer.pair({ address, code: "123" }), { kind: "code" });
  await assert.rejects(viewer.pair({ address: "a b", code: CODE }), { kind: "address" });
  await assert.rejects(viewer.pair({ link: "https://novrin.com" }), { kind: "link" });
  await assert.rejects(newViewer(t, { times: { limit: 150 } }).pair({ address: `127.0.0.1:${raw.port}`, code: CODE }), { kind: "slow" });
  raw.on = (message, send) => send({ t: "error", code: "internal", message: "Too old for this one." });
  await assert.rejects(viewer.pair({ address: `127.0.0.1:${raw.port}`, code: CODE }), { message: "Too old for this one." });
  await fake.host.close();
  await assert.rejects(viewer.pair({ address, code: CODE }), { kind: "refused" });
  assert.deepEqual(viewer.computers(), []);
});
test("a list that cannot be opened stays as it is, and the app starts all the same", async (t) => {
  const { fake, viewer, id } = await paired(t), { folder, file } = viewer, good = fs.readFileSync(file, "utf8");
  fs.chmodSync(file, 0o200);
  const now = newViewer(t, { folder });
  assert.match(now.notice, /cannot be opened now/);
  assert.deepEqual(now.computers(), []);
  await assert.rejects(now.pair({ link: linkOf(fake) }), { kind: "files" });
  fs.chmodSync(file, 0o600);
  assert.equal(fs.readFileSync(file, "utf8"), good);
  assert.equal(newViewer(t, { folder }).one(id).state, "unknown");
});
test("a damaged list, a locked keyring and no keyring", async (t) => {
  const { fake, viewer, id } = await paired(t), { folder, file } = viewer, good = fs.readFileSync(file, "utf8");
  assert.equal(viewer.notice, null);
  const locked = newViewer(t, { folder, safeStorage: keyring({ decryptString() { throw new Error("locked"); } }) });
  assert.equal(locked.one(id).words, "Pair again");
  assert.throws(() => locked.connect(id), { kind: "no_token" });
  locked.rename(id, "Still here");
  assert.equal(newViewer(t, { folder }).one(id).state, "unknown", "the token was not thrown away");
  for (const bad of ["{ broken", "[]", good.replace('"port":', '"part":')]) {
    fs.writeFileSync(file, bad);
    const after = newViewer(t, { folder });
    assert.match(after.notice, /damaged/);
    assert.deepEqual(after.computers(), []);
    assert.equal(fs.readFileSync(`${file}.broken`, "utf8"), bad);
    await after.pair({ link: linkOf(fake) });
    assert.equal(newViewer(t, { folder }).notice, null);
  }
  const bare = newViewer(t, { platform: "linux", safeStorage: keyring({ getSelectedStorageBackend: () => "basic_text" }) }), kept = await bare.pair({ link: linkOf(fake) });
  assert.match(bare.notice, /no safe place/);
  assert.equal(JSON.parse(fs.readFileSync(bare.file, "utf8")).computers[0].secret, null);
  await opened(bare, kept);
  let open = false, time = 0; // a keyring that opens after the app
  const late = newViewer(t, { now: () => time, safeStorage: keyring({ encryptString(text) { if (!open) throw new Error("locked"); return keyring().encryptString(text); } }) }), one = await late.pair({ link: linkOf(fake) });
  assert.match(late.notice, /no safe place/);
  open = true;
  time += 30_000;
  assert.equal(late.notice, null);
  assert.equal(newViewer(t, { folder: late.folder }).one(one).state, "unknown");
});
test("a computer that forgot this device says so until it is paired again", async (t) => {
  const { fake, viewer, id } = await paired(t), { session, is } = await opened(viewer, id);
  fake.host.removeDevice(fake.host.state().devices[0].id);
  await is("ended");
  assert.equal(session.state().reason, "removed");
  assert.deepEqual([viewer.one(id).state, viewer.one(id).words], ["forgotten", "Pair again"]);
  await viewer.check(id);
  assert.equal(viewer.one(id).state, "forgotten");
  assert.equal((await opened(viewer, id, { status: "ended" })).session.state().reason, "unauthorized");
  await viewer.pair({ link: linkOf(fake) });
  assert.equal(viewer.one(id).state, "ready");
  await fake.host.close();
  await viewer.check(id);
  assert.deepEqual([viewer.one(id).state, viewer.one(id).words], ["away", "Not reached"]);
  viewer.forget(id);
  assert.deepEqual(viewer.computers(), []);
  await assert.rejects(viewer.check(id), { kind: "forgotten" });
});

/* ---------------- the session ---------------- */

test("screens, pictures, input, text, actions and both clipboards", async (t) => {
  const { fake, viewer, id } = await paired(t), { session, pictures, is } = await opened(viewer, id, { view: { screen: "2", maxSide: 640, quality: 50, fps: 30 } }), { did } = fake.sink, given = [];
  session.on("clipboard", (one) => given.push(one));
  await until(() => pictures.length > 2);
  assert.deepEqual([pictures[0].whole, pictures[0].screen, pictures[0].width, pictures[1].whole, pictures[1].parts.length], [true, 1, 640, false, 2]);
  assert.deepEqual([fake.source.grabs[0].screen, fake.source.grabs[0].maxSide], ["2", 640]);
  assert.deepEqual([session.state().screens.map((one) => one.name), session.state().screen, session.state().words], [["Main", "Left"], "2", null]);
  session.view({ screen: "1" });
  await until(() => pictures.at(-1).screen === 0);
  assert.equal(fake.source.grabs.at(-1).maxSide, 640, "what is left out stays");

  for (let i = 0; i <= 200; i++) session.move(i / 200, 0);
  session.button("left", true, { x: 0, y: 0 });
  session.button("left", false, { x: 1, y: 0 });
  session.scroll(0, -3);
  session.key("KeyA", true);
  session.key("KeyA", false);
  session.key("ShiftLeft", true);
  assert.equal(session.text("é👋".repeat(600)), true);
  await until(() => did.filter((one) => one.startsWith("text")).length === 2);
  assert.ok(did.filter((one) => one.startsWith("move")).length < 20, "a fast mouse does not use up the messages");
  assert.equal(did.filter((one) => one.startsWith("text")).map((one) => one.slice(5)).join(""), "é👋".repeat(600));
  session.releaseAll();
  await until(() => did.includes("ShiftLeft up"));
  assert.deepEqual(did.filter((one) => /^(left|scroll|Key)/.test(one)), ["left down", "left up", "scroll 0 -3", "KeyA down", "KeyA up"]);

  assert.deepEqual([session.sendClipboard("x"), session.getClipboard()], [false, false]);
  fake.host.setRights(fake.host.state().devices[0].id, ["see", "clipboard"]);
  await until(() => session.state().can.clipboard);
  assert.deepEqual([session.key("KeyB", true), session.text("no")], [false, false]);
  fake.host.sendClipboard();
  await until(() => given.length === 1);
  session.sendClipboard("from the laptop");
  session.getClipboard();
  await until(() => given.length === 2);
  assert.deepEqual(given, [{ text: "from the host", asked: false }, { text: "from the laptop", asked: true }]);
  assert.throws(() => session.sendClipboard("x".repeat(1024 * 1024)), { kind: "too_long" });

  fake.host.setRights(fake.host.state().devices[0].id, ["see", "control"]);
  await until(() => session.state().can.control);
  session.action("sleep");
  await is("ended");
  assert.deepEqual([session.state().reason, session.state().words, fake.acts], ["sleep", "Desk is going to sleep.", ["sleep"]]);
});
test("a slow window gets one picture at a time, the latest, and `seen` goes out when it was drawn", async (t) => {
  const { raw, viewer, id } = await rawPaired(t), picture = (number, whole, ...parts) => parts.map(([x, w, name], i) => pictureFrame(pictureHeader({ number, screen: 0, whole, last: i === parts.length - 1, width: 100, height: 10, x, y: 0, w, h: 10, ms: 0 }), Buffer.from(name)));
  let send;
  raw.on = (message, write) => { if (message.t === "hello") { send = write; write(WELCOME); } };
  const { session, pictures } = await opened(viewer, id, { draw: false, view: { fps: 5 } }), shown = () => pictures.map(({ whole, parts }) => `${whole ? "whole" : "parts"} ${parts.map((one) => one.jpeg)}`), seen = () => only(raw, "seen").map((one) => one.number);
  const show = async (...frames) => { for (const one of frames.flat()) send(one); await wait(40); };
  await show(picture(1, true, [0, 100, "a"]), picture(2, false, [0, 10, "b"], [20, 10, "c"]), picture(3, false, [0, 10, "d"]));
  assert.deepEqual([shown(), seen()], [["whole a"], []]);
  session.drawn(pictures[0].id);
  await until(() => seen().length === 1);
  assert.deepEqual(shown(), ["whole a", "parts c,d"], "what a newer part covers is not drawn, the rest is");
  await show(picture(4, false, [0, 10, "e"]), picture(5, true, [0, 50, "f"], [50, 50, "g"]));
  session.drawn(99);
  session.drawn(pictures[1].id);
  session.drawn(pictures[2].id);
  await until(() => seen().length === 3);
  assert.deepEqual([shown().slice(2), seen()], [["whole f,g"], [1, 3, 5]]);

  // A gap, a part that is no picture alone, and a picture that could not be drawn: a whole one is asked for, once.
  const views = () => only(raw, "view").length;
  assert.equal(views(), 1);
  await show(picture(7, false, [0, 10, "h"]), picture(8, false, [0, 10, "i"]));
  assert.deepEqual([views(), pictures.length, seen().slice(3)], [2, 3, [7, 8]]);
  assert.deepEqual(only(raw, "view")[1], { t: "view", fps: 5 });
  await show(picture(9, true, [0, 100, "j"]), picture(10, false, [0, 10, "k"]));
  session.drawn(pictures[3].id, false);
  await until(() => views() === 3 && seen().includes(10));
  assert.deepEqual(shown().slice(3), ["whole j"]);
  await show(picture(11, true, [0, 100, "l"]));
  session.pause(); // answers what nobody will draw
  await until(() => only(raw, "pause").length === 1 && seen().includes(11));
  await show(picture(12, true, [0, 100, "m"]));
  assert.deepEqual([shown().slice(4), seen().at(-1)], [["whole l"], 12]);
});
test("a slow window with the real host: never more than two on the way, and it goes on", async (t) => {
  const { fake, viewer, id } = await paired(t), { session, pictures } = await opened(viewer, id, { draw: false, view: { fps: 60 } });
  await wait(250);
  assert.deepEqual([fake.source.grabs.length, pictures.length], [2, 1]);
  session.drawn(pictures[0].id);
  await until(() => fake.source.grabs.length === 3);
  fake.lock.set(true);
  await until(() => session.state().locked);
  assert.match(session.state().words, /is locked/);
  assert.equal(session.key("KeyA", true), false);
  const { length } = pictures;
  fake.lock.set(false);
  await until(() => pictures.length > length);
  assert.ok(pictures.at(-1).whole);
});
test("no permission over there is told, and view() tries again", async (t) => {
  const { fake, viewer, id } = await paired(t);
  fake.source.error = Object.assign(new Error("no"), { kind: "no_screen_permission" });
  const { session, pictures } = await opened(viewer, id, { view: {} });
  await until(() => /not allowed to show/.test(session.state().words ?? ""));
  fake.source.error = null;
  session.view();
  await until(() => pictures.length > 0);
  assert.deepEqual([session.state().status, session.state().words], ["open", null]);
});
test("a cut line comes back with the last view, and nothing typed meanwhile arrives", async (t) => {
  const sockets = [], { fake, viewer, id } = await paired(t, { peerOf: (socket) => { sockets.push(socket); return socket.remoteAddress; } }), { session, pictures, is } = await opened(viewer, id, { view: { screen: "1", maxSide: 640 } });
  session.view({ screen: "2", quality: 40 });
  session.key("KeyA", true);
  await until(() => pictures.at(-1)?.screen === 1 && fake.sink.did.includes("KeyA down"));
  // As a dead network would do it: no goodbye.
  const cut = () => { for (const one of sockets.splice(0)) one.destroy(); };
  cut();
  await is("again");
  assert.deepEqual([session.state().words, session.key("KeyB", true), session.state().can.control], ["Connecting again…", false, false]);
  assert.ok(session.state().until > Date.now());
  const { length } = pictures, grabs = fake.source.grabs.length;
  await is("open");
  await until(() => pictures.length > length);
  assert.deepEqual([pictures[length].whole, pictures[length].screen, fake.source.grabs[grabs].screen, fake.source.grabs[grabs].maxSide], [true, 1, "2", 640]);
  assert.ok(fake.sink.did.includes("KeyA up") && !fake.sink.did.includes("KeyB down"));
  assert.equal(fake.host.state().connections.length, 2);
  session.pause();
  cut();
  await is("again");
  await is("open");
  await wait(60);
  assert.equal(session.state().paused, true);
});
test("connecting again ends after its time, and at once when the user ends it", async (t) => {
  const { raw, viewer, id } = await rawPaired(t, () => {}, {}, { times: { ...LIMITS, again: 400 } }), { session, is } = await opened(viewer, id);
  raw.on = (message, send, socket) => socket.destroy();
  session.view();
  await is("again");
  await is("ended");
  assert.deepEqual([session.state().reason, session.state().words], ["gone", "The connection broke and did not come back within a minute."]);
  assert.ok(only(raw, "hello").length > 2);
  assert.ok(only(raw, "hello").every((one) => !("take_over" in one)));
  const next = viewer.connect(id);
  next.end();
  assert.equal(next.state().reason, "you");
  const { length } = raw.got;
  await wait(150);
  assert.equal(raw.got.length, length);
});
test("after a goodbye nobody calls again", async (t) => {
  const { raw, viewer, id } = await rawPaired(t);
  for (const [why, reason] of [["off", "off"], ["disconnected", "disconnected"], ["taken_over", "taken_over"], ["whatever", "disconnected"], ["removed", "removed"]]) {
    raw.on = (message, send, socket) => { if (message.t === "hello") { send(WELCOME); send({ t: "bye", why }); socket.end(); } };
    const { length } = only(raw, "hello"), { session } = await opened(viewer, id, { status: "ended" });
    await wait(150);
    assert.deepEqual([session.state().status, session.state().reason, only(raw, "hello").length], ["ended", reason, length + 1]);
  }
  const { fake, viewer: other, id: desk } = await paired(t), { session, is } = await opened(other, desk);
  fake.host.disconnect();
  await is("ended");
  await wait(150);
  assert.deepEqual([session.state().words, fake.host.state().connections.length], ["Desk ended the connection.", 1]);
});
test("busy is a question; only the user takes over, and the first one stays away", async (t) => {
  const { fake, viewer, id } = await paired(t), other = newViewer(t, { name: "Tablet" }), desk = await other.pair({ link: linkOf(fake) });
  const first = await opened(viewer, id), second = await opened(other, desk, { status: "busy" });
  assert.match(second.session.state().words, /Disconnect it and take over\?/);
  await wait(150);
  assert.deepEqual([second.session.state().status, first.session.state().status], ["busy", "open"]);
  second.session.takeOver();
  await second.is("open");
  await first.is("ended");
  assert.equal(first.session.state().reason, "taken_over");
  await wait(150);
  assert.equal(fake.host.state().connected.name, "Tablet");
});

/* ---------------- waking ---------------- */

/** Time that passes only while somebody waits for it. */
const clock = (at = 1e6) => ({ now: () => at, pause: async (ms) => { at += ms; } });
/** Remembers cards and wakes them, as the waker on the home server does. */
function asWaker(raw, known = new Set()) {
  raw.on = (message, send) => {
    if (message.t === "hello") send({ ...WELCOME, system: "waker", rights: [], screens: [] });
    if (message.t === "remember") { known.add(message.mac); send({ t: "remembered" }); }
    if (message.t === "wake") send(known.has(message.mac) ? { t: "woken" } : { t: "error", code: "unauthorized", message: "?" });
  };
  return known;
}
test("waking: from here, through every helper, and then it answers", async (t) => {
  const packets = [], interfaces = { en0: [{ address: "192.168.1.5", netmask: "255.255.255.0", family: "IPv4", internal: false, mac: "aa:bb:cc:dd:ee:99" }] };
  const { raw, viewer, id } = await rawPaired(t, () => {}, {}, { ...clock(), interfaces, wake: (mac, options) => sendWake(mac, { ...options, send: async (packet, to) => { packets.push(`${packet.subarray(6, 12).toString("hex")} ${to.broadcast} ${to.port}`); } }) });
  const nas = await rawServer(t), fake = await fakeHost(t, { name: "Attic", knownMacs: () => [MAC] }), gone = await fakeHost(t, { name: "Gone" });
  nas.on = answerPair(nas, { host_name: "NAS", system: "waker", mac: [] });
  const waker = await viewer.pair({ link: linkOf(nas) });
  for (const one of [fake, gone]) await viewer.pair({ link: linkOf(one) });
  await gone.host.close();
  const known = asWaker(nas), steps = [], waking = viewer.wake(id);
  assert.deepEqual([viewer.one(waker).canConnect, viewer.one(waker).canWake, viewer.one(id).canWake], [false, false, true]);
  assert.throws(() => viewer.connect(waker), { kind: "waker" });
  waking.on("step", (step) => steps.push(step));
  assert.deepEqual(await waking.done, { awake: true, reason: null, words: "Raw is awake." });
  assert.deepEqual(packets, ["aabbccddee01 192.168.1.255 9", "aabbccddee01 192.168.1.255 7"]);
  assert.deepEqual([fake.woken, [...known]], [[MAC], [MAC]]);
  assert.deepEqual(steps.slice(0, 4).map((one) => one.words).sort(), ["Attic sent the wake signal too.", "Gone could not be reached to help.", "NAS sent the wake signal too.", "This device sent the wake signal for Raw into its own network."]);
  assert.deepEqual(steps.slice(4).map((one) => [one.step, one.left]), [["waiting", 89], ["awake", null]]);
  assert.deepEqual(only(nas, "hello").map((one) => one.for), ["wake"]);
  assert.deepEqual(only(nas, "remember"), [{ t: "remember", name: "Raw", mac: MAC }]);
  assert.deepEqual(fake.signs, [], "a helper is not watched");
  known.clear();
  assert.deepEqual(await viewer.remember(id), [{ name: "NAS", done: true, words: "NAS can wake Raw now." }]);
  assert.deepEqual([[...known], viewer.knownMacs()], [[MAC], [MAC]]);
  assert.throws(() => viewer.wake(waker), { kind: "no_card" });
  viewer.forget(waker);
  assert.deepEqual(await viewer.remember(id), [], "without a waker there is nobody to tell");
});
test("waking: 90 seconds, and then the truth", async (t) => {
  const time = clock(), start = time.now(), { fake, viewer, id } = await paired(t, { interfaces: { en0: [{ address: "10.0.0.2", netmask: "255.0.0.0", family: "IPv4", internal: false, mac: MAC }] } }, { ...time, wake: async () => 1 });
  await fake.host.close();
  const waking = viewer.wake(id), left = [];
  waking.on("step", (step) => { if (step.step === "waiting") left.push(step.left); });
  const end = await waking.done;
  assert.deepEqual([end.awake, end.reason, left[0], left.at(-1), time.now() - start], [false, "refused", 90, 2, 90_000]);
  assert.match(end.words, /is on, but Novrin Remote does not answer/);

  const saved = JSON.parse(fs.readFileSync(viewer.file, "utf8"));
  saved.computers[0].host = "nobody.invalid";
  fs.writeFileSync(viewer.file, JSON.stringify(saved));
  const far = await newViewer(t, { folder: viewer.folder, ...clock(), wake: async () => 1, times: { waking: { wake: 4000 } } }).wake(id).done;
  assert.match(far.words, /Nothing came back from Desk\. Nobody can tell from here whether the wake signal arrived\. .*BIOS.*Wi-Fi/);
  assert.equal((await newViewer(t, { folder: viewer.folder, ...clock(), wake: async () => 0 }).wake(id).done).reason, "no_sender");
  const stopped = newViewer(t, { folder: viewer.folder, wake: async () => 1 }).wake(id);
  stopped.on("step", ({ step }) => { if (step === "waiting") stopped.stop(); });
  assert.equal((await stopped.done).reason, "stopped");
});

test("a computer that does not allow control yet is told in words", async (t) => {
  const { fake, viewer, id } = await paired(t), words = "This computer does not allow control yet. Allow it there in the settings.";
  fake.sink.problem = "Not allowed";
  const { session } = await opened(viewer, id);
  assert.deepEqual([session.state().words, session.state().can.control, session.state().can.see], [words, false, true]);
  fake.sink.problem = null;
  fake.sink.emit("change");
  await until(() => session.state().can.control);
  assert.equal(session.state().words, null);
});
