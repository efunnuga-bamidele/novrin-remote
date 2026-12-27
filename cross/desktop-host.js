// With NOVRIN_RELAY=ws://127.0.0.1:PORT it waits at that meeting point too and also prints the code alone.
// The Windows and Linux host on 127.0.0.1 with nothing real behind it. Prints a pairing link for the next device, and everything it was asked to do. Ends with its input.
"use strict";
const { EventEmitter } = require("node:events");
const fs = require("node:fs");
const path = require("node:path");
const desktop = path.join(__dirname, "../desktop");
const { fakeHost, temporary, until, wait } = require(path.join(desktop, "test/helpers"));
const { makeLink } = require(path.join(desktop, "src/protocol"));

const jpeg = fs.readFileSync(path.join(__dirname, "blue-800x400.jpg")), say = (...what) => console.log(...what);
const source = Object.assign(new EventEmitter(), {
  screens: () => [{ id: "1", name: "Main", width: 1600, height: 800, main: true, bounds: { x: 0, y: 0, width: 1600, height: 800 } }],
  grab: async ({ whole }) => (whole ? { width: 800, height: 400, whole: true, parts: [{ x: 0, y: 0, w: 800, h: 400, jpeg }] } : null), stop() {},
});
const { parseRelay } = require(path.join(desktop, "src/meeting/address"));
const relay = process.env.NOVRIN_RELAY;
(async () => {
  const fake = await fakeHost({ after() {} }, { source, folder: temporary(), ...(relay && { meeting: parseRelay(relay) }) }), { host, sink } = fake;
  sink.did.push = (...what) => { say("did", ...what); return 0; };
  if (relay) host.setAnywhere(true);
  const next = async () => {
    const { code } = host.startPairing();
    say("link", makeLink({ host: "127.0.0.1", port: fake.port, fingerprint: fake.fingerprint, code }));
    if (!relay) return;
    await until(() => host.state().anywhere.state === "waiting", "it waits at the meeting point", 40_000);
    await wait(300); // the room of the code too
    say("code", code);
  };
  host.on("paired", ({ id, name, kind }) => { say("paired", kind, name); host.setRights(id, ["see", "control", "clipboard"]); setImmediate(next); });
  fake.board.write = (text) => { say("clipboard", text); fake.board.text = `${text} back`; };
  next();
  process.stdin.resume().on("end", async () => { await host.close(); process.exit(0); });
})();
