// "Connect from anywhere", from one end to the other over 127.0.0.1. anywhere.test.js runs these in Node, in-electron.js in Electron's main process.
// Each gets `t` (only t.after) and the address of a meeting point; those in `alone` start one of their own, because they break it.
"use strict";
const assert = require("node:assert/strict");
const http = require("node:http");
const net = require("node:net");
const tls = require("node:tls");
const { codeSecret, deviceSecret, roomOf } = require("../src/meeting/address");
const { callRoom, WAITS } = require("../src/meeting/join");
const { Waiting } = require("../src/meeting/waiting");
const { openIdentity } = require("../src/host/certificate");
const { FrameReader, hostProof, jsonFrame, newToken, parseJson } = require("../src/protocol");
const { Viewer } = require("../src/viewer");
const { startRelay } = require("./fake-relay");
const { dial, fakeHost, temporary, until, wait } = require("./helpers");
const fs = require("node:fs");
const path = require("node:path");

const safeStorage = { isEncryptionAvailable: () => true, getSelectedStorageBackend: () => "gnome_libsecret", encryptString: (text) => Buffer.from(text), decryptString: (data) => data.toString() };
const CODE = "ABCDEFGHJKMNPQRS", MEETING = "The meeting point does not answer. Is this computer on the internet?";
const ABSENT = "This computer is not at the meeting point now. It may be asleep or off, or “Connect from anywhere” is off there.";
function viewerFor(t, meeting, { times, ...options } = {}) {
  const viewer = new Viewer({ folder: temporary(), safeStorage, name: "My laptop", platform: "win32", interfaces: {}, wake: async () => 0, meeting, times: { limit: 3000, again: 1500, rests: [50], ...times }, ...options });
  t.after(() => viewer.close());
  return viewer;
}
/** What the host says to the meeting point for this device of it. */
const secretOf = (fake, id) => deviceSecret(JSON.parse(fs.readFileSync(path.join(fake.folder, "room.json"), "utf8")).secret, id);
/** One socket at a meeting point: what it heard, and the code of its end. */
function visit(t, url, first) {
  const socket = new WebSocket(url), said = [], over = new Promise((done) => { socket.onclose = ({ code }) => done(code); });
  socket.binaryType = "arraybuffer";
  socket.onmessage = ({ data }) => said.push(data);
  t.after(() => socket.close());
  return { socket, said, over, open: new Promise((done) => { socket.onopen = () => { if (first) socket.send(JSON.stringify(first)); done(); }; }) };
}
/** A host that waits in the room of its code. */
async function away(t, relay, options, forViewer) {
  const meeting = { relay, key: "" }, fake = await fakeHost(t, { meeting, ...options }), { host } = fake;
  host.setAnywhere(true);
  const { code } = host.startPairing();
  await until(() => host.state().anywhere.state === "waiting", "it waits", 10_000);
  return { fake, host, code, meeting, viewer: viewerFor(t, meeting, forViewer) };
}
async function openSession(viewer, id) {
  const session = viewer.connect(id, { view: {}, maxSide: 800 }), pictures = [];
  session.on("picture", (one) => { pictures.push(one); session.drawn(one.id); });
  await until(() => session.state().status === "open", "open", 5000);
  return { session, pictures };
}
const own = async (t) => { const relay = await startRelay(); t.after(() => relay.stop()); return relay; };

