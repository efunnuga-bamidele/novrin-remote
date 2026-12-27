// The host's side of the meeting point: it waits in its rooms, and every caller becomes a connection to its own port.
"use strict";
const { EventEmitter } = require("node:events");
const net = require("node:net");
const { roomOf } = require("./address");
const { join, joined, LOCAL } = require("./join");

const TIMES = { ping: 30_000, dead: 75_000, answer: 10_000, rests: [1000, 2000, 5000, 15_000, 30_000, 60_000], farewell: 200 };
const LINES = 8, UNJOINED = 3, CALLS = 30, MINUTE = 60_000, REFUSED = 4002, REPLACED = 4004;
/** How long to rest before try number `tries`, give or take a fifth, so that not all computers come back at the same moment. */
const restOf = (tries, rests = TIMES.rests, chance = Math.random()) => rests[Math.min(tries, rests.length - 1)] * (0.8 + 0.4 * chance);

/** Waits in one room and comes back whenever the line is lost, until close(). `state`: calling, waiting, lost or refused. */
class Room {
  #with; #socket = null; #timer = null; #tries = 0; #calls = []; #over = false; state = "calling";
  constructor(how) { this.#with = how; this.#call(); }
  close() { this.#over = true; this.#leave(); }

  #leave() {
    const socket = this.#socket;
    this.#socket = null;
    clearTimeout(this.#timer);
    clearInterval(this.#timer);
    if (!socket) return;
    socket.onopen = socket.onmessage = socket.onclose = null;
    socket.onerror = () => {};
    socket.close();
  }
  /** At most 30 calls a minute are answered here, however often somebody calls. */
  #mayAnswer(now) {
    this.#calls = this.#calls.filter((at) => now - at < MINUTE);
    return this.#calls.length < CALLS && this.#calls.push(now) > 0;
  }
  #set(state) { if (this.state !== state) { this.state = state; this.#with.changed(); } }
  #lost(code) {
    if (this.#over) return;
    this.#leave();
    const { rests } = this.#with.times;
    if (code === REPLACED) this.#tries = rests.length; // another program has the same room: no fight about it
    this.#timer = setTimeout(() => this.#call(), restOf(this.#tries, rests));
    this.#tries += 1;
    this.#set(code === REFUSED ? "refused" : "lost");
  }
  #call() {
    const { relay, key, secret, times, called } = this.#with, socket = new WebSocket(`${relay}/v1/wait/${roomOf(secret)}`);
    let heard = Date.now();
    this.#socket = socket;
    this.#timer = setTimeout(() => this.#lost(), times.answer);
    socket.onopen = () => socket.send(JSON.stringify({ t: "wait", secret, ...(key && { key }) }));
    socket.onclose = ({ code }) => this.#lost(code);
    socket.onerror = () => { if (socket.readyState !== 1) this.#lost(); };
    socket.onmessage = ({ data }) => {
      heard = Date.now();
      let said = null;
      if (data !== "pong") try { said = JSON.parse(data); } catch { /* not ours */ }
      if (said?.t === "call" && /^[0-9a-f]{32}$/.test(said.line)) { if (this.#mayAnswer(heard)) called(`${relay}/v1/answer/${roomOf(secret)}/${said.line}`); return; }
      if (said?.t !== "waiting" || this.state === "waiting") return;
      this.#tries = 0;
      clearTimeout(this.#timer);
      let last = heard;
      this.#timer = setInterval(() => {
        const now = Date.now();
        if (now - heard >= times.dead) this.#lost(); else if (now - last >= times.ping) { last = now; socket.send("ping"); }
      }, times.ping / 10);
      this.#set("waiting");
    };
  }
}

/** Event: "change", when state() is new. */
class Waiting extends EventEmitter {
  #times; #rooms = new Map(); #lines = new Set(); #place = null; #port = null;
  constructor(times) { super(); this.#times = { ...TIMES, ...times }; }

  /** Waits in the rooms of exactly these secrets, which may be none. Lines that are there already stay. */
  wait({ relay, key, port }, secrets) {
    const place = `${relay}#${key}`;
    this.#port = port;
    for (const [secret, room] of this.#rooms) if (place !== this.#place || !secrets.includes(secret)) { room.close(); this.#rooms.delete(secret); }
    this.#place = place;
    for (const secret of secrets) if (!this.#rooms.has(secret)) this.#rooms.set(secret, new Room({ relay, key, secret, times: this.#times, called: (url) => this.#answer(url, secret), changed: () => this.emit("change") }));
  }
  /** Leaves every room and ends every line. A goodbye that was just said still gets out. */
  close() {
    for (const room of this.#rooms.values()) room.close();
    this.#rooms.clear();
    this.#place = null;
    for (const one of this.#lines) this.#end(one);
  }
  /** Leaves this room and ends the lines that came through it, in the same way. */
  leave(secret) {
    this.#rooms.get(secret)?.close();
    this.#rooms.delete(secret);
    for (const one of this.#lines) if (one.secret === secret) this.#end(one);
  }
  #end(one) { one.stop.abort(); one.bridge?.end(this.#times.farewell); }
  /** Of the room with this secret, or of all together: "waiting" when every one waits, also when there is none to wait in. null: it is not at the meeting point. */
  state(secret) {
    if (secret !== undefined) return this.#rooms.get(secret)?.state ?? null;
    const states = [...this.#rooms.values()].map((room) => room.state);
    return this.#place === null ? null : ["refused", "lost", "calling"].find((one) => states.includes(one)) ?? "waiting";
  }
  /** Fulfilled when the first call of this room has come to something, or after `limit`. */
  settled(secret, limit) {
    return new Promise((done) => {
      const look = () => { if (this.state(secret) !== "calling") over(); }, over = () => { clearTimeout(timer); this.off("change", look); done(); }, timer = setTimeout(over, limit);
      this.on("change", look);
      look();
    });
  }
  /** Whether the connection from this port of this computer came through the meeting point. */
  has(port) { return [...this.#lines].some((one) => one.line?.localPort === port); }

  async #answer(url, secret) {
    if (this.#lines.size >= LINES || [...this.#lines].filter((one) => !one.bridge).length >= UNJOINED) return;
    const one = { secret, stop: new AbortController(), line: null, bridge: null }, { signal } = one.stop, over = () => this.#lines.delete(one);
    this.#lines.add(one);
    try {
      const { socket, early } = await joined(url, { limit: this.#times.answer, signal });
      if (signal.aborted) { socket.close(); return over(); }
      one.line = net.connect({ port: this.#port, host: LOCAL });
      one.line.setNoDelay(true);
      one.bridge = join(socket, one.line, over, early);
    } catch { over(); /* the caller has gone, or the meeting point: the caller hears it there */ }
  }
}
module.exports = { Waiting, restOf, TIMES };
