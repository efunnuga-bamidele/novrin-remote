// "Connect from anywhere". From one end to the other it runs against a small meeting point of our own (fake-relay.js),
// and against the real one too when NOVRIN_RELAY=ws://127.0.0.1:PORT says where it is (node relay/local.js).
"use strict";
const assert = require("node:assert/strict");
const { execFile } = require("node:child_process");
const { createHash } = require("node:crypto");
const fs = require("node:fs");
const http = require("node:http");
const net = require("node:net");
const path = require("node:path");
const { Duplex } = require("node:stream");
const { test } = require("node:test");
const { anywhereOf, codeSecret, deviceSecret, openMeeting, parseRelay, roomOf } = require("../src/meeting/address");
const { callRoom, join, HELD, PIECE, WAITS } = require("../src/meeting/join");
const { restOf, Waiting } = require("../src/meeting/waiting");
const { newCode, newToken, normaliseCode, sha256, showCode, viewerProof } = require("../src/protocol");
const { alone, away, openSession, own, runs, secretOf, viewerFor } = require("./anywhere-runs");
const { dial, fakeHost, hello, newDevice, temporary, until, wait } = require("./helpers");

test("the vector for room and secret, and codes of 10 and 16 characters", () => {
  const secret = codeSecret("ABCDEFGHJKMNPQRS");
  assert.deepEqual([secret, roomOf(secret)], ["beu5hQ9gtUOga_GK4oVbOg4SJdyRut2nktEdamymSbI", "f157a6272faad42d1c3a7eb27045455f759662f71898c69ebb9c3ce2aaf0612c"]);
  const its = deviceSecret(secret, "device-1");
  assert.deepEqual([its, roomOf(its)], ["iWq3eG-di0KNbsglKUARJg0rGjvINoEXRDQuwD7TiIE", "eebe2d6eb9c09f8cc48d4b01a9d2a3443dbe7b6543acbde8cb21ccea72d98262"]);
  assert.deepEqual([showCode("ABCDEFGHJKMNPQRS"), showCode("ABCDE12345"), newCode().length, newCode(16).length], ["ABCD-EFGH-JKMN-PQRS", "ABCDE-12345", 10, 16]);
  assert.deepEqual([normaliseCode("abcd-efgh jkmn-pqrs"), normaliseCode("ABCDE12345AB")], ["ABCDEFGHJKMNPQRS", null]);
});
test("addresses of a meeting point: typed with or without wss and key, and nothing else is taken", () => {
  assert.deepEqual([parseRelay("meet.example.org#sesame"), parseRelay("wss://a.example/x/")], [{ relay: "wss://meet.example.org", key: "sesame" }, { relay: "wss://a.example/x", key: "" }]);
  for (const bad of ["", "http://a.example", "ws://a.example", "wss://u:p@a.example", "wss://a.example/?q=1", `wss://${"a".repeat(200)}`]) assert.throws(() => parseRelay(bad), { kind: "relay" }, bad);
  const room = "a".repeat(64);
  assert.deepEqual([anywhereOf(null), anywhereOf(undefined), anywhereOf({ relay: "ws://a.example", room }), anywhereOf({ relay: "wss://a.example", room: "A" })], [null, undefined, undefined, undefined]);
  const folder = temporary(), setting = openMeeting(folder, "");
  setting.set("a.example#k");
  assert.deepEqual([openMeeting(folder, "").relay, openMeeting(folder, "").key, setting.state()], ["wss://a.example", "k", { relay: "wss://a.example", key: true, builtIn: false }]);
});
test("it comes back after 1, 2, 5, 15, 30 and 60 seconds, give or take a fifth", () => {
  assert.deepEqual([0, 1, 2, 3, 4, 5, 9].map((tries) => Math.round(restOf(tries, undefined, 0.5))), [1000, 2000, 5000, 15000, 30000, 60000, 60000]);
  assert.deepEqual([restOf(0, undefined, 0), Math.round(restOf(0, undefined, 1))], [800, 1200]);
});
test("a fast sender and a slow reader: what waits in a bridge stays bounded, both ways", async (t) => {
  const server = net.createServer().listen(0, "127.0.0.1");
  t.after(() => server.close());
  await until(() => server.address(), "a port");
  const pair = async () => { const there = new Promise((done) => server.once("connection", done)), line = net.connect(server.address().port, "127.0.0.1"); const far = await there; far.on("error", () => {}); t.after(() => { line.destroy(); far.destroy(); }); return { line, far }; };
  const slow = () => ({ readyState: 1, bufferedAmount: 0, most: 0, longest: 0, closed: false, send(data) { this.bufferedAmount += data.length; this.longest = Math.max(this.longest, data.length); this.most = Math.max(this.most, this.bufferedAmount); }, close() { this.closed = true; } });
  const out = await pair(), socket = slow(), total = 24 * 1024 * 1024;
  join(socket, out.line);
  out.far.write(Buffer.alloc(total));
  await wait(200);
  assert.ok(socket.most > WAITS && socket.most <= WAITS + 1024 * 1024 && socket.longest <= PIECE, `${socket.most} waited`);
  let gone = 0;
  await until(() => { gone += socket.bufferedAmount; socket.bufferedAmount = 0; return gone === total; }, "all of it went through", 10_000);
  const into = await pair(), other = slow();
  into.far.pause();
  let most = 0;
  join(other, into.line);
  for (let i = 0; i < 2000 && !other.closed; i++) { other.onmessage?.({ data: new ArrayBuffer(PIECE) }); most = Math.max(most, into.line.writableLength); }
  assert.ok(other.closed && most <= HELD + PIECE, "cut, not kept");
});
test("200 small writes in quick succession arrive whole and in order, in far fewer messages, also when the line ends right after them", async () => {
  const sent = [], socket = { readyState: 1, bufferedAmount: 0, send(data) { sent.push(Buffer.from(data)); }, close() { this.readyState = 2; } };
  const line = new Duplex({ read() {}, write(_data, _coding, done) { done(); } }), all = Array.from({ length: 200 }, (_, i) => Buffer.from(`${i},`));
  join(socket, line);
  for (const one of all.slice(0, 100)) { line.push(one); await new Promise(setImmediate); }
  await until(() => Buffer.concat(sent).equals(Buffer.concat(all.slice(0, 100))), "they leave without more to come");
  for (const one of all.slice(100)) line.push(one);
  line.push(null);
  await until(() => socket.readyState === 2, "the end");
  assert.ok(Buffer.concat(sent).equals(Buffer.concat(all)) && sent.length <= 50, `${sent.length} messages`);
});
/** A meeting point that says everything in one packet: open, bytes, and the end when it is asked to. Whoever waits is called at once. */
async function hasty(t, words, end) {
  const frame = (kind, data) => Buffer.concat([Buffer.from([0x80 | kind, data.length]), data]), said = Buffer.concat([frame(1, Buffer.from('{"t":"open"}')), ...words.map((one) => frame(2, Buffer.from(one))), ...(end ? [frame(1, Buffer.from('{"t":"ended"}'))] : [])]);
  const server = http.createServer().listen(0, "127.0.0.1"), sockets = new Set();
  server.on("upgrade", (request, socket) => {
    sockets.add(socket);
    socket.on("error", () => {});
    const accept = createHash("sha1").update(`${request.headers["sec-websocket-key"]}258EAFA5-E914-47DA-95CA-C5AB0DC85B11`).digest("base64");
    socket.write(`HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ${accept}\r\n\r\n`);
    const waits = request.url.startsWith("/v1/wait/");
    setTimeout(() => socket.write(waits ? Buffer.concat([frame(1, Buffer.from('{"t":"waiting"}')), frame(1, Buffer.from(JSON.stringify({ t: "call", line: "0".repeat(32) })))]) : said), 20);
  });
  t.after(() => { for (const socket of sockets) socket.destroy(); server.close(); });
  await until(() => server.address(), "a port");
  return `ws://127.0.0.1:${server.address().port}`;
}
for (const end of [false, true]) test(`what comes in one packet with "open" is not lost, on either side${end ? ", nor the end that comes with it" : ""}`, async (t) => {
  const relay = await hasty(t, ["one ", "two ", "three"], end), secret = codeSecret("ABCDEFGHJKMNPQRS"), hear = (line) => { const heard = { text: "", ended: false }; line.on("error", () => {}); line.on("data", (data) => { heard.text += data; }); line.on("end", () => { heard.ended = true; }); t.after(() => line.destroy()); return heard; };
  const { port } = await callRoom({ relay, room: roomOf(secret) }, { limit: 3000 });
  await wait(50);
  const heard = [hear(net.connect(port, "127.0.0.1"))], waiting = new Waiting(), server = net.createServer((line) => heard.push(hear(line))).listen(0, "127.0.0.1");
  t.after(() => { waiting.close(); server.close(); });
  await until(() => server.address(), "a port");
  waiting.wait({ relay, key: "", port: server.address().port }, [secret]);
  await until(() => heard.length === 2 && heard.every((one) => one.text.length >= 13 && one.ended === end), "all of it", 2000);
  assert.deepEqual(heard, Array(2).fill({ text: "one two three", ended: end }));
});
test("with anywhere off nothing dials out, codes have 10 characters, and paired and welcome say null", async (t) => {
  const calls = [], real = globalThis.WebSocket;
  globalThis.WebSocket = class { constructor(url) { calls.push(url); } };
  t.after(() => { globalThis.WebSocket = real; });
  const fake = await fakeHost(t, { meeting: { relay: "wss://a.example", key: "" } }), { code } = fake.host.startPairing(), { token } = await newDevice(t, fake), line = await hello(t, fake, token);
  assert.deepEqual([code.length, line.got[0].t, line.got[0].anywhere, calls], [10, "welcome", null, []]);
  const viewer = viewerFor(t, { relay: "wss://a.example", key: "" }), id = await viewer.pair({ address: `127.0.0.1:${fake.port}`, code: fake.host.startPairing().code });
  await viewer.check(id);
  line.socket.destroy();
  await until(() => !fake.host.state().connected, "the first one left");
  (await openSession(viewer, id)).session.end();
  assert.deepEqual([fake.host.state().anywhere, calls], [{ on: false, state: null, words: null }, []]);
  const next = await dial(t, fake.port);
  next.send({ t: "pair", v: 1, name: "x", kind: "android", proof: viewerProof({ code: fake.host.startPairing().code, fingerprint: next.fingerprint, name: "x" }) });
  assert.equal((await next.next("paired")).anywhere, null);
});

