// How good, how large and how often: from the time between sending a picture and `seen`.
// A slow line costs quality first (to 35), then size (to a half), then rate (to 4 a second). It comes back in the other order, slowly.
"use strict";
const SCALES = [1, 0.85, 0.7, 0.5];
const SLOW = 300, FAST = 120, PATIENCE = 3000;
const between = (value, low, high) => Math.min(high, Math.max(low, value));

class Pace {
  #asked; #scale = 0; #changed = -Infinity; #good = null;
  constructor() { this.ask({}); }
  get scale() { return SCALES[this.#scale]; }
  /** What the viewer wants at best; it is tried first. */
  ask({ quality, fps }) {
    const number = (value, low, high, other) => (typeof value === "number" ? Math.round(between(value, low, high)) : other);
    this.#asked = { quality: number(quality, 20, 95, 60), fps: number(fps, 1, 30, 15) };
    this.quality = this.#asked.quality;
    this.fps = this.#asked.fps;
    this.#scale = 0;
    this.#good = null;
  }
  /** One picture was sent at `sent` and seen at `now`, both in ms. Pictures from before the last change say nothing about it. */
  seen(sent, now) {
    if (sent < this.#changed) return;
    const took = now - sent, { quality, fps } = this.#asked;
    if (took > SLOW) {
      this.#good = null;
      if (this.quality > Math.min(35, quality)) this.quality = Math.max(35, this.quality - 10);
      else if (this.#scale < SCALES.length - 1) this.#scale += 1;
      else this.fps = Math.max(Math.min(4, fps), Math.round(this.fps / 2));
      this.#changed = now;
    } else if (took < FAST) {
      this.#good ??= now;
      if (now - this.#good < PATIENCE) return;
      this.#good = now;
      if (this.fps < fps) this.fps = Math.min(fps, this.fps + 3);
      else if (this.#scale > 0) this.#scale -= 1;
      else if (this.quality < quality) this.quality = Math.min(quality, this.quality + 5);
      else return;
      this.#changed = now;
    } else this.#good = null;
  }
}
module.exports = { Pace, between };
