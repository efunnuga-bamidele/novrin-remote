// The page of the hidden window: takes the stream the main process chose, keeps only its newest picture and makes JPEG parts of what changed.
"use strict";
/* global Tiles, host, MediaStreamTrackProcessor */
const FIRST = 5000, tiles = new Tiles(), paper = new OffscreenCanvas(1, 1), piece = new OffscreenCanvas(1, 1);
const pen = paper.getContext("2d", { alpha: false, willReadFrequently: true }), piecePen = piece.getContext("2d", { alpha: false });
let track = null, newest = null, fresh = false, arrived = () => {};

function shut() {
  track?.stop();
  newest?.close();
  track = newest = null;
  fresh = false;
  tiles.forget();
}
/** Called by the main process as if somebody had pressed a button: without that, the browser refuses. */
async function openScreen() {
  shut();
  const stream = await navigator.mediaDevices.getDisplayMedia({ video: { frameRate: { max: 30 }, cursor: "always" }, audio: false }), mine = stream.getVideoTracks()[0];
  track = mine;
  mine.addEventListener("ended", () => { if (track === mine) { shut(); host.ended(); } });
  const first = new Promise((done, failed) => { arrived = done; setTimeout(() => failed(new DOMException("No picture came", "TimeoutError")), FIRST); });
  pump(mine, new MediaStreamTrackProcessor({ track: mine, maxBufferSize: 1 }).readable.getReader());
  try { await first; } catch (error) { if (track === mine) shut(); throw error; }
  return { width: newest.displayWidth, height: newest.displayHeight };
}
async function pump(mine, reader) {
  for (;;) {
    const { value, done } = await reader.read().catch(() => ({ done: true }));
    if (done) return;
    if (track !== mine) { value.close(); reader.cancel().catch(() => {}); return; }
    newest?.close();
    newest = value;
    fresh = true;
    arrived();
  }
}
async function grab({ maxSide, quality, whole }) {
  if (!newest) throw new DOMException("No picture", "InvalidStateError");
  const from = { width: newest.displayWidth, height: newest.displayHeight }, scale = Math.min(1, maxSide / Math.max(from.width, from.height));
  const [width, height] = [from.width, from.height].map((side) => Math.max(1, Math.round(side * scale)));
  if (!fresh && !whole && paper.width === width && paper.height === height) return null;
  if (paper.width !== width || paper.height !== height) Object.assign(paper, { width, height });
  pen.imageSmoothingQuality = "medium";
  pen.drawImage(newest, 0, 0, width, height);
  fresh = false;
  const found = tiles.compare(new Uint32Array(pen.getImageData(0, 0, width, height).data.buffer), width, height, whole), parts = [];
  for (const { x, y, w, h } of found.parts) {
    Object.assign(piece, { width: w, height: h });
    piecePen.drawImage(paper, x, y, w, h, 0, 0, w, h);
    parts.push({ x, y, w, h, jpeg: await (await piece.convertToBlob({ type: "image/jpeg", quality: quality / 100 })).arrayBuffer() });
  }
  tiles.accept();
  return parts.length ? { width, height, whole: found.whole, parts, from } : null;
}
host.onAsk(async (what, options) => (what === "grab" ? grab(options) : shut()));
