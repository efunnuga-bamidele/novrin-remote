"use strict";
const { test } = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { createStart } = require("../src/start");
const { build, desktopName } = require("../package.json");

const read = (name) => fs.readFileSync(path.join(__dirname, "..", name), "utf8");

test("what Windows is told by the app is what the installer removes again", () => {
  let login, scheme;
  const start = createStart({ platform: "win32", env: {}, app: { isPackaged: true, setLoginItemSettings: (what) => { login = what; }, setAsDefaultProtocolClient: (what) => { scheme = what; } } });
  start.prepare(); start.set(true);
  const removal = read("packaging/installer.nsh");
  assert.ok(removal.includes(`CurrentVersion\\Run" "${login.name}"`) && removal.includes(`"Software\\Classes\\${scheme}"`));
  assert.deepEqual(build.protocols[0].schemes, [scheme]);
});
test("the package has the names the app gives itself", () => {
  assert.ok(read("src/app.js").includes(`setAppUserModelId("${build.appId}")`) && read("src/app.js").includes(`setName("${build.productName}")`));
  assert.equal(desktopName, `${build.linux.executableName}.desktop`);
});
test("the helpers lie outside the archive, where PowerShell and Python can read them, and the rpm brings the rule", () => {
  assert.deepEqual(build.asarUnpack, ["src/system/helpers/**"]);
  const rule = build.rpm.fpm.find((one) => one.includes(".rules=")).split("=");
  assert.ok(fs.existsSync(path.join(__dirname, "..", rule[0])));
  assert.equal(rule[1], `/usr/lib/udev/rules.d/${path.basename(rule[0])}`);
  assert.match(read(build.rpm.afterInstall), /udevadm control --reload/);
});
