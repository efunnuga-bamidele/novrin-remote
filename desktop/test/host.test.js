"use strict";
const assert = require("node:assert/strict");
const { EventEmitter } = require("node:events");
const fs = require("node:fs");
const path = require("node:path");
const { test } = require("node:test");
const { Host } = require("../src/host");
const { onDesktop } = require("../src/host/session");
const { Pace } = require("../src/host/pace");
const { hostProof, jsonFrame, sha256, viewerProof } = require("../src/protocol");
const { Trouble } = require("../src/trouble");
const { SCREENS, dial, fakeHost, hello, newDevice, pairWith, temporary, until, wait } = require("./helpers");

test("off until the owner turns it on, and it stays as it was", async (t) => {
  const fake = await fakeHost(t, { on: false }), { host, folder } = fake;
  await host.start();
  assert.equal(host.state().on, false);
  assert.throws(() => host.startPairing(), { kind: "off" });
  await host.turnOn();
  const { port } = fake;
  assert.ok(port > 0 && !(await dial(t, port)).isClosed);
  await host.close();
  assert.ok((await dial(t, port)).isClosed);
  const again = await fakeHost(t, { on: false, folder });
  await again.host.start();
  assert.ok(again.host.state().on);
  assert.equal(again.fingerprint, host.state().fingerprint);
  await again.host.turnOff();
  const last = await fakeHost(t, { on: false, folder });
  await last.host.start();
  assert.equal(last.host.state().on, false);
});
test("no host without a visible sign, and no session when it cannot be shown", async (t) => {
  assert.throws(() => new Host({ folder: temporary(t), source: {}, sink: {} }), TypeError);
  const fake = await fakeHost(t, { sign: { show() { throw new Error("no display"); }, hide() {} } }), { token } = await newDevice(t, fake);
  const line = await hello(t, fake, token);
  await line.closed();
  assert.equal(line.got[0].code, "internal");
  assert.equal(fake.host.state().connected, null);
  assert.equal(fake.source.grabs.length, 0);
});

test("pairing with the right code, once", async (t) => {
  const fake = await fakeHost(t), { host } = fake, { code } = host.startPairing(), seen = [];
  host.on("paired", (device) => seen.push(device.name));
  const answer = await pairWith(t, fake.port, code, "My phone ☎");
  assert.equal(answer.t, "paired");
  assert.equal(answer.proof, hostProof({ code, fingerprint: fake.fingerprint, token: answer.token }));
  assert.deepEqual([answer.host_name, answer.system, answer.mac], ["Desk", "windows", []]);
  assert.deepEqual(seen, ["My phone ☎"]);
  const [device] = host.state().devices;
  assert.deepEqual([device.id, device.name, device.kind, device.rights], [answer.device_id, "My phone ☎", "android", ["see", "control"]]);
  const kept = fs.readFileSync(path.join(fake.folder, "host.json"), "utf8");
  assert.ok(!kept.includes(answer.token) && kept.includes(sha256(answer.token)));
  assert.ok(!JSON.stringify(host.state()).includes(sha256(answer.token)));
  assert.equal((await pairWith(t, fake.port, code)).code, "code_expired");
  assert.equal(host.state().pairing, null);
});
test("five wrong codes in parallel, and then not even the right one", async (t) => {
  const fake = await fakeHost(t, { limits: { waiting: 50, perAddress: 50 } }), { code } = fake.host.startPairing();
  const lines = await Promise.all(Array.from({ length: 12 }, () => dial(t, fake.port)));
  for (const line of lines) line.send({ t: "pair", v: 1, name: "x", kind: "mac", proof: "0".repeat(64) });
  await Promise.all(lines.map((line) => line.closed()));
  const codes = lines.map((line) => line.got[0].code);
  assert.deepEqual([codes.filter((one) => one === "wrong_code").length, codes.filter((one) => one === "too_many_tries").length], [5, 7]);
  assert.equal((await pairWith(t, fake.port, code)).code, "too_many_tries");
  assert.equal(fake.host.state().devices.length, 0);
  assert.equal((await pairWith(t, fake.port, fake.host.startPairing().code)).t, "paired");
});
test("one right code for two at the same moment pairs one", async (t) => {
  const fake = await fakeHost(t), { code } = fake.host.startPairing();
  const answers = await Promise.all([pairWith(t, fake.port, code, "a"), pairWith(t, fake.port, code, "b")]);
  assert.deepEqual(answers.map((one) => one.code ?? one.t).sort(), ["code_expired", "paired"]);
});
test("expired codes, no code, and wrong ways to pair", async (t) => {
  let now = Date.now();
  const fake = await fakeHost(t, { now: () => now });
  assert.equal((await pairWith(t, fake.port, "0000000000")).code, "code_expired");
  const { code } = fake.host.startPairing();
  for (const change of [{ name: "a\nb" }, { name: 7 }, { kind: "toaster" }, { v: 2 }]) assert.equal((await pairWith(t, fake.port, code, "x", change)).code, "internal");
  assert.equal((await pairWith(t, fake.port, code, "x", { proof: undefined })).code, "wrong_code");
  assert.equal((await pairWith(t, fake.port, code, "x", { name: "y" })).code, "wrong_code");
  now += 10 * 60_000;
  assert.equal((await pairWith(t, fake.port, code)).code, "code_expired");
  assert.equal(fake.host.state().devices.length, 0);
});

