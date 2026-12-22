// Frames: 1 byte type, 4 bytes length (big endian), content. A wrong type or a too long frame is refused at its header.
"use strict";
const { Trouble } = require("../trouble");

const JSON_TYPE = 1, PICTURE_TYPE = 2, HEAD = 5;
const JSON_LIMIT = 64 * 1024, CLIPBOARD_LIMIT = 1024 * 1024, PICTURE_LIMIT = 16 * 1024 * 1024, EARLY_LIMIT = 4096;
const strange = () => new Trouble("strange");

function frame(type, ...parts) {
  const head = Buffer.alloc(HEAD);
  head[0] = type;
  head.writeUInt32BE(parts.reduce((sum, part) => sum + part.length, 0), 1);
  return Buffer.concat([head, ...parts]);
}
function jsonFrame(message) {
  const content = Buffer.from(JSON.stringify(message), "utf8");
  if (content.length > (message.t === "clipboard" ? CLIPBOARD_LIMIT : JSON_LIMIT)) throw new RangeError("Too long for one message");
  return frame(JSON_TYPE, content);
}
/** `parts`: header and JPEG. */
function pictureFrame(...parts) {
  const whole = frame(PICTURE_TYPE, ...parts);
  if (whole.length - HEAD > PICTURE_LIMIT) throw new RangeError("Too long for one picture");
  return whole;
}

const utf8 = new TextDecoder("utf-8", { fatal: true });
function parseJson(content) {
  let message;
  try { message = JSON.parse(utf8.decode(content)); } catch { throw strange(); }
  if (!message || typeof message !== "object" || typeof message.t !== "string") throw strange();
  if (content.length > JSON_LIMIT && message.t !== "clipboard") throw strange();
  return message;
}

/** Cuts a stream into frames. `pictures`: whether type 2 may come at all (only to a viewer). */
class FrameReader {
  #parts = []; #size = 0; #head = null; #pictures;
  constructor({ pictures = false } = {}) { this.#pictures = pictures; }
  #take(count) {
    const all = this.#parts.length === 1 ? this.#parts[0] : Buffer.concat(this.#parts);
    this.#size -= count;
    this.#parts = this.#size ? [all.subarray(count)] : [];
    return all.subarray(0, count);
  }
  /** The frames that are complete now: { type, content }. Throws at the first wrong header. */
  *push(chunk) {
    if (chunk.length) { this.#parts.push(chunk); this.#size += chunk.length; }
    for (;;) {
      if (!this.#head) {
        if (this.#size < HEAD) return;
        const head = this.#take(HEAD), type = head[0], length = head.readUInt32BE(1);
        const limit = type === JSON_TYPE ? CLIPBOARD_LIMIT : type === PICTURE_TYPE && this.#pictures ? PICTURE_LIMIT : -1;
        if (length > limit) throw strange();
        this.#head = { type, length };
      }
      if (this.#size < this.#head.length) return;
      const { type, length } = this.#head;
      this.#head = null;
      yield { type, content: length ? this.#take(length) : Buffer.alloc(0) };
    }
  }
}
module.exports = { JSON_TYPE, PICTURE_TYPE, HEAD, JSON_LIMIT, CLIPBOARD_LIMIT, PICTURE_LIMIT, EARLY_LIMIT, jsonFrame, pictureFrame, parseJson, FrameReader };