/* ---------------- from one end to the other ---------------- */

for (const [name, run] of Object.entries(runs)) {
  test(name, async (t) => run(t, (await own(t)).url));
  test(`the real meeting point: ${name}`, { skip: process.env.NOVRIN_RELAY ? false : "NOVRIN_RELAY is not set" }, (t) => run(t, process.env.NOVRIN_RELAY));
}
for (const [name, run] of Object.entries(alone)) test(name, run);
const noElectron = process.platform === "linux" && !process.env.DISPLAY && !process.env.WAYLAND_DISPLAY ? "Electron needs a display" : false;
test("all of this inside Electron's main process", { skip: noElectron, timeout: 90_000 }, async () => {
  const { NODE_TEST_CONTEXT, ...env } = process.env, script = path.join(__dirname, "../scripts/hidden.js");
  const [code, said] = await new Promise((done) => execFile(process.execPath, [script, "../test/in-electron.js"], { env }, (error, out) => done([error?.code ?? 0, out])));
  assert.equal(code, 0, said);
  assert.match(said, /^browser process of Electron \d.*, 0 failed$/m);
  assert.equal(said.match(/^passed: /gm).length, Object.keys(runs).length + Object.keys(alone).length);
});

/* ---------------- the way there ---------------- */

const callsOf = (relay) => relay.calls.filter((one) => one.path.startsWith("/v1/call/"));
/** Stands at the "home address" of a host and can go away without the host. */
async function doorAt(t, to) {
  const lines = new Set(), door = net.createServer((one) => { const other = net.connect(to(), "127.0.0.1"); for (const [a, b] of [[one, other], [other, one]]) { lines.add(a); a.on("error", () => {}); a.on("close", () => b.destroy()); a.pipe(b); } }).listen(0, "127.0.0.1");
  await until(() => door.address(), "a door");
  const shut = () => { door.close(); for (const line of lines) line.destroy(); };
  t.after(shut);
  return { port: door.address().port, shut };
}
test("first home, then the meeting point: after 1.5 seconds, or at once when home fails; what wins ends the other", async (t) => {
  const relay = await own(t), { fake, meeting, code } = await away(t, relay.url), { reach } = require("../src/viewer/connection");
  const anywhere = { relay: meeting.relay, room: roomOf(codeSecret(code)) }, target = { host: "127.0.0.1", port: fake.port, fingerprint: fake.fingerprint, anywhere };
  const timed = async (change) => { const before = callsOf(relay).length, begun = Date.now(); (await reach({ ...target, ...change })).line.cut(); return callsOf(relay).slice(before).map((one) => one.at - begun); };
  assert.deepEqual(await timed({}), []);
  await wait(1700);
  assert.equal(callsOf(relay).length, 0, "home was there: nobody else is asked, not later either");
  let left = false;
  const mute = net.createServer((socket) => { socket.on("error", () => {}); socket.on("close", () => { left = true; }); socket.resume(); }).listen(0, "127.0.0.1");
  t.after(() => mute.close());
  await until(() => mute.address(), "a port");
  const [late] = await timed({ port: mute.address().port });
  assert.ok(late >= 1450 && late < 2200, `${late}`);
  await until(() => left, "the line at home ended");
  for (const change of [{ port: 9 }, { host: null, port: null }]) { const [soon] = await timed(change); assert.ok(soon < 500, `${soon}`); }
});
test("a session that began at home goes on through the meeting point", async (t) => {
  const relay = await own(t), meeting = { relay: relay.url, key: "" }, fake = await fakeHost(t, { meeting }), door = await doorAt(t, () => fake.port), viewer = viewerFor(t, meeting, { times: { again: 6000 } });
  const id = await viewer.pair({ address: `127.0.0.1:${door.port}`, code: fake.host.startPairing().code });
  fake.host.setAnywhere(true);
  await until(() => fake.host.state().anywhere.state === "waiting", "it waits");
  const { session } = await openSession(viewer, id);
  assert.equal(callsOf(relay).length, 0);
  door.shut();
  await until(() => session.state().status === "again", "cut");
  await until(() => session.state().status === "open", "on again", 5000);
  assert.equal(callsOf(relay).length, 1);
});
test("the meeting point is asked at most once a minute by the list, and every 10 seconds by waking", async (t) => {
  let at = 1e6;
  const relay = await own(t), interfaces = { en0: [{ address: "10.0.0.2", netmask: "255.0.0.0", family: "IPv4", internal: false, mac: "aa:bb:cc:dd:ee:01" }] };
  const { code, viewer, host } = await away(t, relay.url, { interfaces }, { now: () => at, pause: async (ms) => { at += ms; }, wake: async () => 1 }), id = await viewer.pair({ address: "", code }), count = () => callsOf(relay).length, first = count();
  await viewer.checkAll();
  await host.turnOff();
  for (let i = 0; i < 5; i++) { await viewer.checkAll(); at += 11_000; }
  assert.deepEqual([count() - first, viewer.computers()[0].state], [1, "ready"], "what was found stays until it may be asked again");
  at += 5000;
  await viewer.checkAll();
  assert.deepEqual([count() - first, viewer.computers()[0].state], [2, "asleep"]);
  const before = count(), { awake, reason } = await viewer.wake(id).done;
  assert.deepEqual([awake, reason, count() - before], [false, "unreachable", 9]);
});
test("files from before: the list and the host load, and nothing dials out", async (t) => {
  const fake = await fakeHost(t), viewer = viewerFor(t, { relay: null }), folder = temporary(), id = await viewer.pair({ address: `127.0.0.1:${fake.port}`, code: fake.host.startPairing().code });
  const { safeStorage } = require("./anywhere-runs"), { Viewer } = require("../src/viewer");
  const strip = (file, change) => { const saved = JSON.parse(fs.readFileSync(file, "utf8")); change(saved); return JSON.stringify(saved); };
  const made = new Viewer({ folder, safeStorage, name: "x", platform: "win32", interfaces: {}, meeting: { relay: null } });
  await made.pair({ address: `127.0.0.1:${fake.port}`, code: fake.host.startPairing().code });
  const list = path.join(folder, "computers.json"), book = path.join(fake.folder, "host.json");
  fs.writeFileSync(list, strip(list, ({ computers }) => { for (const one of computers) { assert.ok("anywhere" in one); delete one.anywhere; } }));
  const old = strip(book, (saved) => { assert.ok("anywhere" in saved); delete saved.anywhere; }), devices = fake.host.state().devices.length;
  await fake.host.close();
  fs.writeFileSync(book, old);
  const again = new Viewer({ folder, safeStorage, name: "x", platform: "win32", interfaces: {}, meeting: { relay: null } }), host = await fakeHost(t, { folder: fake.folder });
  assert.deepEqual([again.computers().length, again.notice, fs.existsSync(`${list}.broken`)], [1, null, false]);
  assert.deepEqual([host.host.state().devices.length, host.host.state().anywhere, id.length > 0], [devices, { on: false, state: null, words: null }, true]);
});

