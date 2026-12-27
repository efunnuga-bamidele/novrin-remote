"use strict";
const { execFile } = require("node:child_process");
const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const page = (name) => import(path.join(__dirname, "..", "page", name));

test("the fitted picture keeps its shape and fills the space one way", async () => {
  const { shownSize } = await page("geometry.js");
  assert.deepEqual(shownSize({ width: 1920, height: 1080 }, { width: 960, height: 900 }), { width: 960, height: 540 });
  assert.deepEqual(shownSize({ width: 1000, height: 2000 }, { width: 960, height: 500 }), { width: 250, height: 500 });
  assert.deepEqual(shownSize({ width: 0, height: 0 }, { width: 960, height: 500 }), { width: 0, height: 0 });
});
test("real size is one pixel on one pixel, also on a dense screen", async () => {
  const { shownSize } = await page("geometry.js");
  assert.deepEqual(shownSize({ width: 1920, height: 1080 }, { width: 300, height: 300 }, { real: true, ratio: 2 }), { width: 960, height: 540 });
});
test("a point of the page is a place in the fitted picture, and beside it there is none", async () => {
  const { placeIn } = await page("geometry.js"), box = { left: 100, top: 50, width: 800, height: 400 };
  assert.deepEqual(placeIn(box, { x: 300, y: 350 }), { x: 0.25, y: 0.75 });
  assert.deepEqual([placeIn(box, { x: 99, y: 60 }), placeIn(box, { x: 500, y: 451 })], [null, null]);
  assert.deepEqual(placeIn(box, { x: 100, y: 450 }), { x: 0, y: 1 });
  assert.equal(placeIn({ left: 0, top: 0, width: 0, height: 0 }, { x: 0, y: 0 }), null);
});
test("a scrolled picture in real size: the same point is another place", async () => {
  const { placeIn } = await page("geometry.js"), size = { width: 1600, height: 1000 };
  assert.deepEqual(placeIn({ left: 0, top: 100, ...size }, { x: 400, y: 350 }), { x: 0.25, y: 0.25 });
  assert.deepEqual(placeIn({ left: -800, top: -400, ...size }, { x: 400, y: 350 }), { x: 0.75, y: 0.75 });
});
test("a drag that leaves the picture ends at its edge", async () => {
  const { placeIn } = await page("geometry.js");
  assert.deepEqual(placeIn({ left: 100, top: 50, width: 800, height: 400 }, { x: 5000, y: -20 }, true), { x: 1, y: 0 });
});
test("asks for no larger picture than is shown or than that screen has, within what the other side takes", async () => {
  const { sideToAskFor } = await page("geometry.js"), space = { width: 1000, height: 500 };
  assert.equal(sideToAskFor(space, { ratio: 2, screen: { width: 3000, height: 3000 } }), 1000);
  assert.deepEqual([sideToAskFor(space, { ratio: 2, screen: { width: 640, height: 384 } }), sideToAskFor(space, { real: true, screen: { width: 1920, height: 1080 } })], [640, 1920]);
  assert.deepEqual([sideToAskFor(space, { real: true }), sideToAskFor({ width: 10, height: 10 }), sideToAskFor({ width: 9000, height: 10 }, { ratio: 2 })], [7680, 320, 7680]);
});