const runs = {
  async "paired by the 16 characters alone: pictures, input, ended from either side, and the switch cuts it"(t, relay) {
    const { fake, host, code, viewer } = await away(t, relay), id = await viewer.pair({ address: "", code });
    assert.deepEqual([code.length, viewer.computers()[0].address], [16, "From anywhere"]);
    let { session, pictures } = await openSession(viewer, id);
    await until(() => pictures.length, "a picture");
    session.key("KeyA", true);
    session.key("KeyA", false);
    await until(() => fake.sink.did.length >= 2, "input");
    assert.deepEqual(fake.sink.did.slice(0, 2), ["KeyA down", "KeyA up"]);
    session.end();
    await until(() => !host.state().connected, "ended here");
    ({ session } = await openSession(viewer, id));
    host.disconnect();
    await until(() => session.state().reason === "disconnected", "ended there");
    ({ session } = await openSession(viewer, id));
    host.setAnywhere(false);
    assert.equal(host.state().connected, null);
    await until(() => session.state().status === "ended", "cut", 1000);
    assert.equal(session.state().reason, "disconnected");
    await assert.rejects(viewer.pair({ address: "", code }), { kind: "absent" });
  },
  async "somebody in the middle with another certificate is refused, for a paired computer and while pairing by code"(t, relay) {
    const { host, code, viewer, fake } = await away(t, relay), id = await viewer.pair({ address: "", code }), next = host.startPairing().code;
    await wait(300);
    // It has every room (a meeting point that is not honest), a certificate of its own, and passes on what it hears.
    const { key, cert, fingerprint } = openIdentity(path.join(temporary(), "identity.json")), got = [], waiting = new Waiting();
    let answer = async () => null;
    const server = tls.createServer({ key, cert }, (socket) => {
      const reader = new FrameReader();
      socket.on("error", () => {});
      socket.on("data", async (data) => { for (const { content } of reader.push(data)) { const message = parseJson(content); got.push(message); const said = await answer(message); if (said) socket.write(jsonFrame(said)); } });
    }).listen(0, "127.0.0.1");
    server.on("tlsClientError", () => {});
    t.after(() => { waiting.close(); server.close(); });
    await until(() => server.address(), "a port");
    const rooms = [secretOf(fake, host.state().devices[0].id), codeSecret(next)];
    waiting.wait({ relay, key: "", port: server.address().port }, rooms);
    await until(() => rooms.every((one) => waiting.state(one) === "waiting"), "it waits", 5000);
    await viewer.check(id);
    assert.equal(viewer.computers()[0].state, "other");
    const session = viewer.connect(id);
    await until(() => session.state().status === "ended", "refused", 5000);
    assert.deepEqual([session.state().reason, got], ["certificate", []], "no token went there");
    const line = await dial(t, fake.port);
    answer = async (message) => { line.send(message); await line.closed(); return line.got[0]; };
    await assert.rejects(viewer.pair({ address: "", code: next }), { kind: "wrong_code" });
    assert.equal(host.state().devices.length, 1);
    answer = async () => ({ t: "paired", token: newToken(), host_name: "Desk", system: "windows", mac: [], anywhere: null, proof: hostProof({ code: CODE, fingerprint, token: newToken() }) });
    await assert.rejects(viewer.pair({ address: "", code: next }), { kind: "proof" });
    assert.equal(viewer.computers().length, 1);
  },
  async "a wrong address, a host that is away and one that does not answer: plain words, and soon"(t, relay) {
    const how = { address: "", code: CODE }, took = async (work, about) => { const begun = Date.now(); await assert.rejects(work, about); return Date.now() - begun; };
    assert.ok(await took(viewerFor(t, { relay: "ws://127.0.0.1:9" }).pair(how), { kind: "meeting", message: MEETING }) < 1000);
    const web = http.createServer((_request, answer) => answer.end("a web page")).listen(0, "127.0.0.1"), mute = net.createServer((socket) => { t.after(() => socket.destroy()); }).listen(0, "127.0.0.1");
    t.after(() => { web.close(); mute.close(); });
    await until(() => web.address() && mute.address(), "ports");
    assert.ok(await took(viewerFor(t, { relay: `ws://127.0.0.1:${web.address().port}` }).pair(how), { kind: "meeting" }) < 1000);
    const slow = await took(viewerFor(t, { relay: `ws://127.0.0.1:${mute.address().port}` }, { times: { limit: 600, far: 600 } }).pair(how), { kind: "meeting" });
    assert.ok(slow >= 590 && slow < 1500, `${slow}`);
    assert.ok(await took(viewerFor(t, { relay }).pair(how), { kind: "absent", message: ABSENT }) < 1000);
    const secret = codeSecret(CODE), silent = new WebSocket(`${relay}/v1/wait/${roomOf(secret)}`); // hears the call and does not take it
    t.after(() => silent.close());
    silent.onopen = () => silent.send(JSON.stringify({ t: "wait", secret }));
    await new Promise((done) => { silent.onmessage = done; });
    const late = await took(viewerFor(t, { relay }, { times: { limit: 600, far: 600 } }).pair(how), { kind: "absent" });
    assert.ok(late >= 590 && late < 1500, `${late}`);
    await assert.rejects(viewerFor(t, { relay }).pair({ address: "", code: "ABCDE12345" }), { kind: "short_code" });
    await assert.rejects(viewerFor(t, { relay: null }).pair(how), { kind: "no_meeting" });
  },
  async "a removed device: nobody waits in its room any more and its line ends, while another device stays and connects"(t, relay) {
    const { fake, host, code, viewer } = await away(t, relay);
    await viewer.pair({ address: "", code });
    const gone = host.state().devices[0].id, other = viewerFor(t, { relay, key: "" }), next = host.startPairing().code;
    await until(() => host.state().anywhere.state === "waiting", "it waits");
    const id = await other.pair({ address: "", code: next });
    const stays = host.state().devices.find((one) => one.id !== gone).id, [old, room] = [gone, stays].map((one) => roomOf(secretOf(fake, one))), { session } = await openSession(other, id);
    assert.notEqual(old, room);
    const line = visit(t, `${relay}/v1/call/${old}`);
    await until(() => line.said.includes('{"t":"open"}'), "its line");
    host.removeDevice(gone);
    await until(() => line.said.includes('{"t":"ended"}'), "its line ended", 1000);
    assert.equal(await visit(t, `${relay}/v1/call/${old}`).over, 4001);
    session.key("KeyB", true);
    await until(() => fake.sink.did.includes("KeyB down"), "the other one goes on");
    assert.deepEqual([session.state().status, host.state().anywhere.state], ["open", "waiting"]);
    session.end();
    await until(() => !host.state().connected, "ended");
    (await openSession(other, id)).session.end();
  },
  async "silent ones in a room do not keep its owner out: the oldest makes place"(t, relay) {
    const secret = codeSecret("SQRPNMKJHGFEDCBA"), url = `${relay}/v1/wait/${roomOf(secret)}`, silent = [];
    for (let i = 0; i < 3; i++) { silent.push(visit(t, url)); await silent[i].open; await wait(5); }
    const owner = visit(t, url, { t: "wait", secret });
    assert.equal(await silent[0].over, 4003);
    await until(() => owner.said.includes('{"t":"waiting"}'), "the owner waits");
    assert.deepEqual(silent.slice(1).map((one) => one.socket.readyState), [1, 1]);
  },
};

