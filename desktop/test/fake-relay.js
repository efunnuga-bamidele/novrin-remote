// A meeting point for tests: only what relay/src/worker.js does, in plain Node on 127.0.0.1, so that the tests need no packages.
"use strict";
const { createHash, randomBytes } = require("node:crypto");
const http = require("node:http");

const CLOSE = { ended: 4000, nobody: 4001, refused: 4002, busy: 4003, replaced: 4004, broken: 4005 };
const MOST = { text: 1024, bytes: 65_536, unanswered: 3, lines: 8, answer: 10_000 };
const PATH = /^\/v1\/(?:(wait|call)\/([0-9a-f]{64})|(answer)\/([0-9a-f]{64})\/([0-9a-f]{32}))$/;
const sha256 = (text) => createHash("sha256").update(text).digest("hex");

/** The other end of one WebSocket. */
class Peer {
  open = true; #socket; #rest = Buffer.alloc(0); #parts = [];
  constructor(socket, { message, closed }) {
    this.#socket = socket;
    this.message = message; this.closed = closed;
    socket.setNoDelay(true);
    socket.on("data", (data) => this.#read(data));
    socket.on("error", () => {});
    socket.on("close", () => this.#gone());
  }
  #gone() { if (this.open) { this.open = false; this.closed(); } }
  #frame(kind, content) {
    const { length } = content, head = length < 126 ? Buffer.from([0x80 | kind, length]) : length < 65_536 ? Buffer.from([0x80 | kind, 126, length >> 8, length & 255]) : Buffer.alloc(10);
    if (length >= 65_536) { head[0] = 0x80 | kind; head[1] = 127; head.writeBigUInt64BE(BigInt(length), 2); }
    if (!this.#socket.destroyed) this.#socket.write(Buffer.concat([head, content]));
  }
  send(what) { if (this.open) this.#frame(typeof what === "string" ? 1 : 2, Buffer.from(what)); }
  close(code) {
    if (!this.open) return;
    this.open = false;
    this.#frame(8, Buffer.from([code >> 8, code & 255]));
    this.#socket.end();
  }
  #read(data) {
    this.#rest = Buffer.concat([this.#rest, data]);
    for (;;) {
      const rest = this.#rest;
      if (rest.length < 2) return;
      let length = rest[1] & 127, at = 2;
      if (length === 126) { if (rest.length < 4) return; length = rest.readUInt16BE(2); at = 4; } else if (length === 127) { if (rest.length < 10) return; length = Number(rest.readBigUInt64BE(2)); at = 10; }
      if (rest.length < at + 4 + length) return;
      const mask = rest.subarray(at, at + 4), content = Buffer.from(rest.subarray(at + 4, at + 4 + length)), kind = rest[0] & 15;
      this.#rest = rest.subarray(at + 4 + length);
      for (let i = 0; i < length; i++) content[i] ^= mask[i & 3];
      if (kind === 8) { if (this.open) { this.#frame(8, content.subarray(0, 2)); this.#socket.end(); } this.#gone(); return; }
      if (kind === 9) { this.#frame(10, content); continue; }
      if (kind === 10) continue;
      this.#parts.push({ kind, content });
      if (!(rest[0] & 128)) continue;
      const parts = this.#parts.splice(0), whole = Buffer.concat(parts.map((one) => one.content));
      if (this.open) this.message(parts[0].kind === 1 ? whole.toString() : whole);
    }
  }
}

/** `calls`: { path, at, origin } of everybody who came. hold(true): nothing is read from anybody until hold(false). stop(): gone, with every line. */
async function startRelay({ port = 0, key = "" } = {}) {
  const rooms = new Map(), sockets = new Set(), calls = [];
  function enter(kind, room, called, socket) {
    if (!rooms.has(room)) rooms.set(room, new Set());
    const here = rooms.get(room), at = Date.now(), all = (role) => [...here].filter((one) => one.peer.open && one.role === role), on = (line, role) => all(role).find((one) => one.line === line);
    const end = (one, code) => { one.role = "over"; here.delete(one); one.peer.close(code); };
    const over = (one) => { one.peer.send('{"t":"ended"}'); end(one, CLOSE.ended); };
    const across = () => (me.role === "caller" ? on(me.line, "answerer") : me.role === "answerer" ? on(me.line, "caller") : null);
    const me = { role: "over", peer: null };
    const message = (said) => {
      if (said === "ping") return me.peer.send("pong");
      if (me.role === "caller" || me.role === "answerer") {
        const other = across();
        if (!me.joined || typeof said === "string" || said.length > MOST.bytes) { end(me, CLOSE.broken); if (other) over(other); } else if (other) other.peer.send(said); else end(me, CLOSE.ended);
      } else if (me.role === "new") {
        let told = null;
        try { if (typeof said === "string" && said.length <= MOST.text) told = JSON.parse(said); } catch { /* not ours */ }
        if (told?.t !== "wait" || typeof told.secret !== "string" || (key && String(told.key) !== key) || sha256(told.secret) !== room) return end(me, CLOSE.refused);
        for (const old of all("host")) end(old, CLOSE.replaced);
        me.role = "host";
        me.peer.send('{"t":"waiting"}');
      } else if (me.role === "host") end(me, CLOSE.broken);
    };
    me.peer = new Peer(socket, { message, closed() { const other = across(); me.role = "over"; here.delete(me); if (other) over(other); } });
    for (const one of [...all("new"), ...all("caller")]) if (!one.joined && at - one.at > MOST.answer) end(one, CLOSE.nobody);
    here.add(me);
    if (kind === "wait") {
      const [oldest, ...more] = all("new"); // in the order they came
      if (more.length + 1 >= MOST.unanswered) end(oldest, CLOSE.busy); // silent ones cannot keep the owner out
      Object.assign(me, { role: "new", at });
    } else if (kind === "call") {
      const [host] = all("host"), callers = all("caller");
      if (!host) return end(me, CLOSE.nobody);
      if (callers.length >= MOST.lines || callers.filter((one) => !one.joined).length >= MOST.unanswered) return end(me, CLOSE.busy);
      Object.assign(me, { role: "caller", line: randomBytes(16).toString("hex"), joined: false, at });
      host.peer.send(JSON.stringify({ t: "call", line: me.line }));
    } else {
      const caller = on(called, "caller");
      if (!caller || caller.joined) return end(me, CLOSE.nobody);
      Object.assign(me, { role: "answerer", line: called, joined: true, at });
      caller.joined = true;
      for (const one of [me, caller]) one.peer.send('{"t":"open"}');
    }
  }
  const server = http.createServer((request, answer) => { answer.writeHead(PATH.test(request.url) ? 426 : 404); answer.end(); });
  server.on("connection", (socket) => { sockets.add(socket); socket.on("close", () => sockets.delete(socket)); });
  server.on("upgrade", (request, socket) => {
    const [, first, one, answer, other, called] = PATH.exec(request.url) ?? [], { origin } = request.headers;
    calls.push({ path: request.url, at: Date.now(), origin });
    const status = !(first ?? answer) ? "404 Not Found" : origin !== undefined ? "403 Forbidden" : null;
    if (status) return socket.end(`HTTP/1.1 ${status}\r\nConnection: close\r\nContent-Length: 0\r\n\r\n`);
    const accept = createHash("sha1").update(`${request.headers["sec-websocket-key"]}258EAFA5-E914-47DA-95CA-C5AB0DC85B11`).digest("base64");
    socket.write(`HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ${accept}\r\n\r\n`);
    enter(first ?? answer, one ?? other, called, socket);
  });
  await new Promise((done, failed) => { server.once("error", failed); server.listen(port, "127.0.0.1", done); });
  return {
    url: `ws://127.0.0.1:${server.address().port}`, port: server.address().port, calls,
    hold(on) { for (const socket of sockets) if (on) socket.pause(); else socket.resume(); },
    stop() { for (const socket of sockets) socket.destroy(); return new Promise((done) => server.close(done)); },
  };
}
module.exports = { startRelay };
