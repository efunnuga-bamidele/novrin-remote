// Codes, tokens and the two proofs of pairing.
"use strict";
const { createHash, createHmac, randomBytes, randomInt, timingSafeEqual } = require("node:crypto");

const ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ", LENGTH = 10, LONG = 16; // the long ones are for the meeting point, which could guess a short one
const newCode = (length = LENGTH) => Array.from({ length }, () => ALPHABET[randomInt(ALPHABET.length)]).join("");
const showCode = (code) => code.match(code.length === LONG ? /.{4}/g : /.{5}/g).join("-");
/** What people type; null when it cannot be a code. */
function normaliseCode(typed) {
  if (typeof typed !== "string" || typed.length > 100) return null;
  const code = typed.toUpperCase().replace(/[\s\p{Pd}]/gu, "").replaceAll("O", "0").replace(/[IL]/g, "1");
  return [LENGTH, LONG].includes(code.length) && [...code].every((sign) => ALPHABET.includes(sign)) ? code : null;
}
const hmac = (code, text) => createHmac("sha256", code).update(text, "utf8").digest("hex");
const viewerProof = ({ code, fingerprint, name }) => hmac(code, `novrin-remote-pair-v1|${fingerprint}|${name}`);
const hostProof = ({ code, fingerprint, token }) => hmac(code, `novrin-remote-host-v1|${fingerprint}|${token}`);

const sha256 = (data) => createHash("sha256").update(data).digest("hex");
const newToken = () => randomBytes(32).toString("base64url");
const isToken = (token) => typeof token === "string" && /^[A-Za-z0-9_-]{43}$/.test(token);
/** Two short texts, compared without telling where they differ. */
const same = (a, b) => typeof a === "string" && typeof b === "string" && Buffer.byteLength(a) === Buffer.byteLength(b) && timingSafeEqual(Buffer.from(a), Buffer.from(b));

/** Names of devices and computers: 1 to 60 characters, no control characters and none that turn the text around. */
const isName = (name) => typeof name === "string" && name.length <= 240 && name.trim() !== "" && [...name].length <= 60 && !/[\p{Cc}\u2028\u2029\u202a-\u202e\u2066-\u2069]/u.test(name);
module.exports = { LONG, newCode, showCode, normaliseCode, viewerProof, hostProof, sha256, newToken, isToken, same, isName };
