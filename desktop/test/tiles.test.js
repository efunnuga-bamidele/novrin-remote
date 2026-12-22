"use strict";
const assert = require("node:assert/strict");
const { test } = require("node:test");
const { Tiles } = require("../src/system/tiles");

const W = 300, H = 200; // 5 x 4 tiles, the last ones narrower
const picture = (...dots) => { const all = new Uint32Array(W * H); for (const [x, y] of dots) all[y * W + x] = 7; return all; };
function begun() { const tiles = new Tiles(); assert.deepEqual(tiles.compare(picture(), W, H), { whole: true, parts: [{ x: 0, y: 0, w: W, h: H }] }); tiles.accept(); return tiles; }
const box = (x, y, w, h) => ({ x, y, w, h });

test("tiles: nothing changed, one pixel in each corner of a tile, and the edges", () => {
  const tiles = begun();
  assert.deepEqual(tiles.compare(picture(), W, H), { whole: false, parts: [] });
  for (const dot of [[64, 64], [127, 64], [64, 127], [127, 127]]) assert.deepEqual(tiles.compare(picture(dot), W, H), { whole: false, parts: [box(64, 64, 64, 64)] });
  assert.deepEqual(tiles.compare(picture([299, 199]), W, H).parts, [box(256, 192, 44, 8)]);
  assert.deepEqual(tiles.compare(picture([0, 0], [70, 0], [0, 70], [70, 70], [299, 0]), W, H).parts, [box(0, 0, 128, 128), box(256, 0, 44, 64)]);
});
test("tiles: a picture that was dropped loses no change", () => {
  const tiles = begun();
  tiles.compare(picture([0, 0]), W, H); // not accepted
  assert.deepEqual(tiles.compare(picture([0, 0], [299, 199]), W, H).parts, [box(0, 0, 64, 64), box(256, 192, 44, 8)]);
  tiles.accept();
  assert.deepEqual(tiles.compare(picture([0, 0], [299, 199]), W, H).parts, []);
});
test("tiles: whole when asked, after another size, after forget() and when most of it changed; many parts become one", () => {
  const tiles = begun(), whole = (...what) => tiles.compare(...what).whole;
  assert.deepEqual([whole(picture(), W, H, true), whole(picture(), H, W), whole(picture().fill(1), W, H)], [true, true, true]);
  tiles.forget();
  assert.ok(whole(picture(), W, H));
  const large = new Tiles(), side = 64 * 20, now = new Uint32Array(side * side);
  large.compare(new Uint32Array(side * side), side, side); large.accept();
  for (let y = 1; y < 11; y++) for (let x = 1 + (y % 2); x < 12; x += 2) now[y * 64 * side + x * 64] = 1;
  assert.deepEqual(large.compare(now, side, side), { whole: false, parts: [box(64, 64, 704, 640)] });
});