async function keyboard() {
  const { createKeys } = await page("keys.js"), sent = [];
  const keys = createKeys({ key: (code, down) => sent.push(`${code} ${down ? "down" : "up"}`), text: (text) => sent.push(`text ${text}`), leave: () => sent.push("leave") });
  return { keys, sent };
}
test("keys go by their place, repeats too, and Tab like any other", async () => {
  const { keys, sent } = await keyboard();
  keys.down({ code: "KeyZ", key: "y" }); keys.down({ code: "KeyZ", key: "y", repeat: true }); keys.up({ code: "KeyZ" });
  keys.down({ code: "Tab", key: "Tab" }); keys.up({ code: "Tab" });
  assert.deepEqual(sent, ["KeyZ down", "KeyZ down", "KeyZ up", "Tab down", "Tab up"]);
});
test("a key without a place goes as its letter; a name of a key is no letter", async () => {
  const { keys, sent } = await keyboard();
  keys.down({ code: "", key: "é" }); keys.down({ code: "Unidentified", key: "Process" }); keys.down({ code: "", key: "👍" });
  assert.deepEqual(sent, ["text é", "text 👍"]);
});
test("a key that was down before the picture had the keyboard is not sent", async () => {
  const { keys, sent } = await keyboard();
  keys.down({ code: "Enter", key: "Enter", repeat: true }); keys.up({ code: "Enter" });
  assert.deepEqual(sent, []);
});
test("Ctrl+Alt+Shift leaves the picture, in any order, and what was held is forgotten", async () => {
  for (const order of [["ControlLeft", "AltLeft", "ShiftLeft"], ["ShiftRight", "AltLeft", "ControlRight"]]) {
    const { keys, sent } = await keyboard();
    for (const code of order) keys.down({ code });
    assert.deepEqual(sent, [`${order[0]} down`, `${order[1]} down`, "leave"]);
    for (const code of order) keys.up({ code });
    assert.equal(sent.length, 3, "releaseAll has let them go already");
  }
});
test("AltGr with Shift writes a letter and does not leave", async () => {
  const { keys, sent } = await keyboard();
  for (const code of ["ControlLeft", "AltRight", "ShiftLeft", "KeyE"]) keys.down({ code });
  assert.ok(!sent.includes("leave") && sent.includes("KeyE down"));
});
test("a held key from a button goes around the next key only", async () => {
  const { keys, sent } = await keyboard();
  keys.hold("ControlLeft"); keys.hold("ShiftLeft"); keys.hold("ShiftLeft");
  assert.deepEqual([...keys.waiting], ["ControlLeft"]);
  keys.down({ code: "KeyC" }); keys.up({ code: "KeyC" }); keys.down({ code: "KeyV" });
  assert.deepEqual(sent, ["ControlLeft down", "KeyC down", "KeyC up", "ControlLeft up", "KeyV down"]);
});
test("a button for several keys presses them in order and lets them go backwards", async () => {
  const { keys, sent } = await keyboard();
  keys.hold("MetaLeft"); keys.tap("ArrowLeft"); keys.tap("ControlLeft", "AltLeft", "Delete");
  assert.deepEqual(sent, ["MetaLeft down", "ArrowLeft down", "ArrowLeft up", "MetaLeft up", "ControlLeft down", "AltLeft down", "Delete down", "Delete up", "AltLeft up", "ControlLeft up"]);
});

async function painter(decode = async (jpeg) => jpeg) {
  const { createPainter } = await page("painter.js"), did = [];
  const paint = createPainter({ decode, resize: ({ width }) => did.push(`size ${width}`), draw: (part) => did.push(`draw ${part}`), drawn: (session, id, well) => did.push(`${session}/${id} ${well}`) });
  return { did, add: (session, id, whole, jpegs, width = 10) => paint.add({ session, id, whole, width, height: 5, parts: jpegs.map((jpeg) => ({ x: 0, y: 0, w: 1, h: 1, jpeg })) }) };
}
test("parts are drawn in the order they came, however long each takes, and only then it is said", async () => {
  const { did, add } = await painter((jpeg) => new Promise((done) => setTimeout(done, jpeg === "a" ? 30 : 1, jpeg)));
  add(1, 1, true, ["a", "b"]);
  await add(1, 2, false, ["c"]);
  assert.deepEqual(did, ["size 10", "draw a", "draw b", "1/1 true", "draw c", "1/2 true"]);
});
test("a broken part, or a change to a picture nobody has, is said and the next one still comes", async () => {
  const error = console.error; console.error = () => {};
  try {
    const { did, add } = await painter(async (jpeg) => { if (jpeg === "bad") throw new Error("no picture"); return jpeg; });
    add(1, 1, false, ["early"]); add(1, 2, true, ["bad"]); add(1, 3, true, ["good"]);
    await add(1, 4, false, ["other size"], 20);
    assert.deepEqual(did, ["1/1 false", "1/2 false", "size 10", "draw good", "1/3 true", "1/4 false"]);
  } finally { console.error = error; }
});
test("pictures of a session that is over are not drawn", async () => {
  const { did, add } = await painter();
  add(1, 1, true, ["old"]); add(2, 1, true, ["new"]);
  await add(1, 2, false, ["late"]);
  assert.deepEqual(did, ["size 10", "draw new", "2/1 true"]);
});

