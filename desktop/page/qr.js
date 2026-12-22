// QR codes for pairing links: bytes, level M, versions 1 to 10 (up to 213 bytes). Written for this app; ISO/IEC 18004 is the source of the numbers.
const QUIET = 4;
/** For each version: check bytes per block, then the data bytes of every block. */
const BLOCKS = [[10, 16], [16, 28], [26, 44], [18, 32, 32], [24, 43, 43], [16, 27, 27, 27, 27], [18, 31, 31, 31, 31], [22, 38, 38, 39, 39], [22, 36, 36, 36, 37, 37], [26, 43, 43, 43, 43, 44]];
const MASKS = [(x, y) => (x + y) % 2, (x, y) => y % 2, (x) => x % 3, (x, y) => (x + y) % 3, (x, y) => (Math.floor(x / 3) + Math.floor(y / 2)) % 2,
  (x, y) => ((x * y) % 2) + ((x * y) % 3), (x, y) => (((x * y) % 2) + ((x * y) % 3)) % 2, (x, y) => (((x + y) % 2) + ((x * y) % 3)) % 2];

const EXP = [], LOG = [];
for (let i = 0, value = 1; i < 255; i++) { EXP[i] = value; LOG[value] = i; value = value & 128 ? (value << 1) ^ 0x11d : value << 1; }
const times = (a, b) => (a && b ? EXP[(LOG[a] + LOG[b]) % 255] : 0);

/** The rest of a division by the generator: the check bytes of one block. */
function checkBytes(data, count) {
  let generator = [1];
  for (let i = 0; i < count; i++) generator = [...generator, 0].map((value, at) => value ^ (at ? times(generator[at - 1], EXP[i]) : 0));
  const rest = [...data, ...Array(count).fill(0)];
  for (let i = 0; i < data.length; i++) { const lead = rest[i]; generator.forEach((value, at) => { rest[i + at] ^= times(value, lead); }); }
  return rest.slice(data.length);
}
const total = (blocks) => blocks.reduce((sum, one) => sum + one, 0);
/** `value` with the check bits of `polynomial` behind it. */
function guarded(value, polynomial) {
  const length = polynomial.toString(2).length - 1;
  let rest = value << length;
  while (rest.toString(2).length > length) rest ^= polynomial << (rest.toString(2).length - length - 1);
  return (value << length) | rest;
}

function codewords(bytes) {
  const space = (version) => total(BLOCKS[version - 1].slice(1)) - (version > 9 ? 3 : 2);
  let version = 1;
  while (version <= BLOCKS.length && space(version) < bytes.length) version++;
  if (version > BLOCKS.length) throw new RangeError("Too long for a QR code");
  const [check, ...sizes] = BLOCKS[version - 1], room = total(sizes);
  const bits = [[4, 4], [bytes.length, version > 9 ? 16 : 8], ...[...bytes].map((byte) => [byte, 8])].map(([value, length]) => value.toString(2).padStart(length, "0")).join("");
  const data = `${bits}0000`.match(/.{1,8}/g).slice(0, room).map((part) => parseInt(part.padEnd(8, "0"), 2));
  for (let filler = 0xec; data.length < room; filler ^= 0xec ^ 0x11) data.push(filler);
  const blocks = sizes.map((size, at) => data.slice(total(sizes.slice(0, at)), total(sizes.slice(0, at + 1)))), checks = blocks.map((block) => checkBytes(block, check));
  const across = (all) => Array.from({ length: Math.max(...all.map((one) => one.length)) }, (_, i) => all.map((one) => one[i])).flat().filter((one) => one !== undefined);
  return { version, words: [...across(blocks), ...across(checks)] };
}