test("a host without devices is on and waits nowhere; of many devices the 16 seen last have a room, and one that comes back gets its own", async (t) => {
  const relay = await own(t), meeting = { relay: relay.url, key: "" }, rooms = () => relay.calls.filter((one) => one.path.startsWith("/v1/wait/")).map((one) => one.path.slice(9)), { host } = await fakeHost(t, { meeting });
  host.setAnywhere(true);
  assert.deepEqual([host.state().anywhere.state, host.state().anywhere.words.slice(0, 3), rooms()], ["waiting", "On.", []]);
  const tokens = Array.from({ length: 18 }, newToken), folder = temporary(), devices = tokens.map((token, i) => ({ id: `d${i}`, name: `d${i}`, kind: "linux", rights: ["see"], hash: sha256(token), paired: 100 + i, seen: i === 0 ? 1000 : null }));
  fs.writeFileSync(path.join(folder, "host.json"), JSON.stringify({ version: 1, on: true, anywhere: true, devices, cards: [] }));
  const many = await fakeHost(t, { meeting, folder }), roomsOf = (ids) => ids.map((i) => roomOf(secretOf(many, `d${i}`))).sort();
  await until(() => many.host.state().anywhere.state === "waiting", "all wait");
  assert.deepEqual(rooms().sort(), roomsOf([0, ...Array.from({ length: 15 }, (_, i) => i + 3)]));
  const line = await hello(t, many, tokens[1]);
  assert.deepEqual([line.got[0].t, line.got[0].anywhere], ["welcome", { relay: relay.url, room: roomsOf([1])[0] }]);
  await until(() => rooms().length === 17, "its room too");
  assert.equal(rooms().at(-1), roomsOf([1])[0]);
});

