// The calling side: the certificate first, then the first byte.
"use strict";
const tls = require("node:tls");
const { Line } = require("../protocol/line");
const { parseAddress, parseLink } = require("../protocol/links");
const { hostProof, isName, isToken, normaliseCode, same, sha256, viewerProof } = require("../protocol/proofs");
const { normaliseMac } = require("../protocol/wake");
const { Trouble, WORDS } = require("../trouble");

const LIMIT = 10_000, SYSTEMS = ["mac", "windows", "linux", "waker"];
const NO_WAY = ["ENOTFOUND", "EAI_AGAIN", "ENETUNREACH", "ENETDOWN", "EADDRNOTAVAIL"], REFUSED = ["ECONNREFUSED", "ECONNRESET", "EPIPE"];
const kindOf = ({ code = "" }) => (NO_WAY.includes(code) ? "no_way" : REFUSED.includes(code) ? "refused" : code === "EPROTO" || code.startsWith("ERR_SSL") ? "strange" : "unreachable");

/**
 * Connects and compares the certificate. Nothing of ours is sent before that, and nothing at all to another computer.
 * Without `fingerprint` (pairing by address) any certificate is taken; the proofs then tell whether it was the right one.
 */
const reach = ({ host, port, fingerprint = null }, { limit = LIMIT, times, signal } = {}) => new Promise((resolve, reject) => {
  if (signal?.aborted) return reject(new Trouble("stopped"));
  let there = false, settled = false;
  const socket = tls.connect({ host, port, rejectUnauthorized: false, minVersion: "TLSv1.2" }); // no authority knows these certificates; the fingerprint does
  const settle = () => { settled = true; clearTimeout(timer); signal?.removeEventListener("abort", stop); };
  const fail = (kind, cause) => { if (settled) return; settle(); socket.destroy(); reject(new Trouble(kind, undefined, { cause })); };
  const stop = () => fail("stopped"), timer = setTimeout(() => fail(there ? "slow" : "unreachable"), limit);
  signal?.addEventListener("abort", stop);
  socket.once("connect", () => { there = true; });
  socket.on("error", (error) => fail(kindOf(error), error));
  socket.on("close", () => fail(there ? "refused" : "unreachable"));
  socket.once("secureConnect", () => {
    if (settled) return;
    const raw = socket.getPeerCertificate().raw, seen = raw ? sha256(raw) : null;
    if (!seen || (fingerprint !== null && !same(seen, fingerprint))) return fail("certificate");
    settle();
    resolve({ line: new Line(socket, { pictures: true, times }), fingerprint: seen });
  });
});

/** What the other side calls an error, in our words; only what it cannot name comes in its own. */
function troubleFrom({ code, message }) {
  const kind = Object.hasOwn(WORDS, code) ? code : "internal";
  return new Trouble(kind, kind === "internal" && typeof message === "string" && message.length <= 200 && !/\p{Cc}/u.test(message) && message.trim() ? message : undefined);
}
/** Sends one message and waits for its answer, an error, the end of the line or the end of patience. */
const ask = (line, message, answer, { limit = LIMIT, signal } = {}) => new Promise((resolve, reject) => {
  const end = (settle, value) => { clearTimeout(timer); line.off("message", heard); line.off("close", closed); signal?.removeEventListener("abort", stop); settle(value); };
  const heard = (one) => { if (one.t === answer) end(resolve, one); else if (one.t === "error") end(reject, troubleFrom(one)); };
  const closed = (trouble) => end(reject, trouble ?? new Trouble("unreachable")), stop = () => end(reject, new Trouble("stopped"));
  const timer = setTimeout(() => end(reject, new Trouble("slow")), limit);
  if (signal?.aborted) return stop();
  if (line.over) return closed();
  line.on("message", heard);
  line.on("close", closed);
  signal?.addEventListener("abort", stop);
  line.send(message);
});

const macsOf = (list) => [...new Set((Array.isArray(list) ? list : []).map(normaliseMac).filter(Boolean))].slice(0, 8);

/** By `link`, or by `address` and `code`. Gives what is worth keeping, and only after the other side proved that it knows the code. */
async function pair({ link, address, code }, { name, kind, ...options }) {
  if (!isName(name)) throw new Trouble("name");
  const target = link !== undefined ? parseLink(link) : { ...parseAddress(address), code: normaliseCode(code) };
  if (!target.code) throw new Trouble("code");
  const { line, fingerprint } = await reach(target, options);
  try {
    const answer = await ask(line, { t: "pair", v: 1, name, kind, proof: viewerProof({ code: target.code, fingerprint, name }) }, "paired", options);
    if (!isToken(answer.token) || !same(answer.proof, hostProof({ code: target.code, fingerprint, token: answer.token }))) throw new Trouble("proof");
    return {
      host: target.host, port: target.port, fingerprint, token: answer.token, mac: macsOf(answer.mac),
      name: isName(answer.host_name) ? answer.host_name : target.host, system: SYSTEMS.includes(answer.system) ? answer.system : null,
    };
  } finally { line.cut(); }
}
module.exports = { reach, ask, pair, macsOf, troubleFrom };
