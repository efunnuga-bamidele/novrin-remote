// The host's own certificate. Node can sign but not write certificates, and Windows has no openssl, so the few bytes of DER are written here.
"use strict";
const { createPrivateKey, generateKeyPairSync, randomBytes, sign, X509Certificate } = require("node:crypto");
const fs = require("node:fs");
const { sha256 } = require("../protocol/proofs");
const { readJson, writeJson } = require("../files");

function der(tag, ...parts) {
  const content = Buffer.concat(parts.map((part) => (Buffer.isBuffer(part) ? part : Buffer.from(part)))), { length } = content;
  const size = length < 128 ? [length] : length < 256 ? [0x81, length] : [0x82, length >> 8, length & 255];
  return Buffer.concat([Buffer.from([tag, ...size]), content]);
}
const sequence = (...parts) => der(0x30, ...parts), oid = (...bytes) => der(0x06, bytes), octets = (...parts) => der(0x04, ...parts);
const ECDSA_SHA256 = sequence(oid(0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02));
const NAME = sequence(der(0x31, sequence(oid(0x55, 0x04, 0x03), der(0x0c, "Novrin Remote"))));
const TRUE = der(0x01, [0xff]);
/** What the certificate says about itself: no authority, only for signing, only for a server. */
const EXTENSIONS = der(0xa3, sequence(
  sequence(oid(0x55, 0x1d, 0x13), TRUE, octets(sequence())),
  sequence(oid(0x55, 0x1d, 0x0f), TRUE, octets(der(0x03, [0x07, 0x80]))),
  sequence(oid(0x55, 0x1d, 0x25), octets(sequence(oid(0x2b, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x01)))),
));
/** GeneralizedTime from 2050 on, UTCTime before, as RFC 5280 wants it. */
const time = (date) => { const text = `${date.toISOString().slice(0, 19).replace(/[-:T]/g, "")}Z`; return date.getUTCFullYear() < 2050 ? der(0x17, text.slice(2)) : der(0x18, text); };

/** { key, cert } as PEM. Viewers look only at the fingerprint; the dates leave room for clocks that are wrong. */
function makeCertificate(now = Date.now()) {
  const { privateKey, publicKey } = generateKeyPairSync("ec", { namedCurve: "prime256v1" });
  const serial = randomBytes(16);
  serial[0] = (serial[0] & 0x7f) | 0x40; // positive, and never with a leading zero
  const content = sequence(
    der(0xa0, der(0x02, [2])), der(0x02, serial), ECDSA_SHA256, NAME,
    sequence(time(new Date(now - 30 * 86_400_000)), time(new Date("2099-12-31T23:59:59Z"))),
    NAME, publicKey.export({ type: "spki", format: "der" }), EXTENSIONS,
  );
  const whole = sequence(content, ECDSA_SHA256, der(0x03, [0], sign("sha256", content, privateKey)));
  return { key: privateKey.export({ type: "pkcs8", format: "pem" }), cert: `-----BEGIN CERTIFICATE-----\n${whole.toString("base64").match(/.{1,64}/g).join("\n")}\n-----END CERTIFICATE-----\n` };
}
const fingerprintOf = (cert) => sha256(new X509Certificate(cert).raw);

/** The certificate of this computer, made once. The file is only for the person who runs the app, like an SSH key. */
function openIdentity(file) {
  let identity = readJson(file);
  try { if (!new X509Certificate(identity.cert).checkPrivateKey(createPrivateKey(identity.key))) throw new Error("The key does not fit"); } catch {
    if (identity) fs.renameSync(file, `${file}.broken`);
    identity = makeCertificate();
    writeJson(file, identity);
  }
  return { ...identity, fingerprint: fingerprintOf(identity.cert) };
}
module.exports = { makeCertificate, fingerprintOf, openIdentity };