/* ---------------- the host in its room, with a clock of our own ---------------- */

test("the host answers at most 30 calls a minute in one room; the others do not feel it", async (t) => {
  t.mock.timers.enable({ apis: ["setTimeout", "setInterval", "Date"] });
  const sockets = [], real = globalThis.WebSocket;
  globalThis.WebSocket = class { readyState = 1; constructor(url) { this.url = url; sockets.push(this); } send() {} close() {} };
  const waiting = new Waiting(), secrets = [codeSecret("A"), codeSecret("B")], answers = () => sockets.filter((one) => one.url.includes("/v1/answer/"));
  t.after(() => { waiting.close(); globalThis.WebSocket = real; });
  waiting.wait({ relay: "wss://a.example", key: "", port: 1 }, secrets);
  const [one, other] = [...sockets], call = async (room, times) => {
    const before = answers().length;
    for (let i = 0; i < times; i++) { room.onmessage({ data: JSON.stringify({ t: "call", line: "0".repeat(32) }) }); answers().at(-1).onclose?.({ code: 4001 }); await new Promise(setImmediate); }
    return answers().length - before;
  };
  for (const room of [one, other]) room.onmessage({ data: '{"t":"waiting"}' });
  assert.deepEqual([await call(one, 20), await call(one, 20), await call(other, 5)], [20, 10, 5]);
  t.mock.timers.tick(59_000);
  assert.equal(await call(one, 3), 0);
  t.mock.timers.tick(1000);
  assert.equal(await call(one, 40), 30);
});

