// Small JSON files, only for the person who runs the app, replaced in one step.
"use strict";
const fs = require("node:fs");
const path = require("node:path");

const PAUSES = [10, 20, 40, 80], HELD = ["EPERM", "EACCES", "EBUSY"];
/** On Windows a virus scanner or a backup may hold a file for a moment. Waits 150 ms in all, because nothing else runs meanwhile. */
function patiently(work) {
  for (const pause of PAUSES) {
    try { return work(); } catch (error) { if (!HELD.includes(error.code)) throw error; }
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, pause);
  }
  return work();
}
/** null when there is no such file, or only a damaged one, which is put aside. One that cannot be read stays where it is, and this throws. */
function readJson(file) {
  let text;
  try { text = patiently(() => fs.readFileSync(file, "utf8")); } catch (error) { if (error.code === "ENOENT") return null; throw error; }
  try { return JSON.parse(text); } catch { fs.renameSync(file, `${file}.broken`); return null; }
}
function writeJson(file, data) {
  fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 });
  fs.writeFileSync(`${file}.new`, JSON.stringify(data), { mode: 0o600 });
  patiently(() => fs.renameSync(`${file}.new`, file));
}
module.exports = { readJson, writeJson };