test("one notch of the wheel is three lines, and turned up is positive as in the design", async () => {
  const { lines } = await page("geometry.js");
  assert.deepEqual([lines(120), lines(-120), lines(30), lines(0), lines(1e6)], [3, -3, 0.75, 0, 50]);
});
test("only wakers are asked to remember a computer, and only one that can be woken", async () => {
  const { wakersFor } = await page("wakers.js"), nas = { id: "n", system: "waker", canWake: false }, desk = { id: "d", system: "windows", canWake: true }, old = { id: "o", system: "linux", canWake: false };
  assert.deepEqual(["d", "o", "n", "gone"].map((id) => wakersFor(id, [nas, desk, old])), [[nas], [], [], []]);
  assert.deepEqual(wakersFor("d", [desk, old]), []);
});
test("after pairing it asks about a computer, or about all of them for a new waker, and names every waker", async () => {
  const { askAfter } = await page("wakers.js"), names = (about) => about && [about.computers, about.wakers].map((all) => all.map((one) => one.id).join(""));
  const n = { id: "n", system: "waker", canWake: false }, m = { ...n, id: "m" }, d = { id: "d", system: "windows", canWake: true }, e = { ...d, id: "e" }, o = { id: "o", system: "linux", canWake: false };
  assert.deepEqual(names(askAfter("d", [n, d, e, o])), ["d", "n"]);
  assert.deepEqual(names(askAfter("m", [n, m, d, e, o], false)), ["de", "nm"]);
  assert.equal(askAfter("m", [n, m, d], true), null);
  for (const [id, all] of [["n", [n, o]], ["n", [n]], ["d", [d, e]], ["o", [n, o]], ["gone", [n, d]]]) assert.equal(askAfter(id, all), null);
});
test("QR codes: module for module what the encoder of macOS makes, for every version", async () => {
  const { qr } = await page("qr.js"), reference = require("./qr/reference.json"), size = (text) => (qr(text).length - 17) / 4;
  assert.deepEqual(reference.map(({ text }) => size(text)), [1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
  for (const { text, rows } of reference) assert.deepEqual(qr(text).map((row) => BigInt(`0b1${row.join("")}`).toString(16)), rows, text);
  assert.throws(() => qr("x".repeat(214)), RangeError);
});

test("the command for the AppImage has the very rule the package installs", async () => {
  const { RULE } = await page("rule.js"), name = "60-novrin-remote.rules";
  const lines = fs.readFileSync(path.join(__dirname, "../linux", name), "utf8").split("\n").filter((line) => line.trim() && !line.startsWith("#"));
  assert.ok(lines.length && lines.every((line) => RULE.includes(`'${line}'`)) && RULE.includes(`/etc/udev/rules.d/${name}`));
});

test("the page: the switch, a meeting point, a code of 16 characters, and that code alone in the add form", (t, done) => {
  execFile(process.execPath, [path.join(__dirname, "../scripts/hidden.js"), "../test/page-anywhere.js"], { timeout: 90_000 }, (error, out, wrong) => done(error && new Error(`${out}\n${wrong}`)));
});