test("strangers: address, number, speed, time and size", async (t) => {
  let from = "8.8.8.8";
  const fake = await fakeHost(t, { peerOf: () => from, limits: { perSecond: 4, waiting: 8, perAddress: 4, early: 400 } });
  assert.ok((await dial(t, fake.port)).isClosed);
  from = "::ffff:8.8.8.8";
  assert.ok((await dial(t, fake.port)).isClosed);
  from = "::ffff:10.0.0.1";
  const four = await Promise.all(Array.from({ length: 6 }, () => dial(t, fake.port)));
  assert.equal(four.filter((line) => !line.isClosed).length, 4);
  from = "10.0.0.1"; // the same caller
  assert.ok((await dial(t, fake.port)).isClosed);
  from = "10.0.0.2";
  assert.equal((await Promise.all(Array.from({ length: 4 }, () => dial(t, fake.port)))).filter((line) => !line.isClosed).length, 4);
  from = "10.0.0.3";
  assert.ok((await dial(t, fake.port)).isClosed, "the ninth stranger");
  await Promise.all(four.map((line) => line.closed())); // after their time
  const line = await dial(t, fake.port);
  for (let i = 0; i < 3; i++) line.send({ t: "ping", n: 1, pad: "x".repeat(1000) });
  await line.next("pong");
  assert.ok(!line.isClosed);
  line.send({ t: "unknown", pad: "x".repeat(1100) });
  await line.closed();
});
test("who comes through the meeting point gets more time", async (t) => {
  let from = "10.0.0.1";
  const fake = await fakeHost(t, { peerOf: () => from, limits: { early: 200, far: 1200 } }), home = await dial(t, fake.port);
  from = "127.0.0.1";
  const far = await dial(t, fake.port);
  await home.closed();
  assert.ok(!far.isClosed);
  await far.closed();
});
test("garbage ends the connection, unknown messages do not", async (t) => {
  const fake = await fakeHost(t), { token } = await newDevice(t, fake);
  for (const bad of [Buffer.from("GET / HTTP/1.1\r\n\r\n"), Buffer.from("0100000001", "hex"), Buffer.from("01000000017b", "hex"), Buffer.from("0200000001ff", "hex"), Buffer.from("01ffffffff", "hex")]) {
    const line = await dial(t, fake.port);
    line.send(bad);
    if (bad.length > 5 || bad[1]) await line.closed();
    const inside = await hello(t, fake, token);
    inside.send({ t: "something", x: 1 });
    inside.send({ t: "ping", n: 5, more: true });
    assert.equal((await inside.next("pong")).n, 5);
    inside.send(bad.length > 5 || bad[1] ? bad : Buffer.from("0100000000", "hex"));
    await inside.closed();
    line.socket.destroy();
  }
  const net = require("node:net").connect(fake.port, "127.0.0.1");
  net.on("error", () => {});
  net.write("not TLS at all, but long enough to be looked at");
  await new Promise((done) => net.once("close", done));
  assert.ok(!(await dial(t, fake.port)).isClosed);
});
test("unknown, malformed and removed tokens", async (t) => {
  const fake = await fakeHost(t), { id, token } = await newDevice(t, fake);
  for (const wrong of [undefined, "", 7, "A".repeat(43), `${token}x`, sha256(token)]) assert.equal((await hello(t, fake, wrong)).got[0].code, "unauthorized");
  const line = await hello(t, fake, token);
  assert.deepEqual(line.got[0], { t: "welcome", host_name: "Desk", system: "windows", mac: [], anywhere: null, rights: ["see", "control"], state: "open", screens: SCREENS.map(({ bounds, ...one }) => one) });
  fake.host.removeDevice(id);
  assert.equal((await line.next("bye")).why, "removed");
  assert.equal((await hello(t, fake, token)).got[0].code, "unauthorized");
});

