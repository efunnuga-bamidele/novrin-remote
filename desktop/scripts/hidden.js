// Runs one of the scripts here inside Electron with a folder of its own, and removes the folder when Electron is really gone:
// it still writes there while it ends.   node scripts/hidden.js <script> [arguments]
"use strict";
const { spawn } = require("node:child_process");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");

const [script, ...rest] = process.argv.slice(2), folder = fs.mkdtempSync(path.join(os.tmpdir(), "novrin-remote-try-"));
spawn(require("electron"), [path.resolve(__dirname, script), "--use-mock-keychain", ...rest], { stdio: "inherit", env: { ...process.env, NOVRIN_REMOTE_TRY: folder } })
  .on("close", (code) => { fs.rmSync(folder, { recursive: true, force: true, maxRetries: 5 }); process.exitCode = code ?? 1; });
