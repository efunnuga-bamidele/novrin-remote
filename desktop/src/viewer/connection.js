// The calling side: the certificate first, then the first byte.
"use strict";
const tls = require("node:tls");
const { anywhereOf, codeSecret, roomOf } = require("../meeting/address");
const { callRoom, LOCAL } = require("../meeting/join");
const { Line } = require("../protocol/line");
const { parseAddress, parseLink } = require("../protocol/links");
const { LONG, hostProof, isName, isToken, normaliseCode, same, sha256, viewerProof } = require("../protocol/proofs");
const { normaliseMac } = require("../protocol/wake");
const { Trouble, WORDS } = require("../trouble");

const LIMIT = 10_000, FAR = 25_000, OPEN = 20_000, HEAD = 1500, SYSTEMS = ["mac", "windows", "linux", "waker"];
const NO_WAY = ["ENOTFOUND", "EAI_AGAIN", "ENETUNREACH", "ENETDOWN", "EADDRNOTAVAIL"], REFUSED = ["ECONNREFUSED", "ECONNRESET", "EPIPE"];
const kindOf = ({ code = "" }) => (NO_WAY.includes(code) ? "no_way" : REFUSED.includes(code) ? "refused" : code === "EPROTO" || code.startsWith("ERR_SSL") ? "strange" : "unreachable");

/**
 * Connects and compares the certificate. Nothing of ours is sent before that, and nothing at all to another computer.
 * Without `fingerprint` (pairing by address) any certificate is taken; the proofs then tell whether it was the right one.
 */
const dial = ({ host, port, fingerprint = null }, { limit = LIMIT, times, signal } = {}) => new Promise((resolve, reject) => {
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

/** Through the meeting point: the same certificate, looked at in the same way. It has more time (`far`), as lines from far away can be slow. */
async function dialFar({ anywhere, fingerprint }, { limit: _, far: limit = FAR, ...options }) {
  const end = Date.now() + limit, way = await callRoom(anywhere, { limit: Math.min(limit, OPEN), signal: options.signal });
  try { return await dial({ host: LOCAL, port: way.port, fingerprint }, { ...options, limit: Math.max(1, end - Date.now()) }); } catch (error) { way.close(); throw error; }
}
/** Why it did not work, when neither way did. In a strange network another computer may have the address of this one: that says nothing about it. */
function worst(home, far) {
  if (!home || far.kind === "certificate" || ["certificate", "strange"].includes(home.kind)) return far;
  return far.kind === "meeting" && ["unreachable", "no_way", "slow"].includes(home.kind) ? far : home;
}
/**
 * The way to a computer: its address at home, and the meeting point as well (`anywhere`) when that has not worked after a moment.
 * The first line with the right certificate wins, and the other one ends. `visit()`: whether the meeting point may be asked now; when not, it counts as nobody there.
 */
async function reach(target, { signal, head = HEAD, visit = () => true, ...options } = {}) {
  if (!target.anywhere) { if (target.host === null) throw new Trouble("no_address"); return dial(target, { signal, ...options }); }
  if (signal?.aborted) throw new Trouble("stopped");
  const race = new AbortController(), stop = () => race.abort(), all = { ...options, signal: race.signal };
  let timer = null, won = null;
  signal?.addEventListener("abort", stop);
  const home = target.host === null ? null : dial(target, all);
  const moment = home && new Promise((done) => { timer = setTimeout(done, head); home.catch(done); });
  const ways = [home, Promise.resolve(moment).then(() => { if (!race.signal.aborted && !visit()) throw new Trouble("absent"); return dialFar(target, all); })].filter(Boolean);
  for (const way of ways) way.then((one) => { won ??= one; if (one !== won) one.line.cut(); }, () => {});
  try { return await Promise.any(ways); } catch ({ errors }) {
    if (signal?.aborted) throw new Trouble("stopped");
    throw worst(home && errors[0], errors.at(-1));
  } finally { clearTimeout(timer); race.abort(); signal?.removeEventListener("abort", stop); }
}

/** For what comes back by itself: true at most once in `every` milliseconds, so that the meeting point is not asked all the time. */
function seldom(every, now = Date.now) {
  let last = null;
  return () => { const at = now(); if (last !== null && Math.abs(at - last) < every) return false; last = at; return true; };
}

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

/** Where to pair. Without an address the code itself names the room; one of 10 characters never goes there. */
function whereTo({ link, address, code }, relay) {
  if (link !== undefined) return parseLink(link);
  const typed = normaliseCode(code);
  if (address.trim() !== "") return { ...parseAddress(address), code: typed };
  if (!typed) throw new Trouble("code");
  if (typed.length !== LONG) throw new Trouble("short_code");
  if (!relay) throw new Trouble("no_meeting");
  return { host: null, port: null, code: typed, anywhere: { relay, room: roomOf(codeSecret(typed)) } };
}
/** By `link`, by `address` and `code`, or by `code` alone through the meeting point `relay`. Gives what is worth keeping, and only after the other side proved that it knows the code. */
async function pair(how, { name, kind, relay = null, ...options }) {
  if (!isName(name)) throw new Trouble("name");
  const target = whereTo(how, relay);
  if (!target.code) throw new Trouble("code");
  const { line, fingerprint } = await reach(target, options);
  try {
    const answer = await ask(line, { t: "pair", v: 1, name, kind, proof: viewerProof({ code: target.code, fingerprint, name }) }, "paired", options);
    if (!isToken(answer.token) || !same(answer.proof, hostProof({ code: target.code, fingerprint, token: answer.token }))) throw new Trouble("proof");
    return {
      host: target.host, port: target.port, fingerprint, token: answer.token, mac: macsOf(answer.mac), anywhere: anywhereOf(answer.anywhere),
      name: isName(answer.host_name) ? answer.host_name : target.host ?? "Computer", system: SYSTEMS.includes(answer.system) ? answer.system : null,
    };
  } finally { line.cut(); }
}
module.exports = { FAR, reach, seldom, ask, pair, macsOf, troubleFrom };