test("one viewer: busy, take over, and the same device again", async (t) => {
  const fake = await fakeHost(t), one = await newDevice(t, fake, "One"), two = await newDevice(t, fake, "Two");
  const first = await hello(t, fake, one.token);
  assert.equal(fake.host.state().connected.name, "One");
  assert.equal((await hello(t, fake, two.token)).got[0].code, "busy");
  assert.ok(!first.isClosed);
  first.send({ t: "key", key: "KeyA", down: true });
  await until(() => fake.sink.did.length === 1);
  const second = await hello(t, fake, two.token, { take_over: true });
  assert.equal((await first.next("bye")).why, "taken_over");
  assert.deepEqual(fake.sink.did, ["KeyA down", "KeyA up"]);
  const third = await hello(t, fake, two.token);
  assert.equal(third.got[0].t, "welcome");
  await second.closed();
  assert.deepEqual(fake.signs, ["show One", "hide", "show Two", "hide", "show Two"]);
  fake.host.disconnect();
  assert.equal((await third.next("bye")).why, "disconnected");
  assert.equal(fake.host.state().connected, null);
  assert.equal(fake.signs.at(-1), "hide");
  assert.deepEqual(fake.host.state().connections.map((past) => [past.name, past.for, past.seconds]), [["Two", "session", 0], ["Two", "session", 0], ["One", "session", 0]]);
  const fourth = await hello(t, fake, one.token);
  await fake.host.turnOff();
  assert.equal((await fourth.next("bye")).why, "off");
});
test("the list of connections holds 200 and nothing of what was typed", async (t) => {
  const { openBook } = require("../src/host/book"), folder = temporary(t), book = openBook(folder), { id } = book.add({ name: "a", kind: "mac" });
  for (let i = 0; i < 205; i++) book.connected({ id, name: `n${i}`, kind: "mac" }, "session")();
  assert.equal(openBook(folder).past().length, 200);
  assert.equal(openBook(folder).past()[0].name, "n204");
  const fake = await fakeHost(t), { token } = await newDevice(t, fake);
  fake.host.setRights(fake.host.state().devices[0].id, ["see", "control", "clipboard"]);
  const line = await hello(t, fake, token);
  line.send({ t: "text", text: "secret-one" });
  line.send({ t: "clipboard", text: "secret-two" });
  await until(() => fake.board.text === "secret-two");
  line.socket.destroy();
  await until(() => !fake.host.state().connected);
  for (const file of fs.readdirSync(fake.folder)) assert.doesNotMatch(fs.readFileSync(path.join(fake.folder, file), "utf8"), /secret/);
});

