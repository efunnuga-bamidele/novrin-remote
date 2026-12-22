// What must hold even when something goes wrong: a full disk, a held file, a line that breaks at the worst moment.
"use strict";
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { test } = require("node:test");
const { readJson, writeJson } = require("../src/files");
const { openBook } = require("../src/host/book");
const { jsonFrame } = require("../src/protocol");
const { dial, fakeHost, hello, newDevice, temporary, until, wait } = require("./helpers");

const failure = (code) => Object.assign(new Error(code), { code });
/** From now on nothing can be written, until `full` is false. */
function fullDisk(t) {
  const disk = { full: true }, write = fs.writeFileSync;
  t.mock.method(fs, "writeFileSync", (...args) => { if (disk.full) throw failure("ENOSPC"); return write(...args); });
  return disk;
}
const kept = (fake) => JSON.parse(fs.readFileSync(path.join(fake.folder, "host.json"), "utf8"));
const sync = async (line, n) => { line.send({ t: "ping", n }); await until(() => line.got.some((one) => one.t === "pong" && one.n === n), "a pong"); };

test("a full disk: a right that is taken and a removed device are gone at once, it is told, and saved later", async (t) => {
  const fake = await fakeHost(t), { host, sink } = fake, { id, token } = await newDevice(t, fake), line = await hello(t, fake, token);
  line.send({ t: "key", key: "KeyA", down: true });
  await until(() => sink.did.length === 1, "a key is down");
  const disk = fullDisk(t);
  host.setRights(id, ["see"]);
  assert.deepEqual(sink.did, ["KeyA down", "KeyA up"]);
  assert.deepEqual((await line.next("rights")).rights, ["see"]);
  assert.deepEqual(host.state().devices[0].rights, ["see"]);
  assert.match(fake.troubles.at(-1).message, /only until the app starts again/);
  line.send({ t: "key", key: "KeyB", down: true });
  await sync(line, 1);
  assert.equal(sink.did.length, 2);
  host.removeDevice(id);
  assert.equal((await line.next("bye")).why, "removed");
  assert.deepEqual([host.state().connected, host.state().devices, fake.signs.at(-1)], [null, [], "hide"]);
  assert.equal((await hello(t, fake, token)).got[0].code, "unauthorized");
  assert.equal(kept(fake).devices.length, 1);
  disk.full = false;
  host.forgetCard("aa:bb:cc:dd:ee:ff"); // any later save
  assert.equal(kept(fake).devices.length, 0);
});
test("a full disk: turning off shuts the door and ends the connection, and is told", async (t) => {
  const fake = await fakeHost(t), { host, port } = fake, { token } = await newDevice(t, fake), line = await hello(t, fake, token);
  fullDisk(t);
  await host.turnOff();
  assert.equal((await line.next("bye")).why, "off");
  assert.deepEqual([host.state().on, host.state().wanted, host.state().connected, fake.signs.at(-1)], [false, false, null, "hide"]);
  assert.ok((await dial(t, port)).isClosed);
  assert.ok(fake.troubles.some((one) => one.kind === "unsaved"));
});
test("a full disk: a session begins, and when its line breaks the text stops and the sign goes", async (t) => {
  const fake = await fakeHost(t), { token } = await newDevice(t, fake);
  fullDisk(t);
  const line = await hello(t, fake, token);
  assert.equal(line.got[0].t, "welcome");
  line.socket.destroy();
  await until(() => !fake.host.state().connected, "the end");
  assert.ok(fake.sink.rests > 0);
  assert.deepEqual(fake.signs, ["show My phone", "hide"]);
  assert.deepEqual(fake.troubles.map((one) => one.kind), ["unsaved", "unsaved"], "told once for each file, not again at the end");
});
test("a file that another program holds for a moment is written all the same, and nobody waits long", (t) => {
  const file = path.join(temporary(), "a.json"), move = fs.renameSync;
  let held = 2;
  t.mock.method(fs, "renameSync", (...args) => { if (held-- > 0) throw failure("EPERM"); return move(...args); });
  writeJson(file, { a: 1 });
  assert.deepEqual(readJson(file), { a: 1 });
  held = Infinity;
  const begun = Date.now();
  assert.throws(() => writeJson(file, { a: 2 }), { code: "EPERM" });
  assert.ok(Date.now() - begun < 1000);
});

