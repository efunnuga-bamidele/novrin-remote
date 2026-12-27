// One line through the meeting point: a WebSocket on one side, a TCP connection of this computer on the other. What passes is TLS and is only passed on.
"use strict";
const net = require("node:net");
const { Trouble } = require("../trouble");

const LOCAL = "127.0.0.1", PIECE = 65_536, WAITS = 1024 * 1024, HELD = 40 * 1024 * 1024, LOOK = 5, GATHER = 10, FAREWELL = 1500;
const OPEN = 1; // WebSocket.OPEN

/**
 * Passes bytes both ways until one side ends. While more than 1 MB waits for the meeting point nothing is read here.
 * A WebSocket cannot be told to wait: when more than two of the largest pictures lie here unread, the line is cut.
 * The meeting point counts messages, so what the line says is gathered: for 10 ms after its first bytes, or until a message is full.
 * `early`: what the other side said before there was a line, see keep().
 * Gives { end(ms) }: ends it at once, or after `ms`, so that a last word gets through. `over()` is called once.
 */
function join(socket, line, over = () => {}, early = { data: [], ended: false }) {
  let done = false, looking = null, gathered = [], size = 0, timer = null;
  const flush = () => {
    clearTimeout(timer);
    timer = null;
    if (size && socket.readyState === OPEN) socket.send(Buffer.concat(gathered, size));
    gathered = [];
    size = 0;
  };
  const finish = (gently) => {
    if (done) return;
    done = true;
    clearInterval(looking);
    flush();
    socket.onmessage = null;
    socket.close();
    if (gently) { line.end(); setTimeout(() => line.destroy(), FAREWELL).unref(); } else line.destroy();
    over();
  };
  const full = () => socket.bufferedAmount > WAITS;
  line.on("data", (chunk) => {
    if (done || socket.readyState !== OPEN) return;
    for (let rest = chunk; rest.length;) {
      const part = rest.subarray(0, PIECE - size);
      gathered.push(part);
      size += part.length;
      rest = rest.subarray(part.length);
      if (size === PIECE) flush(); else timer ??= setTimeout(flush, GATHER);
    }
    if (!full() || looking) return;
    line.pause();
    looking = setInterval(() => { if (!full()) { clearInterval(looking); looking = null; line.resume(); } }, LOOK); // a WebSocket does not tell when it is empty
  });
  line.on("end", () => finish(true));
  line.on("close", () => finish(false));
  line.on("error", () => finish(false));
  const pass = (data) => {
    if (done) return;
    if (typeof data === "string") return finish(true); // the other side ended
    if (!(data instanceof ArrayBuffer) || data.byteLength > PIECE) return finish(false);
    line.write(Buffer.from(data));
    if (line.writableLength > HELD) finish(false);
  };
  socket.onmessage = ({ data }) => pass(data);
  socket.onclose = socket.onerror = () => finish(true);
  for (const data of early.data) pass(data);
  if (early.ended) finish(true);
  return { end(ms = 0) { if (ms) setTimeout(() => finish(false), ms); else finish(false); } };
}

/** What the other side says, and its end, until join() has a line for it: kept in order, and no more of it than join() would let lie. */
function keep(socket) {
  const early = { data: [], ended: false };
  let size = 0;
  const stop = () => { early.ended = true; socket.onmessage = socket.onclose = null; socket.onerror = () => {}; socket.close(); };
  socket.onmessage = ({ data }) => {
    early.data.push(data);
    if (!(data instanceof ArrayBuffer) || data.byteLength > PIECE) return stop(); // the end, or against the rules: join() knows
    size += data.byteLength;
    if (size > HELD) { early.data = [null]; stop(); }
  };
  socket.onclose = socket.onerror = stop;
  return early;
}

const CODES = { 4001: "absent", 4002: "locked_out", 4003: "crowded" };
/** Calls the meeting point and waits until both sides are there. Before that nothing is sent. Gives { socket, early }, both for join(). */
const joined = (url, { limit, signal }) => new Promise((resolve, reject) => {
  if (signal?.aborted) return reject(new Trouble("stopped"));
  const socket = new WebSocket(url);
  let there = false;
  socket.binaryType = "arraybuffer";
  const settle = () => { clearTimeout(timer); signal?.removeEventListener("abort", stop); socket.onopen = socket.onmessage = socket.onclose = socket.onerror = null; };
  const fail = (kind) => { settle(); socket.onerror = () => {}; socket.close(); reject(new Trouble(kind)); };
  const stop = () => fail("stopped"), timer = setTimeout(() => fail(there ? "absent" : "meeting"), limit);
  signal?.addEventListener("abort", stop);
  socket.onopen = () => { there = true; };
  socket.onmessage = ({ data }) => { if (data !== '{"t":"open"}') return fail("meeting"); settle(); resolve({ socket, early: keep(socket) }); };
  socket.onclose = ({ code }) => fail(CODES[code] ?? "meeting");
  socket.onerror = () => { if (!there) fail("meeting"); };
});

/** The viewer's side: a port of this computer that leads into the room and takes exactly one connection. Gives { port, close() }. */
async function callRoom({ relay, room }, { limit, signal }) {
  const { socket, early } = await joined(`${relay}/v1/call/${room}`, { limit, signal });
  return new Promise((resolve, reject) => {
    let taken = false;
    const server = net.createServer((line) => { if (taken) return line.destroy(); taken = true; server.close(); join(socket, line, undefined, early); });
    const close = () => { if (taken) return; taken = true; server.close(); socket.close(); };
    server.once("error", (cause) => { close(); reject(new Trouble("internal", undefined, { cause })); });
    server.listen({ port: 0, host: LOCAL }, () => resolve({ port: server.address().port, close }));
  });
}
module.exports = { join, joined, callRoom, LOCAL, WAITS, HELD, PIECE };