test("pictures: whole first, then parts, at most two unanswered, nothing when nothing changed", async (t) => {
  const fake = await fakeHost(t), { token } = await newDevice(t, fake), line = await hello(t, fake, token, {}, { seen: false }), { source } = fake;
  await wait(50);
  assert.equal(source.grabs.length, 0, "not before view");
  line.send({ t: "view", screen: "2", max_side: 800, quality: 70, fps: 30 });
  await until(() => line.pictures.length === 3);
  await wait(150);
  assert.equal(source.grabs.length, 2, "a slow viewer gets no more");
  assert.deepEqual(source.grabs[0], { screen: "2", maxSide: 800, quality: 70, whole: true });
  const short = ({ number, screen, whole, last, width, height, x, w }) => ({ number, screen, whole, last, width, height, x, w });
  assert.deepEqual(line.pictures.map(short), [
    { number: 1, screen: 1, whole: true, last: true, width: 800, height: 400, x: 0, w: 800 },
    { number: 2, screen: 1, whole: false, last: false, width: 800, height: 400, x: 0, w: 64 },
    { number: 2, screen: 1, whole: false, last: true, width: 800, height: 400, x: 64, w: 64 },
  ]);
  line.send({ t: "seen", number: 99 });
  line.send({ t: "seen", number: 1 });
  await until(() => line.pictures.at(-1).number === 3);
  source.changed = false;
  line.send({ t: "seen", number: 3 });
  const before = source.grabs.length;
  await until(() => source.grabs.length > before + 2);
  assert.equal(line.pictures.at(-1).number, 3);
  line.send({ t: "view", screen: "1", max_side: 600, quality: 70, fps: 30 });
  await until(() => line.pictures.at(-1).number === 4);
  assert.ok(line.pictures.at(-1).whole && line.pictures.at(-1).width === 600 && line.pictures.at(-1).screen === 0);
  line.send({ t: "seen", number: 4 });
  line.send({ t: "pause" });
  await until(() => source.stops > 0);
  source.changed = true;
  await wait(80);
  assert.equal(line.pictures.at(-1).number, 4);
});
test("no permission is told and does not end the session; screens and lock changes are told", async (t) => {
  const fake = await fakeHost(t), { token } = await newDevice(t, fake), line = await hello(t, fake, token), view = { t: "view", screen: "1", max_side: 600, quality: 70, fps: 30 };
  fake.source.error = new Trouble("no_screen_permission");
  line.send(view);
  assert.equal((await line.next("error")).code, "no_screen_permission");
  fake.source.error = null;
  line.send(view);
  await until(() => line.pictures.length > 0);
  line.send({ t: "key", key: "KeyA", down: true });
  await until(() => fake.sink.did.length === 1);
  fake.lock.set(true);
  assert.equal((await line.next("state")).state, "locked");
  assert.deepEqual(fake.sink.did, ["KeyA down", "KeyA up"]);
  await wait(50);
  const count = line.pictures.length;
  line.send({ t: "move", x: 0, y: 0 });
  await wait(100);
  assert.equal(line.pictures.length, count);
  assert.equal(fake.sink.did.length, 2);
  fake.lock.set(false);
  await until(() => line.pictures.length > count);
  assert.ok(line.pictures[count].whole);
  fake.source.list = SCREENS.slice(0, 1);
  fake.source.emit("screens");
  assert.equal((await line.next("screens")).screens.length, 1);
});
test("a slow line costs quality, then size, then rate, and comes back the other way", () => {
  const pace = new Pace(), now = () => [pace.quality, pace.scale, pace.fps], steps = [];
  pace.ask({ quality: 60, fps: 15 });
  let at = 0;
  const seen = (took) => { pace.seen(at, at + took); at += took + 1; };
  for (let i = 0; i < 12; i++) { seen(900); steps.push(now().join(" ")); }
  assert.deepEqual([...new Set(steps)], ["50 1 15", "40 1 15", "35 1 15", "35 0.85 15", "35 0.7 15", "35 0.5 15", "35 0.5 8", "35 0.5 4"]);
  for (let i = 0; i < 20; i++) seen(50);
  assert.deepEqual(now(), [35, 0.5, 4], "not at once");
  for (let i = 0; i < 2000; i++) seen(50);
  assert.deepEqual(now(), [60, 1, 15]);
  pace.ask({ quality: "x", fps: 1000 });
  assert.deepEqual(now(), [60, 1, 30]);
});

