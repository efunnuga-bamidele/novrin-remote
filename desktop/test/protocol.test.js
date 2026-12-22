"use strict";
const assert = require("node:assert/strict");
const { execFileSync } = require("node:child_process");
const { X509Certificate } = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const { test } = require("node:test");
const tls = require("node:tls");
const p = require("../src/protocol");
const { makeCertificate, fingerprintOf, openIdentity } = require("../src/host/certificate");
const { temporary } = require("./helpers");
const fixture = JSON.parse(fs.readFileSync(path.join(__dirname, "../../fixtures/protocol.json"), "utf8"));
const strange = { kind: "strange" };
const all = (reader, data) => [...reader.push(data)];

test("codes, proofs and links are those of the shared file", () => {
  const { code, fingerprint, name, token } = fixture;
  assert.equal(p.normaliseCode(fixture.typed_code), code);
  assert.equal(p.normaliseCode(" 7k3qm – x9t2b "), code);
  assert.equal(p.normaliseCode("oOiIl-00000"), "0011100000");
  for (const wrong of ["", "7K3QM-X9T2", "7K3QM-X9T2BB", "7K3QM-X9T2U", null, 7, {}]) assert.equal(p.normaliseCode(wrong), null);
  assert.equal(p.viewerProof({ code, fingerprint, name }), fixture.viewer_proof);
  assert.equal(p.hostProof({ code, fingerprint, token }), fixture.host_proof);
  assert.equal(p.makeLink({ host: "10.66.0.2", port: 8687, fingerprint, code }), fixture.link);
  assert.deepEqual(p.parseLink(fixture.link), { host: "10.66.0.2", port: 8687, fingerprint, code });
  assert.equal(p.parseLink(p.makeLink({ host: "fd00::1", port: 1, fingerprint, code })).host, "fd00::1");
  for (const wrong of [`${fixture.link}&c=${code}`, fixture.link.replace("8687", "0"), fixture.link.replace("novrinremote", "novrinhome"), fixture.link.replace("8dede", "8DEDE"), `${fixture.link}#x`, "", null])
    assert.throws(() => p.parseLink(wrong), { kind: "link" });
  assert.match(p.newCode(), /^[0-9A-HJKMNP-TV-Z]{10}$/);
  assert.equal(p.showCode(code), "7K3QM-X9T2B");
  assert.ok(p.isToken(token) && p.isToken(p.newToken()));
});
test("addresses as people type them", () => {
  assert.deepEqual(p.parseAddress(" my-pc:99 "), { host: "my-pc", port: 99 });
  for (const text of ["10.0.0.1", "fd00::1", "[fd00::1]:99", "a.b:1"]) assert.equal(p.addressOf(p.parseAddress(text)), text);
  for (const wrong of ["", "a b", "a:0", "a:70000", "http://a", "a/b", null]) assert.throws(() => p.parseAddress(wrong), { kind: "address" });
});
test("frames are those of the shared file, in one piece or byte by byte", () => {
  assert.equal(p.jsonFrame({ t: "ping", n: 1 }).toString("hex"), fixture.ping_frame);
  const { hex, jpeg_bytes: bytes, ...head } = fixture.picture_frame, jpeg = Buffer.from("ffd8ffd9", "hex");
  assert.equal(p.pictureFrame(p.pictureHeader(head), jpeg).toString("hex"), hex);
  const both = Buffer.from(fixture.ping_frame + hex, "hex"), reader = new p.FrameReader({ pictures: true });
  for (const found of [all(reader, both), [...both].flatMap((byte) => all(reader, Buffer.from([byte])))]) {
    assert.deepEqual(p.parseJson(found[0].content), { t: "ping", n: 1 });
    assert.deepEqual(p.parsePicture(found[1].content), { ...head, jpeg });
    assert.equal(found[1].content.length - 24, bytes);
  }
});
test("limits and garbage", () => {
  const head = (type, length) => { const data = Buffer.alloc(5); data[0] = type; data.writeUInt32BE(length, 1); return data; };
  for (const [type, length, pictures] of [[0, 1], [3, 1], [2, 30], [1, 1024 * 1024 + 1], [2, 16 * 1024 * 1024 + 1, true]]) assert.throws(() => all(new p.FrameReader({ pictures }), head(type, length)), strange);
  assert.deepEqual(all(new p.FrameReader({ pictures: true }), head(2, 16 * 1024 * 1024)), []);
  const long = (t, size) => Buffer.from(JSON.stringify({ t, text: "x".repeat(size) }));
  assert.throws(() => p.parseJson(long("text", 65536)), strange);
  assert.equal(p.parseJson(long("clipboard", 900_000)).t, "clipboard");
  assert.throws(() => p.jsonFrame({ t: "text", text: "x".repeat(65536) }), RangeError);
  assert.throws(() => p.jsonFrame({ t: "clipboard", text: "x".repeat(1024 * 1024) }), RangeError);
  for (const wrong of ["", "{", "[]", "null", "7", "{}", '{"t":7}']) assert.throws(() => p.parseJson(Buffer.from(wrong)), strange);
  assert.throws(() => p.parseJson(Buffer.from([0x7b, 0x22, 0x74, 0x22, 0x3a, 0x22, 0xff, 0x22, 0x7d])), strange);
  const picture = { number: 1, screen: 0, whole: true, last: true, width: 10, height: 10, x: 0, y: 0, w: 10, h: 10, ms: 0 };
  assert.throws(() => p.parsePicture(p.pictureHeader(picture)), strange);
  for (const change of [{ x: 1 }, { h: 11 }, { w: 0 }]) assert.throws(() => p.parsePicture(Buffer.concat([p.pictureHeader({ ...picture, ...change }), Buffer.from("x")])), strange);
});
test("names", () => {
  for (const good of ["My phone ☎", "a", "👋".repeat(60)]) assert.ok(p.isName(good));
  for (const bad of ["", "  ", "a\nb", "a\u202eb", "x".repeat(61), 7, null]) assert.ok(!p.isName(bad));
});
test("only the home network and the VPN", () => {
  for (const good of ["127.0.0.1", "10.66.0.2", "172.16.0.1", "172.31.255.255", "192.168.1.9", "169.254.1.1", "100.64.0.1", "100.127.9.9", "::1", "fd12::1", "fe80::1%en0", "::ffff:192.168.1.9", "::FFFF:a00:1"]) assert.ok(p.isAllowed(good), good);
  for (const bad of ["8.8.8.8", "172.32.0.1", "172.15.0.1", "192.169.0.1", "100.63.0.1", "100.128.0.1", "0.0.0.0", "::", "2001:db8::1", "::ffff:8.8.8.8", "::ffff:808:808", "fec0::1", "", undefined, "10.0.0.1.example"]) assert.ok(!p.isAllowed(bad), bad);
  assert.equal(p.plain("::ffff:a00:1"), "10.0.0.1");
});
const card = (address, netmask, extra) => ({ address, netmask, family: address.includes(":") ? "IPv6" : "IPv4", mac: "AA:BB:CC:DD:EE:FF", internal: false, ...extra });
const interfaces = {
  lo: [card("127.0.0.1", "255.0.0.0", { internal: true })], eth: [card("fe80::1", "ffff::"), card("fd00::5", "ffff::"), card("192.168.1.20", "255.255.255.0")],
  wide: [card("10.1.2.3", "255.255.252.0", { mac: "00:11:22:33:44:55" })], vpn: [card("10.66.0.2", "255.255.255.255", { mac: "00:00:00:00:00:00" })], tail: [card("100.64.0.9", "255.192.0.0")], out: [card("8.8.4.4", "255.255.255.0")],
};
test("the magic packet goes to the own private networks only", async () => {
  assert.equal(p.magicPacket(fixture.magic_packet.mac).toString("hex"), fixture.magic_packet.hex);
  assert.equal(p.normaliseMac(" AA-BB-CC-DD-EE-FF "), fixture.magic_packet.mac);
  for (const wrong of ["aa:bb:cc:dd:ee", "aa:bb:cc:dd:ee:fg", "ff:ff:ff:ff:ff:ff", "00:00:00:00:00:00", null]) assert.equal(p.normaliseMac(wrong), null);
  const sent = [];
  assert.equal(await p.sendWake(fixture.magic_packet.mac, { interfaces, send: async (packet, to) => { sent.push(`${to.address} ${to.broadcast}:${to.port}`); if (to.address.startsWith("10.")) throw new Error("no"); } }), 1);
  assert.deepEqual(sent.sort(), ["10.1.2.3 10.1.3.255:7", "10.1.2.3 10.1.3.255:9", "192.168.1.20 192.168.1.255:7", "192.168.1.20 192.168.1.255:9"]);
  assert.deepEqual(p.ownAddresses(interfaces), ["192.168.1.20", "10.1.2.3", "10.66.0.2", "100.64.0.9", "fd00::5"]);
  assert.deepEqual(p.ownMacs(interfaces), ["aa:bb:cc:dd:ee:ff", "00:11:22:33:44:55"]);
});