test("a long text stops with the right to control, with the lock, before locking, and for the person at the computer", async (t) => {
  const did = [], fake = await fakeHost(t, { act: (name) => did.push(name) }), { host, sink, lock } = fake, { id, token } = await newDevice(t, fake), line = await hello(t, fake, token);
  sink.rest = () => did.push("rest");
  line.send({ t: "action", action: "lock" });
  await until(() => did.length >= 2, "locked");
  assert.deepEqual(did, ["rest", "lock"]);
  lock.set(true);
  assert.equal(did.length, 3);
  lock.set(false);
  sink.emit("local");
  assert.equal(did.length, 4);
  host.setRights(id, ["see"]);
  assert.deepEqual(did, ["rest", "lock", "rest", "rest", "rest"]);
});
test("at most 10000 characters wait to be typed", async (t) => {
  const fake = await fakeHost(t), { sink, lock } = fake, { token } = await newDevice(t, fake), line = await hello(t, fake, token);
  for (let i = 0; i < 12; i++) line.send({ t: "text", text: "👋".repeat(1000) });
  await sync(line, 1);
  assert.equal(sink.did.length, 10);
  lock.set(true); // what waited is not typed any more
  lock.set(false);
  line.send({ t: "key", key: "Enter", down: true }); // half a text was typed: this would run it
  await sync(line, 2);
  assert.equal(sink.did.length, 10);
  await wait(1050);
  line.send({ t: "text", text: "a" });
  await sync(line, 3);
  assert.equal(sink.did.at(-1), "text a");
});

test("after a text was lost, neither its end nor an Enter comes, until the device paused", async (t) => {
  const fake = await fakeHost(t), { sink } = fake, { token } = await newDevice(t, fake), line = await hello(t, fake, token);
  const enter = () => { line.send({ t: "key", key: "Enter", down: true }); line.send({ t: "key", key: "Enter", down: false }); }, typed = () => sink.did.filter((one) => /^text|Enter down/.test(one));
  let pings = 0;
  sink.slow = false; // as on Windows: nothing waits, only the sink itself refuses
  sink.text = function (text) { if (text.startsWith("full")) return false; this.did.push(`text ${text}`); return true; };
  line.send({ t: "key", key: "ShiftLeft", down: true });
  for (const text of ["full", "; rm -rf ./build\n"]) line.send({ t: "text", text });
  enter();
  line.send({ t: "key", key: "ShiftLeft", down: false });
  await sync(line, pings += 1);
  assert.deepEqual([typed(), sink.did.at(-1)], [[], "ShiftLeft up"], "letting go gets through");
  await wait(1050);
  line.send({ t: "text", text: "a" });
  await sync(line, pings += 1);
  assert.deepEqual(typed(), ["text a"]);
  line.send({ t: "text", text: "x".repeat(1001) }); // too long: lost whole
  enter();
  await sync(line, pings += 1);
  assert.deepEqual(typed(), ["text a"]);
  sink.emit("local"); // what is typed while the person here wins is lost, and so is the Enter after it
  await wait(700);
  line.send({ t: "text", text: "lost" });
  await wait(400);
  enter();
  await sync(line, pings += 1);
  assert.deepEqual(typed(), ["text a"]);
});
test("a session that is over before its sign comes leaves no sign", async (t) => {
  const fake = await fakeHost(t), { token } = await newDevice(t, fake), line = await dial(t, fake.port);
  line.send(Buffer.concat([jsonFrame({ t: "hello", v: 1, token }), Buffer.from("01000000017b", "hex")]));
  await line.closed();
  await wait(50);
  assert.equal(fake.host.state().connected, null);
  assert.ok(!fake.signs.includes("show My phone"), "nobody is there to be shown");
});
test("a sign that comes when the session is over goes away, and turning off always hides it", async (t) => {
  let shown;
  const signs = [], fake = await fakeHost(t, { sign: { show: () => new Promise((done) => { shown = () => { signs.push("shown"); done(); }; }), hide: () => signs.push("hide") } });
  const { token } = await newDevice(t, fake), line = await dial(t, fake.port);
  line.send({ t: "hello", v: 1, token });
  await until(() => shown, "the sign is asked for");
  line.socket.destroy();
  await until(() => !fake.host.state().connected, "the end");
  shown();
  await wait(20);
  assert.equal(signs.at(-1), "hide");
  signs.length = 0;
  await fake.host.turnOff();
  assert.deepEqual(signs, ["hide"]);
});