test("the host decides about the rights, whatever is asked", async (t) => {
  const fake = await fakeHost(t), { host, sink, source, board } = fake, { id, token } = await newDevice(t, fake);
  host.setRights(id, ["see", "root"]);
  assert.deepEqual(host.state().devices[0].rights, ["see"]);
  const line = await hello(t, fake, token, { rights: ["see", "control", "clipboard"] });
  assert.deepEqual(line.got[0].rights, ["see"]);
  const everything = [{ t: "move", x: 0.5, y: 0.5 }, { t: "button", button: "left", down: true, x: 0, y: 0 }, { t: "scroll", dx: 0, dy: 1 }, { t: "key", key: "KeyA", down: true }, { t: "text", text: "a" }, { t: "action", action: "lock" }, { t: "clipboard", text: "x" }, { t: "get_clipboard" }];
  const sync = async (n) => { line.send({ t: "ping", n }); await until(() => line.got.some((one) => one.t === "pong" && one.n === n)); };
  for (const one of everything) line.send(one);
  await sync(1);
  assert.deepEqual([sink.did, fake.acts, board.text, line.got.filter((one) => one.t === "clipboard")], [[], [], "from the host", []]);
  host.setRights(id, ["control", "clipboard"]);
  assert.deepEqual((await line.next("rights")).rights, ["control", "clipboard"]);
  line.send({ t: "view", screen: "1", max_side: 600, quality: 70, fps: 30 });
  for (const one of everything) line.send(one);
  await sync(2);
  assert.deepEqual(sink.did, ["move 43712 32833", "move 21867 65", "left down", "scroll 0 1", "KeyA down", "text a", "left up", "KeyA up"]);
  assert.deepEqual([fake.acts, board.text, (await line.next("clipboard")).text], [["lock"], "x", "x"]);
  assert.equal(source.grabs.length, 0, "no pictures without the right to see");
  await wait(1050); // "lock" cut the text off, and after that nothing is typed until the device paused
  line.send({ t: "key", key: "KeyB", down: true });
  await sync(3);
  host.setRights(id, []);
  assert.equal(sink.did.at(-1), "KeyB up", "taking the right away lets go");
  line.send({ t: "key", key: "KeyC", down: true });
  await sync(4);
  assert.equal(sink.did.at(-1), "KeyB up");
});
test("positions are clamped and meant for the chosen screen", async (t) => {
  assert.deepEqual(onDesktop(SCREENS, SCREENS[1], 0, 0), [21, 65]);
  assert.deepEqual(onDesktop(SCREENS, SCREENS[0], 1, 1), [65514, 65470]);
  const fake = await fakeHost(t), { token } = await newDevice(t, fake), line = await hello(t, fake, token);
  const at = (screen, x, y) => `move ${onDesktop(SCREENS, SCREENS[screen], x, y).join(" ")}`;
  line.send({ t: "move", x: -5, y: 7 });
  line.send(Buffer.concat([Buffer.from("010000001e", "hex"), Buffer.from('{"t":"move","x":1e999,"y":0.5}')])); // read as Infinity
  line.send({ t: "move", x: "1", y: 0 });
  line.send({ t: "move" });
  line.send({ t: "view", screen: "2", max_side: 600, quality: 70, fps: 5 });
  line.send({ t: "button", button: "right", down: true, x: 2, y: 0.5, clicks: 2 });
  line.send({ t: "button", button: "fourth", down: true, x: 0, y: 0 });
  line.send({ t: "button", button: "right", down: false, x: 0, y: 0.5 });
  line.send({ t: "scroll", dx: -1e9, dy: 1e9 });
  line.send({ t: "key", key: "Nonsense", down: true });
  line.send({ t: "text", text: "👋".repeat(1000) });
  line.send({ t: "text", text: "x".repeat(1001) });
  line.send({ t: "action", action: "explode" });
  line.send({ t: "ping", n: 1 });
  await line.next("pong");
  assert.deepEqual(fake.sink.did, [at(0, 0, 1), at(0, 1, 0.5), at(1, 1, 0.5), "right down", at(1, 0, 0.5), "right up", "scroll -50 50", `text ${"👋".repeat(1000)}`]);
  assert.deepEqual(fake.acts, []);
});
test("every key and button is let go when the line is cut", async (t) => {
  const fake = await fakeHost(t), { token } = await newDevice(t, fake), line = await hello(t, fake, token);
  for (const key of ["ShiftLeft", "KeyA", "KeyA"]) line.send({ t: "key", key, down: true });
  line.send({ t: "button", button: "left", down: true, x: 0, y: 0 });
  await until(() => fake.sink.did.length === 5);
  line.socket.destroy();
  await until(() => fake.sink.did.length >= 8);
  assert.deepEqual(fake.sink.did.slice(5), ["ShiftLeft up", "KeyA up", "left up"]);
  assert.equal(fake.host.state().connected, null);
});
test("a silent line is dead", async (t) => {
  const fake = await fakeHost(t, { times: { ping: 50, dead: 200 } }), { token } = await newDevice(t, fake), line = await hello(t, fake, token);
  line.send({ t: "key", key: "KeyA", down: true });
  await line.next("ping");
  await wait(100);
  line.send({ t: "pong", n: 1 });
  await wait(130); // longer than 200 ms after the key, but not after the pong
  assert.ok(!line.isClosed);
  await line.closed();
  assert.deepEqual(fake.sink.did, ["KeyA down", "KeyA up"]);
});
test("500 inputs a second, but letting go always gets through; the person at the computer wins", async (t) => {
  const fake = await fakeHost(t), { sink } = fake, { token } = await newDevice(t, fake), line = await hello(t, fake, token);
  line.send(Buffer.concat([jsonFrame({ t: "key", key: "KeyA", down: true }), ...Array(700).fill(jsonFrame({ t: "scroll", dx: 0, dy: 1 })), jsonFrame({ t: "key", key: "KeyA", down: false })]));
  await until(() => sink.did.includes("KeyA up"));
  assert.equal(sink.did.length, 501);
  await wait(1010);
  sink.did.length = 0;
  line.send({ t: "key", key: "KeyB", down: true });
  await until(() => sink.did.length === 1);
  sink.emit("local");
  assert.deepEqual(sink.did, ["KeyB down", "KeyB up"]);
  line.send({ t: "move", x: 0, y: 0 });
  line.send({ t: "ping", n: 1 });
  await line.next("pong");
  assert.equal(sink.did.length, 2);
  await wait(1010);
  line.send({ t: "scroll", dx: 0, dy: 1 });
  await until(() => sink.did.length === 3);
});

