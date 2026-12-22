// One connection, the same on both sides: frames in, frames out, ping and pong, and the silence that means the end.
"use strict";
const { EventEmitter } = require("node:events");
const { EARLY_LIMIT, JSON_TYPE, FrameReader, jsonFrame, parseJson, pictureFrame } = require("./frames");
const { parsePicture, pictureHeader } = require("./picture");
const { Trouble } = require("../trouble");

const TIMES = { ping: 5000, dead: 15_000, farewell: 1500 };
const WAITING = 48 * 1024 * 1024; // more than two of the largest pictures: nobody is reading any more

/**
 * Events: "message" (object), "picture" (header and jpeg, only with `pictures`), "close" (Trouble, or null when this side ended it), once.
 * `early`: only 4 KB may come before open() is called.
 */
class Line extends EventEmitter {
  #socket; #reader; #times; #early; #heard = Date.now(); #timer = null; #number = 0; #over = false;
  constructor(socket, { pictures = false, early = false, times } = {}) {
    super();
    this.#socket = socket;
    this.#reader = new FrameReader({ pictures });
    this.#times = { ...TIMES, ...times };
    this.#early = early ? EARLY_LIMIT : Infinity;
    socket.setNoDelay(true);
    socket.on("data", (chunk) => this.#read(chunk));
    socket.on("error", () => this.cut(new Trouble("unreachable")));
    socket.on("close", () => this.cut(new Trouble("unreachable")));
  }
  get over() { return this.#over; }

  #read(chunk) {
    if (this.#over) return;
    this.#heard = Date.now();
    try {
      if ((this.#early -= chunk.length) < 0) throw new Trouble("strange");
      for (const { type, content } of this.#reader.push(chunk)) {
        if (type === JSON_TYPE) this.#message(parseJson(content)); else this.emit("picture", parsePicture(content));
        if (this.#over) return;
      }
    } catch (error) { // whatever a stranger sends ends this connection, never the program
      this.cut(error instanceof Trouble ? error : new Trouble("internal", undefined, { cause: error }));
    }
  }
  #message(message) {
    if (message.t === "ping") this.send({ t: "pong", n: Number.isSafeInteger(message.n) ? message.n : 0 });
    else if (message.t !== "pong") this.emit("message", message);
  }
  #write(data) {
    if (this.#over) return;
    this.#socket.write(data);
    if (this.#socket.writableLength > WAITING) this.cut(new Trouble("slow"));
  }
  send(message) { this.#write(jsonFrame(message)); }
  sendPicture(header, jpeg) { this.#write(pictureFrame(pictureHeader(header), jpeg)); }

  /** After `welcome`: no early limit any more, and pings begin. */
  open() {
    const { ping, dead } = this.#times;
    let last = Date.now();
    this.#early = Infinity;
    clearInterval(this.#timer);
    this.#timer = setInterval(() => {
      const now = Date.now();
      if (now - this.#heard >= dead) this.cut(new Trouble("unreachable"));
      else if (now - last >= ping) { last = now; this.send({ t: "ping", n: ++this.#number }); }
    }, ping / 10);
  }
  /** Says one last thing and closes. Nothing that comes afterwards is looked at. */
  end(message) {
    if (this.#over) return;
    if (message) this.send(message);
    if (this.#over) return;
    this.#finish(null);
    this.#socket.end();
    setTimeout(() => this.#socket.destroy(), this.#times.farewell).unref();
  }
  /** Closes at once. */
  cut(trouble = null) { if (!this.#over) { this.#finish(trouble); this.#socket.destroy(); } }
  #finish(trouble) {
    this.#over = true;
    clearInterval(this.#timer);
    this.emit("close", trouble);
  }
}
module.exports = { Line };