/** How hard a pattern is to read: the four rules of the standard. */
function penalty(rows) {
  const size = rows.length, columns = rows.map((_, x) => rows.map((row) => row[x]));
  let sum = 0, dark = 0;
  for (const line of [...rows, ...columns].map((one) => one.join(""))) {
    for (const [run] of line.matchAll(/0{5,}|1{5,}/g)) sum += run.length - 2;
    for (const finder of ["10111010000", "00001011101"]) for (let at = line.indexOf(finder); at >= 0; at = line.indexOf(finder, at + 1)) sum += 40;
  }
  for (let y = 0; y < size; y++) for (let x = 0; x < size; x++) {
    dark += rows[y][x];
    if (y && x && rows[y][x] === rows[y - 1][x] && rows[y][x] === rows[y][x - 1] && rows[y][x] === rows[y - 1][x - 1]) sum += 3;
  }
  return sum + 10 * Math.floor(Math.abs((dark * 20) / (size * size) - 10));
}

/** Rows of 0 and 1 (dark), without the quiet zone. `mask` is chosen as the standard says unless it is given. */
export function qr(text, mask = null) {
  const { version, words } = codewords(new TextEncoder().encode(text)), size = version * 4 + 17;
  const rows = Array.from({ length: size }, () => Array(size).fill(null)), put = (x, y, dark) => { if (y >= 0 && x >= 0 && y < size && x < size) rows[y][x] = Number(dark); };
  for (const [cx, cy] of [[3, 3], [size - 4, 3], [3, size - 4]]) for (let y = -4; y <= 4; y++) for (let x = -4; x <= 4; x++) put(cx + x, cy + y, ![2, 4].includes(Math.max(Math.abs(x), Math.abs(y))));
  for (let i = 8; i < size - 8; i++) { put(i, 6, i % 2 === 0); put(6, i, i % 2 === 0); }
  const centres = version === 1 ? [] : version < 7 ? [6, size - 7] : [6, (size - 1) / 2, size - 7];
  for (const cy of centres) for (const cx of centres) {
    if ([[6, 6], [6, size - 7], [size - 7, 6]].some(([x, y]) => x === cx && y === cy)) continue;
    for (let y = -2; y <= 2; y++) for (let x = -2; x <= 2; x++) put(cx + x, cy + y, Math.max(Math.abs(x), Math.abs(y)) !== 1);
  }
  if (version > 6) for (let i = 0, bits = guarded(version, 0x1f25); i < 18; i++) { const a = Math.floor(i / 3), b = size - 11 + (i % 3); put(a, b, (bits >> i) & 1); put(b, a, (bits >> i) & 1); }
  const format = (which) => {
    const bits = guarded(which, 0x537) ^ 0x5412, bit = (i) => (bits >> i) & 1; // level M is 00
    for (let i = 0; i < 15; i++) {
      put(8, i < 6 ? i : i < 8 ? i + 1 : size - 15 + i, bit(i));
      put(i < 8 ? size - 1 - i : i < 9 ? 7 : 14 - i, 8, bit(i));
    }
    put(8, size - 8, 1);
  };
  format(0);
  const free = [];
  for (let right = size - 1, up = true; right > 0; right -= right === 8 ? 3 : 2, up = !up) for (let i = 0; i < size; i++) for (const x of [right, right - 1]) { const y = up ? size - 1 - i : i; if (rows[y][x] === null) free.push([x, y]); }
  const fill = (which) => { free.forEach(([x, y], i) => { put(x, y, (((words[i >> 3] ?? 0) >> (7 - (i % 8))) & 1) ^ (MASKS[which](x, y) === 0 ? 1 : 0)); }); format(which); };
  const judged = (which) => { fill(which); return penalty(rows); };
  fill(mask ?? MASKS.map((_, which) => [judged(which), which]).sort(([a], [b]) => a - b)[0][1]);
  return rows;
}

/** Dark on white with the quiet zone; on the page one module is 4 pixels wide, so no picture is stretched unevenly. */
export function drawQr(canvas, text, scale = 8) {
  const rows = qr(text), side = rows.length + 2 * QUIET, paint = canvas.getContext("2d");
  canvas.width = canvas.height = side * scale;
  canvas.style.width = canvas.style.height = `${side * 4}px`;
  paint.fillStyle = "#fff"; paint.fillRect(0, 0, canvas.width, canvas.height);
  paint.fillStyle = "#1a0410";
  rows.forEach((row, y) => row.forEach((dark, x) => { if (dark) paint.fillRect((x + QUIET) * scale, (y + QUIET) * scale, scale, scale); }));
}
