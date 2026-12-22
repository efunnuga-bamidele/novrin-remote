"use strict";
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { test } = require("node:test");
const { createStart } = require("../src/start");
const { temporary } = require("./helpers");

test("on Linux it starts with the computer only when asked, and the AppImage takes our links", { skip: process.platform === "win32" }, (t) => {
  const home = temporary(t), ran = [], start = createStart({ app: { isPackaged: true }, platform: "linux", env: { APPIMAGE: "/apps/Novrin Remote.AppImage", APPDIR: "/tmp/.mount_x" }, execPath: "/tmp/.mount_x/novrin-remote", home, run: (...what) => ran.push(what.slice(0, 2)) });
  const file = path.join(home, ".config/autostart/novrin-remote.desktop");
  start.prepare();
  assert.deepEqual([start.trouble, start.isOn(), fs.existsSync(file)], [null, false, false]);
  assert.match(fs.readFileSync(path.join(home, ".local/share/applications/novrin-remote-link.desktop"), "utf8"), /^Exec="\/apps\/Novrin Remote\.AppImage" %u$[^]*x-scheme-handler\/novrinremote;/m);
  assert.deepEqual(ran, [["xdg-mime", ["default", "novrin-remote-link.desktop", "x-scheme-handler/novrinremote"]]]);
  start.set(true);
  assert.ok(start.isOn() && fs.readFileSync(file, "utf8").includes("--background"));
  start.set(false);
  assert.equal(start.isOn(), false);
});