test("wake and remember, beside a session", async (t) => {
  const fake = await fakeHost(t, { knownMacs: () => ["aa:bb:cc:dd:ee:01"] }), one = await newDevice(t, fake, "One"), two = await newDevice(t, fake, "Two");
  await hello(t, fake, one.token);
  const line = await hello(t, fake, two.token, { for: "wake" });
  assert.deepEqual([line.got[0].t, line.got[0].screens, line.got[0].rights], ["welcome", [], []]);
  assert.deepEqual(fake.signs, ["show One"]);
  const ask = async (message) => { const { length } = line.got; line.send(message); return (await until(() => line.got[length])).code ?? line.got[length].t; };
  assert.equal(await ask({ t: "wake", mac: "aa:bb:cc:dd:ee:02" }), "unauthorized");
  assert.equal(await ask({ t: "remember", name: "NAS", mac: "AA-BB-CC-DD-EE-02" }), "remembered");
  assert.equal(await ask({ t: "wake", mac: "aa:bb:cc:dd:ee:02" }), "woken");
  assert.equal(await ask({ t: "wake", mac: "aa:bb:cc:dd:ee:01" }), "busy");
  await wait(1010);
  assert.equal(await ask({ t: "wake", mac: "aa:bb:cc:dd:ee:01" }), "woken");
  assert.equal(await ask({ t: "wake", mac: "x" }), "unauthorized");
  assert.deepEqual(fake.host.state().cards, [{ name: "NAS", mac: "aa:bb:cc:dd:ee:02" }]);
  assert.equal(await ask({ t: "remember", name: "", mac: "aa:bb:cc:dd:ee:03" }), "internal");
  for (let i = 1; i < 32; i++) assert.equal(await ask({ t: "remember", name: "x", mac: `aa:bb:cc:00:00:${i.toString(16).padStart(2, "0")}` }), "remembered");
  assert.equal(await ask({ t: "remember", name: "x", mac: "aa:bb:cc:dd:ee:03" }), "internal");
  assert.deepEqual(fake.woken, ["aa:bb:cc:dd:ee:02", "aa:bb:cc:dd:ee:01"]);
  line.send({ t: "key", key: "KeyA", down: true });
  line.send({ t: "view", screen: "1" });
  line.send({ t: "bye" });
  await line.closed();
  assert.deepEqual([fake.sink.did, fake.source.grabs], [[], []]);
  assert.deepEqual(fake.host.state().connections.map((past) => past.for), ["wake", "session"]);
});

