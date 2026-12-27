// The computers this device is paired with. Tokens are written down only as safeStorage encrypts them, or not at all.
"use strict";
const { randomUUID } = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");
const { readJson, writeJson } = require("../files");
const { anywhereOf } = require("../meeting/address");
const { isFingerprint } = require("../protocol/links");
const { isName, isToken } = require("../protocol/proofs");
const { Trouble } = require("../trouble");

/** On Linux without a keyring Electron "encrypts" with a key everybody knows. That is not a safe place. */
const isSafe = (safeStorage, platform = process.platform) => safeStorage.isEncryptionAvailable()
  && (platform !== "linux" || !["basic_text", "unknown"].includes(safeStorage.getSelectedStorageBackend()));
const isComputer = (one) => typeof one?.id === "string" && ((typeof one.host === "string" && Number.isInteger(one.port)) || (one.host === null && one.port === null)) && isFingerprint(one.fingerprint) && isName(one.name) && Array.isArray(one.mac);

const JUDGE_EVERY = 30_000;
const UNREAD = "The list of your computers cannot be opened now. Another program may be using it, or its folder may be locked. Start Novrin Remote again after that is mended; nothing is lost.";
function openStore(folder, safeStorage, platform, now = Date.now) {
  const file = path.join(folder, "computers.json"), was = fs.existsSync(file);
  let saved = [], unread = false;
  try { saved = readJson(file)?.computers; } catch { unread = true; } // the file stays as it is, and nothing is written over it
  const computers = Array.isArray(saved) ? saved.filter(isComputer).map((one) => ({ ...one, anywhere: anywhereOf(one.anywhere) ?? null })) : [], damaged = was && computers.length !== saved?.length;
  if (damaged && fs.existsSync(file)) fs.copyFileSync(file, `${file}.broken`);
  const tokens = new Map(), unsaved = new Set(); // `unsaved`: computers whose token is not in the file yet
  let safe = false, judged = -Infinity;
  const save = () => writeJson(file, { version: 1, computers });
  const find = (id) => { const one = computers.find((each) => each.id === id); if (!one) throw new Trouble("forgotten"); return one; };
  /** The keyring may open only after the app: looks again while something waits for it, but not all the time, as it may ask the person. */
  function judge(force = false) {
    const waits = !safe || unsaved.size > 0 || computers.some((one) => one.secret && !tokens.has(one.id));
    if (!waits || (!force && Math.abs(now() - judged) < JUDGE_EVERY)) return;
    judged = now();
    if (!(safe ||= isSafe(safeStorage, platform))) return;
    // A token that cannot be read stays in the file.
    for (const { id, secret } of computers) if (secret && !tokens.has(id)) try { const token = safeStorage.decryptString(Buffer.from(secret, "base64")); if (isToken(token)) tokens.set(id, token); } catch { /* "Pair again" */ }
    for (const id of [...unsaved]) try { find(id).secret = safeStorage.encryptString(tokens.get(id)).toString("base64"); unsaved.delete(id); save(); } catch { /* it lives until the app quits */ }
  }
  judge(true);
  const open = ({ secret, ...one }) => ({ ...one, mac: [...one.mac] });
  return {
    damaged,
    /** The list is there, but cannot be read now. */
    unread,
    /** Whether every token will still be there after the next start. */
    get safe() { judge(); return safe && unsaved.size === 0; },
    all: () => computers.map(open),
    get: (id) => open(find(id)),
    token(id) { const one = find(id); if (!tokens.has(id)) judge(); return tokens.get(one.id) ?? null; },
    /** The same certificate is the same computer: it keeps its id and the name its user gave it. Paired from anywhere it keeps the address at home it had. */
    add({ host, port, fingerprint, name, system, mac, token, anywhere }) {
      if (unread) throw new Trouble("files", UNREAD);
      const old = computers.find((one) => one.fingerprint === fingerprint), one = old ?? { id: randomUUID(), name };
      Object.assign(one, { host: host ?? old?.host ?? null, port: port ?? old?.port ?? null, fingerprint, system, anywhere: anywhere === undefined ? old?.anywhere ?? null : anywhere, mac: mac.length || !old ? mac : old.mac, secret: null }); // the old token is dead, whatever happens to the new one
      if (!old) computers.push(one);
      tokens.set(one.id, token);
      unsaved.add(one.id);
      save();
      judge(true);
      return one.id;
    },
    rename(id, name) { const one = find(id); if (!isName(name)) throw new Trouble("name"); one.name = name.trim(); save(); },
    /** Network cards change; a computer that tells none keeps the ones it had. So does one that says nothing of the meeting point. */
    learn(id, { mac, anywhere }) {
      const one = find(id), was = JSON.stringify([one.mac, one.anywhere]);
      if (mac.length) one.mac = mac;
      if (anywhere !== undefined) one.anywhere = anywhere;
      if (JSON.stringify([one.mac, one.anywhere]) !== was) save();
    },
    remove(id) { computers.splice(computers.indexOf(find(id)), 1); tokens.delete(id); unsaved.delete(id); save(); },
  };
}
module.exports = { openStore, isSafe, UNREAD };
