// The 24 bytes in front of every JPEG.
"use strict";
const { Trouble } = require("../trouble");
const SIZE = 24, WHOLE = 1, LAST = 2;

function pictureHeader({ number, screen, whole, last, width, height, x, y, w, h, ms }) {
  const head = Buffer.alloc(SIZE);
  head.writeUInt32BE(number >>> 0, 0);
  head[4] = screen;
  head[5] = (whole ? WHOLE : 0) | (last ? LAST : 0);
  [width, height, x, y, w, h].forEach((value, i) => head.writeUInt16BE(value, 8 + 2 * i));
  head.writeUInt32BE(ms >>> 0, 20);
  return head;
}
function parsePicture(content) {
  if (content.length <= SIZE) throw new Trouble("strange");
  const [width, height, x, y, w, h] = [8, 10, 12, 14, 16, 18].map((at) => content.readUInt16BE(at));
  if (!w || !h || x + w > width || y + h > height) throw new Trouble("strange");
  return { number: content.readUInt32BE(0), screen: content[4], whole: (content[5] & WHOLE) !== 0, last: (content[5] & LAST) !== 0, width, height, x, y, w, h, ms: content.readUInt32BE(20), jpeg: content.subarray(SIZE) };
}
module.exports = { pictureHeader, parsePicture };