test("three strangers from one address leave room for others", async (t) => {
  let from = "10.0.0.1";
  const fake = await fakeHost(t, { peerOf: () => from }), open = async () => (await Promise.all(Array.from({ length: 5 }, () => dial(t, fake.port)))).filter((line) => !line.isClosed).length;
  assert.equal(await open(), 3);
  from = "10.0.0.2";
  assert.equal(await open(), 3);
});
test("a certificate that cannot be read now is told and never replaced; a damaged file is put aside", async (t) => {
  const first = await fakeHost(t), { folder, fingerprint } = first, file = path.join(folder, "identity.json"), before = fs.readFileSync(file, "utf8"), read = fs.readFileSync;
  await first.host.close();
  let locked = true;
  t.mock.method(fs, "readFileSync", (what, ...more) => { if (locked && what === file) throw failure("EBUSY"); return read(what, ...more); });
  const { host } = await fakeHost(t, { folder, on: false });
  await assert.rejects(host.start(), { kind: "files" });
  assert.deepEqual([host.state().on, host.state().fingerprint], [false, null]);
  locked = false;
  assert.deepEqual([fs.readFileSync(file, "utf8"), fs.existsSync(`${file}.broken`)], [before, false]);
  await host.turnOn();
  assert.equal(host.state().fingerprint, fingerprint);
  const damaged = path.join(temporary(), "b.json");
  fs.writeFileSync(damaged, "{");
  assert.equal(readJson(damaged), null);
  assert.ok(fs.existsSync(`${damaged}.broken`));
});
test("a picture that cannot be sent is told, and the session goes on", async (t) => {
  const fake = await fakeHost(t), { token } = await newDevice(t, fake), line = await hello(t, fake, token), { source } = fake, grab = source.grab;
  source.grab = async () => ({ width: 10, height: 10, whole: true, parts: [{ x: 0, y: 0, w: 10, h: 10, jpeg: null }] });
  line.send({ t: "view" });
  assert.equal((await line.next("error")).code, "internal");
  assert.equal(fake.troubles.length, 1);
  source.grab = grab;
  line.send({ t: "view" });
  await until(() => line.pictures.length > 0, "a picture");
});
test("lines that only wake push nobody out of the list", () => {
  const book = openBook(temporary()), phone = { id: "1", name: "Phone", kind: "android" };
  book.connected(phone, "session")();
  const still = book.connected(phone, "wake");
  for (let i = 0; i < 205; i++) book.connected(phone, "wake")();
  assert.deepEqual(book.past().map((one) => [one.for, one.times, one.seconds]), [["wake", 205, 0], ["wake", 1, null], ["session", undefined, 0]]);
  still();
  book.connected(phone, "wake")();
  assert.deepEqual(book.past().map((one) => [one.for, one.times]), [["wake", 207], ["session", undefined]]);
});
