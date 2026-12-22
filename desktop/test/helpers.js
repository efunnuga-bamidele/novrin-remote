"use strict";
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");

const temporary = (t) => { const folder = fs.mkdtempSync(path.join(os.tmpdir(), "novrin-remote-test-")); t.after(() => fs.rmSync(folder, { recursive: true, force: true })); return folder; };
const wait = (ms) => new Promise((done) => setTimeout(done, ms));
async function until(check, what = String(check), limit = 3000) {
  for (const end = Date.now() + limit; Date.now() < end; await wait(5)) { const value = await check(); if (value) return value; }
  throw new Error(`Never happened: ${what}`);
}
module.exports = { temporary, wait, until };
