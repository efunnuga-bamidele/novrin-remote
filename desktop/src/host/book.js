// What the host remembers: whether it is on, its devices (only the SHA-256 of their tokens), network cards to wake, and the last 200 connections.
"use strict";
const { randomUUID } = require("node:crypto");
const path = require("node:path");
const { readJson, writeJson } = require("../files");
const { isToken, newToken, same, sha256 } = require("../protocol/proofs");
const { Trouble } = require("../trouble");

const RIGHTS = ["see", "control", "clipboard"], NEW = ["see", "control"], CONNECTIONS = 200, CARDS = 32;
const list = (value) => (Array.isArray(value) ? value : []);

function openBook(folder, { now = Date.now } = {}) {
  const files = { host: path.join(folder, "host.json"), past: path.join(folder, "connections.json") };
  const saved = readJson(files.host) ?? {}, past = list(readJson(files.past)?.connections);
  const data = { version: 1, on: saved.on === true, devices: list(saved.devices).filter((one) => typeof one?.id === "string" && typeof one.hash === "string"), cards: list(saved.cards) };
  const save = () => writeJson(files.host, data), savePast = () => writeJson(files.past, { version: 1, connections: past });
  const find = (id) => data.devices.find((one) => one.id === id) ?? null;
  const known = (id) => { const one = find(id); if (!one) throw new Trouble("internal"); return one; };
  return {
    get on() { return data.on; },
    set on(on) { data.on = on === true; save(); },
    devices: () => data.devices.map(({ hash, ...one }) => ({ ...one, rights: [...one.rights] })),
    device: find,
    /** A new device; its token is given once and not kept. */
    add({ name, kind }) {
      const token = newToken(), one = { id: randomUUID(), name, kind, rights: [...NEW], hash: sha256(token), paired: now(), seen: null };
      data.devices.push(one);
      save();
      return { id: one.id, token };
    },
    byToken(token) {
      if (!isToken(token)) return null;
      const hash = sha256(token);
      return data.devices.filter((one) => same(one.hash, hash))[0] ?? null;
    },
    setRights(id, rights) { const one = known(id); one.rights = RIGHTS.filter((right) => list(rights).includes(right)); save(); return one.rights; },
    remove(id) { known(id); data.devices = data.devices.filter((one) => one.id !== id); save(); },
    cards: () => data.cards.map((one) => ({ ...one })),
    remember(name, mac) {
      const old = data.cards.find((one) => one.mac === mac);
      if (!old && data.cards.length >= CARDS) throw new Trouble("internal", `This computer already remembers ${CARDS} computers.`);
      if (old) old.name = name; else data.cards.push({ name, mac });
      save();
    },
    forgetCard(mac) { data.cards = data.cards.filter((one) => one.mac !== mac); save(); },
    past: () => past.map((one) => ({ ...one })).reverse(),
    /** Who, for what, when, how long. Called at the beginning, so that a crash does not hide anybody; gives the function for the end. */
    connected({ id, name, kind }, what) {
      const one = { device_id: id, name, kind, for: what, from: now(), seconds: null };
      past.push(one);
      past.splice(0, past.length - CONNECTIONS);
      savePast();
      const device = find(id);
      if (device) { device.seen = one.from; save(); }
      return () => { if (one.seconds === null) { one.seconds = Math.max(0, Math.round((now() - one.from) / 1000)); savePast(); } };
    },
  };
}
module.exports = { openBook, RIGHTS };