test("a computer that does not let the app move and type says so, and only to a device that may control", async (t) => {
  const fake = await fakeHost(t), { id, token } = await newDevice(t, fake), states = (line) => line.got.filter((one) => one.t === "state");
  const say = (problem) => { fake.sink.problem = problem; fake.sink.emit("change"); };
  say("Not allowed");
  const line = await hello(t, fake, token);
  assert.deepEqual([line.got[0].t, line.got[0].state, line.got[0].input], ["welcome", "open", false]);
  say("Still not allowed"); // nothing new for the viewer
  say(null);
  fake.lock.set(true);
  say("Not allowed");
  fake.lock.set(false);
  fake.host.setRights(id, ["see"]);
  fake.host.setRights(id, ["see", "control"]);
  await until(() => states(line).length === 6);
  assert.deepEqual(states(line), [{ t: "state", state: "open" }, { t: "state", state: "locked" }, { t: "state", state: "locked", input: false }, { t: "state", state: "open", input: false }, { t: "state", state: "open" }, { t: "state", state: "open", input: false }]);
});

test("a computer that cannot be shown stays shut, also when it was on before", async (t) => {
  const { host, folder } = await fakeHost(t);
  await host.close();
  const { host: again } = await fakeHost(t, { folder, refusal: "Not here.", on: false });
  await assert.rejects(again.start(), { kind: "off", message: "Not here." });
  await assert.rejects(again.turnOn(), { message: "Not here." });
  assert.deepEqual([again.state().on, again.state().wanted, again.state().port], [false, true, null]);
});
test("nobody gets in before it was asked whether the screen is locked, and it says when that cannot be found out", async (t) => {
  let answer;
  const lock = Object.assign(new EventEmitter(), { unknown: true, locked() { return this.unknown; }, start: () => new Promise((done) => { answer = done; }) });
  const { host } = await fakeHost(t, { lock, on: false }), turning = host.turnOn();
  await until(() => answer, "it is asked");
  assert.deepEqual([host.state().on, host.state().port], [false, null]);
  answer();
  await turning;
  assert.deepEqual([host.state().on, host.state().lockUnknown], [true, true]);
  let changes = 0;
  host.on("change", () => { changes += 1; });
  lock.unknown = false;
  lock.emit("change");
  assert.deepEqual([host.state().lockUnknown, changes], [false, 1]);
});
test("until the sign is on the screen a device gets nothing and moves nothing, and without a sign it is sent away", async (t) => {
  let shown, failed;
  const fake = await fakeHost(t, { sign: { show: () => new Promise((yes, no) => { shown = yes; failed = no; }), hide() {} } }), device = await newDevice(t, fake);
  const say = async () => {
    const line = await dial(t, fake.port);
    for (const message of [{ t: "hello", v: 1, token: device.token }, { t: "view" }, { t: "key", key: "KeyA", down: true }]) line.send(message);
    await until(() => shown, "the sign is asked for");
    fake.host.setRights(device.id, ["see", "control"]);
    fake.source.emit("screens");
    await wait(80);
    assert.deepEqual([line.got, line.pictures, fake.source.grabs, fake.sink.did], [[], [], [], []]);
    return line;
  };
  const line = await say();
  shown();
  await line.next("welcome");
  assert.equal(line.got[0].t, "welcome");
  line.send({ t: "view" });
  await until(() => line.pictures.length, "a picture");
  line.send({ t: "bye" });
  await line.closed();
  shown = null; fake.source.grabs.length = 0;
  const other = await say();
  failed(new Error("no window"));
  await other.closed();
  assert.deepEqual(other.got.map((one) => one.code), ["internal"]);
});
