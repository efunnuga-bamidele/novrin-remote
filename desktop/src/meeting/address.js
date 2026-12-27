// The meeting point: where it is, and which rooms of it belong to a computer or to a code.
"use strict";
const { createHmac } = require("node:crypto");
const path = require("node:path");
const { readJson, writeJson } = require("../files");
const { isToken, newToken, sha256 } = require("../protocol/proofs");
const { Trouble } = require("../trouble");

/** The meeting point built into the app; empty: none, so its owner types one. */
const BUILT_IN = "";
const MOST = 200, ROOM = /^[0-9a-f]{64}$/;

/** The address as it is used, without a slash at its end, or null. Unencrypted only on this computer itself, for tests. */
function relayOf(text) {
  if (typeof text !== "string" || text.length > MOST || !/^wss?:\/\/[^\s?#@\\]+$/i.test(text) || !URL.canParse(text)) return null;
  const { protocol, hostname, username, password, host, pathname } = new URL(text);
  if (username || password || !hostname || (protocol === "ws:" && hostname !== "127.0.0.1")) return null;
  return `${protocol}//${host}${pathname.replace(/\/+$/, "")}`;
}
/** What people type: wss://name, name, and #key behind it when it wants one. */
function parseRelay(typed) {
  const [, address, key = ""] = /^([^#]*)(?:#(.*))?$/.exec(typeof typed === "string" ? typed.trim() : "") ?? [];
  const relay = address && relayOf(address.includes("://") ? address : `wss://${address}`);
  if (!relay || key.length > MOST || /\p{Cc}/u.test(key)) throw new Trouble("relay");
  return { relay, key };
}
/** `anywhere` as the other side tells it: { relay, room }, null while it is off there, undefined when it says nothing that can be used. */
function anywhereOf(told) {
  if (told === null) return null;
  const relay = relayOf(told?.relay);
  return relay && typeof told.room === "string" && ROOM.test(told.room) ? { relay, room: told.room } : undefined;
}

const roomOf = (secret) => sha256(secret);
/** The secret of the room that is there only while a code is shown. */
const codeSecret = (code) => createHmac("sha256", code).update("novrin-remote-meet-v1").digest("base64url");
/** The secret of the room of one paired device, made of the one of this computer. */
const deviceSecret = (secret, id) => createHmac("sha256", secret).update(`novrin-remote-device-v1|${id}`).digest("base64url");
/** The secret of this computer, made once. Only its owner can read the file, like the one of the certificate. */
function openSecret(file) {
  const kept = readJson(file)?.secret;
  if (isToken(kept)) return kept;
  const secret = newToken();
  writeJson(file, { secret });
  return secret;
}

/** The setting that both roles of the app share. The key is told to nobody but the meeting point. */
function openMeeting(folder, builtIn = BUILT_IN) {
  const file = path.join(folder, "meeting.json"), first = builtIn ? parseRelay(builtIn) : { relay: null, key: "" };
  let now = null;
  try { const saved = readJson(file), relay = relayOf(saved?.relay); if (relay) now = { relay, key: typeof saved.key === "string" ? saved.key : "" }; } catch { /* the built-in one until it can be read */ }
  return {
    get relay() { return (now ?? first).relay; },
    get key() { return (now ?? first).key; },
    /** For the page. */
    state() { return { relay: this.relay, key: this.key !== "", builtIn: builtIn !== "" && !now }; },
    /** Nothing typed: the built-in one again. */
    set(typed) {
      const next = typed.trim() === "" && builtIn ? null : parseRelay(typed);
      writeJson(file, next ?? {});
      now = next;
    },
  };
}
module.exports = { BUILT_IN, relayOf, parseRelay, anywhereOf, roomOf, codeSecret, deviceSecret, openSecret, openMeeting };
