// The Windows and Linux viewer against a host: node desktop-viewer.js LINK, or a code of 16 characters with NOVRIN_RELAY=ws://127.0.0.1:PORT:
// then only through that meeting point. Ends with 0 when all went well.
"use strict";
const assert = require("node:assert/strict");
const path = require("node:path");
const desktop = path.join(__dirname, "../desktop");
const { temporary, until } = require(path.join(desktop, "test/helpers"));
const { parseRelay } = require(path.join(desktop, "src/meeting/address"));
const { Viewer } = require(path.join(desktop, "src/viewer"));

const safeStorage = { isEncryptionAvailable: () => true, getSelectedStorageBackend: () => "gnome_libsecret", encryptString: (text) => Buffer.from([...text].reverse().join("")), decryptString: (data) => [...data.toString()].reverse().join("") };
const relay = process.env.NOVRIN_RELAY, given = process.argv[2];
(async () => {
  const viewer = new Viewer({ folder: temporary(), safeStorage, name: "Desk PC", platform: "win32", interfaces: {}, wake: async () => 0, ...(relay && { meeting: parseRelay(relay) }) });
  const id = await viewer.pair(/^novrinremote:/i.test(given) ? { link: given } : { address: "", code: given }), [computer] = viewer.computers(), session = viewer.connect(id, { view: {}, maxSide: 800 }), pictures = [], texts = [];
  console.log(`paired with ${computer.name} (${computer.system}), ${computer.address}`);
  session.on("picture", (one) => { pictures.push(one); session.drawn(one.id); });
  session.on("clipboard", (one) => texts.push(one));
  await until(() => session.state().status === "open", "it is open", relay ? 30_000 : 8000);
  await until(() => pictures.length, "a picture", relay ? 30_000 : 8000);
  const [{ whole, width, height, parts }] = pictures;
  assert.ok(whole && width <= 800 && height > 0 && parts[0].jpeg[0] === 0xff && parts[0].jpeg[1] === 0xd8, "a whole JPEG");
  console.log(`picture ${width} x ${height}`);
  session.move(0.25, 0.75);
  session.button("left", true, { x: 0.25, y: 0.75 }); session.button("left", false, { x: 0.25, y: 0.75 });
  session.scroll(0, -3); session.key("KeyA", true); session.key("KeyA", false); session.text("héllo 👋");
  if (session.state().can.clipboard) {
    session.sendClipboard("from the desktop"); session.getClipboard();
    await until(() => texts.length, "the clipboard", relay ? 30_000 : 8000);
    console.log(`clipboard ${JSON.stringify(texts[0])}`);
  }
  session.key("ShiftLeft", true); // held: the host has to let it go
  await new Promise((done) => setTimeout(done, 300));
  session.end();
  await until(() => session.state().status === "ended", "it is over");
  viewer.close();
  console.log("OK");
  setTimeout(() => process.exit(0), 200);
})().catch((error) => { console.error(error); process.exit(1); });
