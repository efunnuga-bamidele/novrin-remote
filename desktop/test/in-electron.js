// Runs anywhere-runs.js in Electron's main process, without any window: node scripts/hidden.js ../test/in-electron.js
"use strict";
const { app } = require("electron");
const path = require("node:path");

app.commandLine.appendSwitch("use-mock-keychain");
app.setPath("userData", path.join(process.env.NOVRIN_REMOTE_TRY, "electron"));
app.setActivationPolicy?.("accessory");
app.whenReady().then(async () => {
  const { runs, alone } = require("./anywhere-runs"), { startRelay } = require("./fake-relay"), relay = await startRelay();
  let failed = 0;
  for (const [name, run] of Object.entries({ ...runs, ...alone })) {
    const last = [];
    try { await run({ after: (what) => last.push(what) }, relay.url); console.log(`passed: ${name}`); } catch (error) { failed += 1; console.log(`failed: ${name}\n${error.stack}`); }
    for (const what of last.reverse()) await what();
  }
  await relay.stop();
  console.log(`${process.type} process of Electron ${process.versions.electron}, ${failed} failed`);
  app.exit(failed ? 1 : 0);
});
