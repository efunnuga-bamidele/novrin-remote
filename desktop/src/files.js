// Small JSON files, only for the person who runs the app, replaced in one step.
"use strict";
const fs = require("node:fs");
const path = require("node:path");

function readJson(file) {
  try { return JSON.parse(fs.readFileSync(file, "utf8")); } catch (error) {
    if (error.code !== "ENOENT") fs.renameSync(file, `${file}.broken`);
    return null;
  }
}
function writeJson(file, data) {
  fs.mkdirSync(path.dirname(file), { recursive: true, mode: 0o700 });
  fs.writeFileSync(`${file}.new`, JSON.stringify(data), { mode: 0o600 });
  fs.renameSync(`${file}.new`, file);
}
module.exports = { readJson, writeJson };