test("the host says ping every 30 seconds, gives up after 75 without an answer, and rests longer each time", (t) => {
  t.mock.timers.enable({ apis: ["setTimeout", "setInterval", "Date"] });
  t.mock.method(Math, "random", () => 0.5);
  const sockets = [], real = globalThis.WebSocket;
  globalThis.WebSocket = class { readyState = 1; sent = []; closed = false; constructor(url) { this.url = url; this.at = Date.now(); sockets.push(this); } send(text) { this.sent.push(text); } close() { this.closed = true; } };
  t.after(() => { globalThis.WebSocket = real; });
  const waiting = new Waiting(), last = () => sockets.at(-1), secret = codeSecret("ABCDEFGHJKMNPQRS"), tick = (ms) => { for (let gone = 0; gone < ms; gone += 500) t.mock.timers.tick(500); };
  const enter = () => { last().onopen(); last().onmessage({ data: '{"t":"waiting"}' }); }, rested = (from) => { const { length } = sockets; while (sockets.length === length) tick(500); return last().at - from; };
  waiting.wait({ relay: "wss://a.example", key: "sesame", port: 1 }, [secret]);
  assert.equal(waiting.state(secret), "calling");
  enter();
  assert.deepEqual([last().url, JSON.parse(last().sent[0]), waiting.state(secret)], [`wss://a.example/v1/wait/${roomOf(secret)}`, { t: "wait", secret, key: "sesame" }, "waiting"]);
  tick(30_000);
  assert.deepEqual(last().sent.slice(1), ["ping"]);
  last().onmessage({ data: "pong" });
  tick(74_500);
  assert.deepEqual([last().sent.slice(1).length, last().closed, waiting.state(secret)], [3, false, "waiting"]);
  tick(500);
  assert.deepEqual([last().closed, waiting.state(secret)], [true, "lost"]);
  const rests = [];
  for (let i = 0, from = Date.now(); i < 7; i++) { rests.push(rested(from)); from = Date.now(); last().onclose({ code: 1006 }); }
  assert.deepEqual(rests, [1000, 2000, 5000, 15_000, 30_000, 60_000, 60_000]);
  rested(0);
  enter();
  let from = Date.now();
  last().onclose({ code: 1006 });
  assert.equal(rested(from), 1000, "once it waited, it begins anew");
  enter();
  from = Date.now();
  last().onclose({ code: 4004 });
  assert.equal(rested(from), 60_000, "no fight about a room");
  last().onclose({ code: 4002 });
  assert.equal(waiting.state(secret), "refused");
  const { length } = sockets;
  waiting.close();
  tick(120_000);
  assert.deepEqual([sockets.length, waiting.state(secret)], [length, null]);
});
