import assert from "node:assert/strict";
import { createHash, randomBytes } from "node:crypto";
import { request } from "node:http";
import { after, before, test } from "node:test";
import { start } from "../local.js";

let place, locked;
before(async () => { [place, locked] = await Promise.all([start(), start({ key: "sesame" })]); });
after(() => Promise.all([place.stop(), locked.stop()]));

const newRoom = () => { const secret = randomBytes(32).toString("base64url"); return { secret, room: createHash("sha256").update(secret).digest("hex") }; };
/** A WebSocket whose messages are waited for one by one. */
function dial(path, at = place) {
  const socket = new WebSocket(`${at.url}/v1/${path}`), got = [], waits = [];
  socket.binaryType = "arraybuffer";
  const push = (one) => { const next = waits.shift(); if (next) next(one); else got.push(one); };
  socket.onmessage = ({ data }) => push(typeof data === "string" ? (data.startsWith("{") ? JSON.parse(data) : data) : Buffer.from(data));
  socket.onclose = ({ code }) => push({ closed: code });
  const next = () => (got.length ? Promise.resolve(got.shift()) : new Promise((resolve, reject) => { const timer = setTimeout(() => reject(new Error(`nothing came on ${path.slice(0, 10)}`)), 5000); waits.push((one) => { clearTimeout(timer); resolve(one); }); }));
  return { socket, next, got, send: (one) => socket.send(one), opened: new Promise((resolve) => { socket.onopen = resolve; }) };
}
async function host({ secret, room }, extra = {}, at = place) {
  const one = dial(`wait/${room}`, at);
  await one.opened;
  one.send(JSON.stringify({ t: "wait", secret, ...extra }));
  return one;
}
async function waiting(room) { const one = await host(room); assert.deepEqual(await one.next(), { t: "waiting" }); return one; }
async function joined(room, waiter) {
  const viewer = dial(`call/${room.room}`), { t, line } = await waiter.next();
  assert.equal(t, "call");
  const answer = dial(`answer/${room.room}/${line}`);
  assert.deepEqual([await viewer.next(), await answer.next()], [{ t: "open" }, { t: "open" }]);
  return { viewer, answer, line };
}

test("joins two sides and passes every byte in order, both ways", async () => {
  const room = newRoom(), { viewer, answer } = await joined(room, await waiting(room));
  const sent = Array.from({ length: 200 }, (_, n) => { const one = randomBytes(n % 5 === 0 ? 65_536 : 1 + n * 17); one[0] = n; return one; });
  for (const one of sent) { viewer.send(one); answer.send(one); }
  for (const one of sent) { assert.ok(one.equals(await answer.next())); assert.ok(one.equals(await viewer.next())); }
});
test("two callers at once do not hear each other", async () => {
  const room = newRoom(), waiter = await waiting(room), a = await joined(room, waiter), b = await joined(room, waiter);
  a.viewer.send(Buffer.from("a")); b.viewer.send(Buffer.from("b"));
  assert.equal(String(await a.answer.next()), "a"); assert.equal(String(await b.answer.next()), "b");
  assert.equal(a.answer.got.length + b.answer.got.length, 0);
});
test("when one side ends, the other hears it", async () => {
  const room = newRoom(), waiter = await waiting(room), a = await joined(room, waiter), b = await joined(room, waiter);
  const from = Date.now();
  a.viewer.socket.close(); assert.deepEqual(await a.answer.next(), { t: "ended" });
  b.answer.socket.close(); assert.deepEqual(await b.viewer.next(), { t: "ended" });
  assert.ok(Date.now() - from < 1000, "at once");
});
test("nobody waits: says so", async () => { assert.deepEqual(await dial(`call/${newRoom().room}`).next(), { closed: 4001 }); });
test("only the one with the secret may wait in a room", async () => {
  const room = newRoom(), real = await waiting(room), thief = await host({ secret: newRoom().secret, room: room.room });
  assert.deepEqual(await thief.next(), { closed: 4002 });
  await joined(room, real);
});
test("silent ones in the door do not keep the owner out", async () => {
  const room = newRoom();
  for (let n = 0; n < 5; n++) await dial(`wait/${room.room}`).opened;
  await joined(room, await waiting(room));
});
test("the owner coming again takes the place; lines go on", async () => {
  const room = newRoom(), first = await waiting(room), line = await joined(room, first), second = await waiting(room);
  assert.deepEqual(await first.next(), { closed: 4004 });
  line.viewer.send(Buffer.from("still")); assert.equal(String(await line.answer.next()), "still");
  await joined(room, second);
});
test("a line is taken once, and only by its number", async () => {
  const room = newRoom(), { line } = await joined(room, await waiting(room));
  assert.deepEqual(await dial(`answer/${room.room}/${line}`).next(), { closed: 4001 });
  assert.deepEqual(await dial(`answer/${room.room}/${"0".repeat(32)}`).next(), { closed: 4001 });
});
test("three wait to be joined, not more; leaving makes place", async () => {
  const room = newRoom(), waiter = await waiting(room), three = [];
  for (let n = 0; n < 3; n++) { three.push(dial(`call/${room.room}`)); await waiter.next(); }
  assert.deepEqual(await dial(`call/${room.room}`).next(), { closed: 4003 });
  three[0].socket.close();
  await three[0].next();
  await joined(room, waiter);
});
test("eight lines, not more", async () => {
  const room = newRoom(), waiter = await waiting(room);
  for (let n = 0; n < 8; n++) await joined(room, waiter);
  assert.deepEqual(await dial(`call/${room.room}`).next(), { closed: 4003 });
});
test("broken rules end the line: too early, text, too long", async () => {
  const room = newRoom(), waiter = await waiting(room), early = dial(`call/${room.room}`);
  await Promise.all([waiter.next(), early.opened]); early.send(Buffer.from("x"));
  assert.deepEqual(await early.next(), { closed: 4005 });
  for (const bad of ["text", Buffer.alloc(65_537)]) {
    const { viewer, answer } = await joined(room, waiter);
    viewer.send(bad);
    assert.deepEqual([await viewer.next(), await answer.next()], [{ closed: 4005 }, { t: "ended" }]);
  }
});
test("ping is answered to who waits", async () => { const room = newRoom(), waiter = await waiting(room); waiter.send("ping"); assert.equal(await waiter.next(), "pong"); });
test("with a key: only hosts that know it", async () => {
  for (const extra of [{}, { key: "wrong" }]) assert.deepEqual(await (await host(newRoom(), extra, locked)).next(), { closed: 4002 });
  assert.deepEqual(await (await host(newRoom(), { key: "sesame" }, locked)).next(), { t: "waiting" });
});
test("anything else is turned away: other addresses, no WebSocket, web pages", async () => {
  const at = place.url.replace("ws", "http"), room = newRoom().room;
  const got = await Promise.all(["/", "/v1/call/abc", `/v1/call/${room}?x=1`, `/v1/call/${room}`].map((path) => fetch(at + path).then(({ status }) => status)));
  assert.deepEqual(got, [200, 404, 404, 426]);
  const page = await new Promise((resolve, reject) => {
    const one = request(`${at}/v1/call/${room}`, { headers: { Connection: "Upgrade", Upgrade: "websocket", "Sec-WebSocket-Version": "13", "Sec-WebSocket-Key": randomBytes(16).toString("base64"), Origin: "https://example.org" } }, (answer) => { answer.resume(); resolve(answer.statusCode); });
    one.on("upgrade", (_, socket) => { socket.destroy(); resolve(101); }).on("error", reject).end();
  });
  assert.equal(page, 403);
});