test("the certificate is accepted by node:tls and by openssl", async (t) => {
  const folder = temporary(t), file = path.join(folder, "identity.json"), one = openIdentity(file), pem = path.join(folder, "cert.pem");
  assert.deepEqual(openIdentity(file), one);
  if (process.platform !== "win32") assert.equal(fs.statSync(file).mode & 0o777, 0o600);
  const read = new X509Certificate(one.cert);
  assert.ok(read.verify(read.publicKey) && !read.ca);
  assert.equal(read.publicKey.asymmetricKeyDetails.namedCurve, "prime256v1");
  fs.writeFileSync(pem, one.cert);
  const text = execFileSync("openssl", ["x509", "-in", pem, "-noout", "-text", "-fingerprint", "-sha256", "-checkend", "0"], { encoding: "utf8" });
  assert.equal(/Fingerprint=(.+)/i.exec(text)[1].replaceAll(":", "").toLowerCase(), one.fingerprint);
  assert.match(text, /ecdsa-with-SHA256[\s\S]*prime256v1[\s\S]*TLS Web Server Authentication/);
  execFileSync("openssl", ["verify", "-check_ss_sig", "-CAfile", pem, pem], { stdio: "ignore" });
  const server = tls.createServer(one, (socket) => socket.end("hello")).listen(0, "127.0.0.1");
  t.after(() => server.close());
  await new Promise((done) => server.once("listening", done));
  // Trusting exactly this certificate, Node finds nothing wrong with it.
  const socket = tls.connect({ port: server.address().port, host: "127.0.0.1", ca: one.cert, checkServerIdentity: () => undefined });
  await new Promise((done, failed) => { socket.once("secureConnect", done); socket.once("error", failed); });
  assert.ok(socket.authorized);
  assert.equal(p.sha256(socket.getPeerCertificate().raw), one.fingerprint);
  socket.destroy();
  for (let i = 0; i < 40; i++) fingerprintOf(makeCertificate().cert); // every length of numbers and signatures
  fs.writeFileSync(file, '{"cert":"x","key":"y"}');
  assert.notEqual(openIdentity(file).fingerprint, one.fingerprint);
  assert.ok(fs.existsSync(`${file}.broken`));
});
