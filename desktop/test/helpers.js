"use strict";
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");

/** Removed when the test file is through: a host that closes later still writes its last connection. */
const folders = [], temporary = () => { const folder = fs.mkdtempSync(path.join(os.tmpdir(), "novrin-remote-test-")); folders.push(folder); return folder; };
process.on("exit", () => { for (const folder of folders) fs.rmSync(folder, { recursive: true, force: true }); });
const wait = (ms) => new Promise((done) => setTimeout(done, ms));
async function until(check, what = String(check), limit = 3000) {
  for (const end = Date.now() + limit; Date.now() < end; await wait(5)) { const value = await check(); if (value) return value; }
  throw new Error(`Never happened: ${what}`);
}
module.exports = { temporary, wait, until };

/* ---------------- a host with nothing real behind it, and a caller that speaks the bare protocol ---------------- */
const { EventEmitter } = require("node:events");
const tls = require("node:tls");
const { Host } = require("../src/host");
const { FrameReader, jsonFrame, parseJson, parsePicture, sha256, viewerProof } = require("../src/protocol");

const SCREENS = [
  { id: "1", name: "Main", width: 1000, height: 500, main: true, bounds: { x: 0, y: 0, width: 1000, height: 500 } },
  { id: "2", name: "Left", width: 500, height: 500, main: false, bounds: { x: -500, y: 0, width: 500, height: 500 } },
];
class FakeSource extends EventEmitter {
  grabs = []; stops = 0; changed = true; error = null; list = SCREENS;
  screens() { return this.list; }
  async grab(what) {
    this.grabs.push(what);
    if (this.error) throw this.error;
    if (!this.changed && !what.whole) return null;
    const width = Math.min(what.maxSide, 1000), height = width / 2, part = (x, w) => ({ x, y: 0, w, h: height, jpeg: Buffer.from(`jpeg ${this.grabs.length}`) });
    return what.whole ? { width, height, whole: true, parts: [part(0, width)] } : { width, height, whole: false, parts: [part(0, 64), part(64, 64)] };
  }
  stop() { this.stops += 1; }
}
class FakeSink extends EventEmitter {
  did = []; problem = null; rests = 0;
  rest() { this.rests += 1; }
  state() { return { ready: !this.problem, localWins: false, problem: this.problem }; }
  move(x, y) { this.did.push(`move ${x} ${y}`); }
  button(name, down) { this.did.push(`${name} ${down ? "down" : "up"}`); }
  scroll(dx, dy) { this.did.push(`scroll ${dx} ${dy}`); }
  key(code, down) { if (code === "Nonsense") return false; this.did.push(`${code} ${down ? "down" : "up"}`); return true; }
  text(text) { this.did.push(`text ${text}`); }
}
/** A host on 127.0.0.1, turned on. Everything it did is in the fakes. */
async function fakeHost(t, options = {}) {
  const source = new FakeSource(), sink = new FakeSink(), signs = [], acts = [], woken = [], troubles = [], lock = Object.assign(new EventEmitter(), { is: false, locked() { return this.is; }, set(is) { this.is = is; this.emit("change"); } });
  const board = { text: "from the host", read() { return this.text; }, write(text) { this.text = text; } };
  const folder = options.folder ?? temporary(t);
  const host = new Host({
    folder, name: "Desk", system: "windows", port: 0, bind: "127.0.0.1", source, sink, lock, clipboard: board, act: (name) => { acts.push(name); },
    sign: { show: (who) => { signs.push(`show ${who.name}`); }, hide: () => signs.push("hide") }, interfaces: {}, wake: async (mac) => { woken.push(mac); return 1; },
    ...options, limits: { perSecond: 1000, ...options.limits },
  });
  host.on("trouble", (error) => troubles.push(error));
  t.after(() => host.close());
  if (options.on !== false) await host.turnOn();
  return { host, source, sink, signs, acts, woken, troubles, lock, board, folder, get port() { return host.state().port; }, get fingerprint() { return host.state().fingerprint; } };
}
/** Connects and speaks frames. `got` holds every message and picture in order. */
async function dial(t, port, { seen = true } = {}) {
  const socket = tls.connect({ host: "127.0.0.1", port, rejectUnauthorized: false }), reader = new FrameReader({ pictures: true }), got = [], pictures = [];
  let closed = false;
  socket.on("error", () => {});
  socket.on("close", () => { closed = true; });
  socket.on("data", (data) => {
    for (const { type, content } of reader.push(data)) {
      if (type === 1) { got.push(parseJson(content)); continue; }
      const picture = parsePicture(content);
      pictures.push(picture);
      if (seen && picture.last) send({ t: "seen", number: picture.number });
    }
  });
  const send = (message) => { if (!closed) socket.write(Buffer.isBuffer(message) ? message : jsonFrame(message)); };
  t.after(() => socket.destroy());
  await new Promise((done) => { socket.once("secureConnect", done); socket.once("close", done); });
  const next = (kind) => until(() => got.find((one) => one.t === kind), `message ${kind}`);
  return { socket, got, pictures, send, next, fingerprint: closed ? null : sha256(socket.getPeerCertificate().raw), closed: () => until(() => closed, "closed"), get isClosed() { return closed; } };
}
async function pairWith(t, port, code, name = "My phone", change = {}) {
  const line = await dial(t, port);
  line.send({ t: "pair", v: 1, name, kind: "android", proof: viewerProof({ code, fingerprint: line.fingerprint, name }), ...change });
  await line.closed();
  return line.got[0];
}
/** Pairs a new device the proper way. */
async function newDevice(t, fake, name) {
  const answer = await pairWith(t, fake.port, fake.host.startPairing().code, name);
  return { id: answer.device_id, token: answer.token };
}
async function hello(t, fake, token, change = {}, options) {
  const line = await dial(t, fake.port, options);
  line.send({ t: "hello", v: 1, token, codecs: ["jpeg"], max_side: 2560, ...change });
  await until(() => line.got.length > 0, "an answer");
  return line;
}
Object.assign(module.exports, { SCREENS, FakeSource, FakeSink, fakeHost, dial, pairWith, newDevice, hello });
