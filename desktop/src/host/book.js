// What the host remembers: whether it is on, its devices (only the SHA-256 of their tokens), network cards to wake, and the last 200 connections.
"use strict";
const { randomUUID } = require("node:crypto");
const path = require("node:path");
const { readJson, writeJson } = require("../files");
const { isToken, newToken, same, sha256 } = require("../protocol/proofs");
const { Trouble } = require("../trouble");

const RIGHTS = ["see", "control", "clipboard"], NEW = ["see", "control"], CONNECTIONS = 200, CARDS = 32;
const UNSAVED = {
  host: "This could not be saved, so it holds only until the app starts again. Is the disk full, or its folder locked? The app tries again with the next change.",
  past: "The list of connections could not be saved, so the new ones are in it only until the app starts again. Is the disk full, or its folder locked?",
};
const list = (value) => (Array.isArray(value) ? value : []);

const allowed = (rights) => RIGHTS.filter((right) => list(rights).includes(right));

/** Every change holds at once, whether it can be saved or not. `trouble(error)` hears what could not be saved; it is tried again with the next save. */
function openBook(folder, { now = Date.now, trouble = () => {} } = {}) {
  const files = { host: path.join(folder, "host.json"), past: path.join(folder, "connections.json") };
  const saved = readJson(files.host) ?? {}, past = list(readJson(files.past)?.connections);
  const data = { version: 1, on: saved.on === true, anywhere: saved.anywhere === true, devices: list(saved.devices).filter((one) => typeof one?.id === "string" && typeof one.hash === "string"), cards: list(saved.cards) };
  const contents = { host: () => data, past: () => ({ version: 1, connections: past }) }, unsaved = new Set(), open = new Set();
  /** `again`: tell it even when the last time failed too. */
  function write(name, again) {
    const told = unsaved.has(name);
    unsaved.add(name);
    for (const one of [...unsaved]) {
      try { writeJson(files[one], contents[one]()); unsaved.delete(one); } catch (cause) { if (one === name && (again || !told)) trouble(new Trouble("unsaved", UNSAVED[one], { cause })); }
    }
  }
  const save = () => write("host", true), savePast = () => write("past", false);
  const find = (id) => data.devices.find((one) => one.id === id) ?? null;
  const known = (id) => { const one = find(id); if (!one) throw new Trouble("internal"); return one; };
  return {
    get on() { return data.on; },
    set on(on) { data.on = on === true; save(); },
    /** Whether paired devices may come through the meeting point. */
    get anywhere() { return data.anywhere; },
    set anywhere(on) { data.anywhere = on === true; save(); },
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
    setRights(id, rights) { const one = known(id); one.rights = allowed(rights); save(); },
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
    /** Who, for what, when, how long. Called at the beginning, so that a crash does not hide anybody; gives the function for the end.
     *  Lines that only wake are many and short: a new one takes the place of the ended ones of its device and counts them in `times`, so they push nobody out. */
    connected({ id, name, kind }, what) {
      const one = { device_id: id, name, kind, for: what, from: now(), seconds: null };
      if (what === "wake") {
        const before = past.filter((old) => old.for === what && old.device_id === id && !open.has(old));
        one.times = before.reduce((sum, old) => sum + (old.times ?? 1), 1);
        for (const old of before) past.splice(past.indexOf(old), 1);
      }
      open.add(one);
      past.push(one);
      past.splice(0, past.length - CONNECTIONS);
      savePast();
      const device = find(id);
      if (device) { device.seen = one.from; write("host", false); }
      return () => { if (open.delete(one)) { one.seconds = Math.max(0, Math.round((now() - one.from) / 1000)); savePast(); } };
    },
  };
}
module.exports = { openBook, allowed, RIGHTS };
