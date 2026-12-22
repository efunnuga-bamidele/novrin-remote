// Finds what changed between two pictures, in tiles of 64 pixels. Runs in the hidden window and in the tests.
"use strict";
const TILE = 64, MANY = 24, MOST = 0.6;

/** Compares with the last picture that was accepted, not with the last one that was looked at: a picture that never went out loses no change. */
class Tiles {
  #before = null; #width = 0; #height = 0; #now = null;
  /** `pixels`: Uint32Array of width * height. Gives { whole, parts: [{ x, y, w, h }] }; no parts: nothing changed. */
  compare(pixels, width, height, whole = false) {
    this.#now = { pixels, width, height };
    const all = { whole: true, parts: [{ x: 0, y: 0, w: width, h: height }] };
    if (whole || !this.#before || width !== this.#width || height !== this.#height) return all;
    const parts = join(changed(this.#before, pixels, width, height), width, height), area = parts.reduce((sum, { w, h }) => sum + w * h, 0);
    return area > MOST * width * height ? all : { whole: false, parts };
  }
  /** The picture that was compared last is on its way. */
  accept() { if (this.#now) { this.#before = this.#now.pixels; this.#width = this.#now.width; this.#height = this.#now.height; } this.#now = null; }
  forget() { this.#before = this.#now = null; }
}
function same(before, now, width, x, y, w, h) {
  for (let row = y; row < y + h; row++) for (let at = row * width + x, end = at + w; at < end; at++) if (before[at] !== now[at]) return false;
  return true;
}
/** Per row of tiles the runs of changed ones: [[from, to], ...], in tiles, `to` not included. */
function changed(before, now, width, height) {
  const rows = [];
  for (let y = 0; y < height; y += TILE) {
    const runs = [];
    for (let x = 0; x < width; x += TILE) {
      if (same(before, now, width, x, y, Math.min(TILE, width - x), Math.min(TILE, height - y))) continue;
      const at = x / TILE;
      if (runs.at(-1)?.[1] === at) runs.at(-1)[1] += 1; else runs.push([at, at + 1]);
    }
    rows.push(runs);
  }
  return rows;
}
/** Equal runs below each other become one part; too many parts become one around all of them. */
function join(rows, width, height) {
  let boxes = [], open = [];
  rows.forEach((runs, y) => {
    open = runs.map(([from, to]) => {
      const above = open.find((one) => one.from === from && one.to === to);
      if (above) { above.end = y + 1; return above; }
      const box = { from, to, y, end: y + 1 };
      boxes.push(box);
      return box;
    });
  });
  const least = (name) => Math.min(...boxes.map((one) => one[name])), most = (name) => Math.max(...boxes.map((one) => one[name]));
  if (boxes.length > MANY) boxes = [{ from: least("from"), to: most("to"), y: least("y"), end: most("end") }];
  return boxes.map(({ from, to, y, end }) => ({ x: from * TILE, y: y * TILE, w: Math.min(to * TILE, width) - from * TILE, h: Math.min(end * TILE, height) - y * TILE }));
}
if (typeof module !== "undefined") module.exports = { Tiles, TILE };