const alone = {
  async "the WebSocket that is built in: no Origin, the closing codes, and a bufferedAmount that rises and falls"(t) {
    const relay = await own(t), secret = codeSecret(CODE), room = roomOf(secret);
    const call = (way) => { const socket = new WebSocket(`${relay.url}/v1/${way}`), said = [], over = new Promise((done) => { socket.onclose = ({ code }) => done(code); }); socket.binaryType = "arraybuffer"; socket.onmessage = ({ data }) => said.push(data); t.after(() => socket.close()); return { socket, said, over, open: new Promise((done) => { socket.onopen = done; }) }; };
    const waits = async (its) => { const one = call(`wait/${room}`); await one.open; one.socket.send(JSON.stringify({ t: "wait", secret: its })); return one; };
    assert.equal(await call(`call/${room}`).over, 4001);
    assert.equal(await (await waits("wrong")).over, 4002);
    const first = await waits(secret);
    await until(() => first.said.length, "waiting");
    const second = await waits(secret);
    assert.equal(await first.over, 4004);
    await until(() => second.said.length, "waiting");
    const callers = [call(`call/${room}`), call(`call/${room}`), call(`call/${room}`)];
    await until(() => second.said.length === 4, "three calls");
    assert.equal(await call(`call/${room}`).over, 4003);
    const taken = call(`answer/${room}/${JSON.parse(second.said[1]).line}`);
    await until(() => taken.said.length, "joined");
    relay.hold(true);
    for (let i = 0; i < 256; i++) taken.socket.send(Buffer.alloc(65_536));
    await wait(200);
    assert.ok(taken.socket.bufferedAmount > 4 * 1024 * 1024, `${taken.socket.bufferedAmount} waits`);
    relay.hold(false);
    await until(() => taken.socket.bufferedAmount === 0, "all sent", 10_000);
    const joined = await until(() => callers.find((one) => one.said.includes('{"t":"open"}')), "the other side");
    await until(() => joined.said.length === 257, "all of it arrived", 10_000);
    second.socket.send("nonsense");
    assert.equal(await second.over, 4005);
    assert.deepEqual([relay.calls.length > 8, relay.calls.filter((one) => one.origin !== undefined)], [true, []]);
    const page = http.get(`${relay.url.replace("ws", "http")}/v1/call/${room}`, { headers: { Origin: "https://a.example", Upgrade: "websocket", Connection: "Upgrade", "Sec-WebSocket-Key": "AAAAAAAAAAAAAAAAAAAAAA==", "Sec-WebSocket-Version": "13" } });
    assert.equal((await new Promise((done, failed) => { page.on("response", done).on("error", failed); })).statusCode, 403);
  },
  async "a fast sender and a slow meeting point: nothing piles up in the app, and nothing is lost"(t) {
    const relay = await own(t), secret = codeSecret(CODE), waiting = new Waiting(), total = 64 * 1024 * 1024;
    let arrived = 0;
    const sink = net.createServer((line) => { line.on("error", () => {}); line.on("data", (data) => { arrived += data.length; }); }).listen(0, "127.0.0.1");
    t.after(() => { waiting.close(); sink.close(); });
    await until(() => sink.address(), "a port");
    waiting.wait({ relay: relay.url, key: "", port: sink.address().port }, [secret]);
    await until(() => waiting.state(secret) === "waiting", "it waits");
    const { port } = await callRoom({ relay: relay.url, room: roomOf(secret) }, { limit: 3000 }), line = net.connect(port, "127.0.0.1");
    t.after(() => line.destroy());
    line.on("error", () => {});
    await new Promise((done) => line.once("connect", done));
    relay.hold(true);
    let taken = 0;
    const piece = Buffer.alloc(65_536), more = () => { while (taken + line.writableLength < total && line.write(piece, () => { taken += piece.length; })); };
    line.on("drain", more);
    more();
    await wait(700);
    const held = taken;
    assert.ok(held >= WAITS && held < 20 * 1024 * 1024, `${held} of ${total} were taken`); // 1 MB of ours, the rest are the buffers of the system
    await wait(300);
    assert.equal(taken, held, "it stands still");
    relay.hold(false);
    await until(() => arrived >= total, "all of it", 20_000);
  },
  async "the meeting point goes in the middle of a session: both know it, and both come back with it"(t) {
    const relay = await startRelay(), { host, code, viewer } = await away(t, relay.url, {}, { times: { again: 6000 } }), id = await viewer.pair({ address: "", code }), { session } = await openSession(viewer, id);
    await relay.stop();
    await until(() => session.state().status === "again" && !host.state().connected && host.state().anywhere.state === "lost", "both know it", 1000);
    assert.equal(host.state().anywhere.words, MEETING);
    const back = await startRelay({ port: relay.port });
    t.after(() => back.stop());
    await until(() => session.state().status === "open", "it goes on", 5000);
    assert.equal(host.state().anywhere.state, "waiting");
    await back.stop();
    await until(() => session.state().status === "ended", "the end", 8000);
    assert.deepEqual([session.state().reason, session.state().words], ["gone", "The connection broke and did not come back within a minute."]);
    await viewer.check(id);
    assert.deepEqual([viewer.computers()[0].state, viewer.computers()[0].detail], ["away", MEETING]);
  },
};
module.exports = { runs, alone, away, secretOf, viewerFor, openSession, own, safeStorage };
