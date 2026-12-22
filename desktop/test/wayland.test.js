"use strict";
const assert = require("node:assert/strict");
const { spawnSync } = require("node:child_process");
const { EventEmitter } = require("node:events");
const path = require("node:path");
const { test } = require("node:test");
const { systemParts } = require("../src/system");
const { decide, restartOnX11 } = require("../src/system/wayland");

const X11 = "--ozone-platform=x11", LINK = "novrinremote://pair?h=10.0.0.2&p=7420&c=ABCDE12345", SESSION = { XDG_SESSION_TYPE: "wayland", WAYLAND_DISPLAY: "wayland-0", DISPLAY: ":0" };
const at = (env, args = [], platform = "linux", execPath = "/tmp/.mount_nov/novrin-remote") => decide({ platform, env, argv: ["/opt/novrin", ...args], execPath });

test("under Wayland the app starts anew under X11, with everything it was given", () => {
  assert.deepEqual(at(SESSION, ["--background", LINK]).relaunch, { args: [X11, "--background", LINK] });
  const image = { ...SESSION, APPIMAGE: "/apps/Novrin Remote.AppImage", APPDIR: "/tmp/.mount_nov" };
  assert.deepEqual(at(image, [LINK]).relaunch, { args: [X11, LINK], execPath: "/apps/Novrin Remote.AppImage" });
  assert.deepEqual(at(image, [LINK], "linux", "/opt/Novrin Remote/novrin-remote").relaunch, { args: [X11, LINK] }, "that is the AppImage of the program that started this one");
  for (const env of [{ XDG_SESSION_TYPE: "wayland", DISPLAY: ":0" }, { WAYLAND_DISPLAY: "wayland-0", DISPLAY: ":0" }]) assert.ok(at(env).relaunch);
  assert.ok(at(SESSION, ["--ozone-platform-hint=x11", "--", X11]).relaunch, "neither of these is the switch");
});

test("it goes on as it is without Xwayland, without Wayland, on Windows, and once it was told a platform", () => {
  for (const env of [{ ...SESSION, DISPLAY: undefined }, { ...SESSION, DISPLAY: "" }, { XDG_SESSION_TYPE: "x11", DISPLAY: ":0" }, { XDG_SESSION_TYPE: "x11", WAYLAND_DISPLAY: "", DISPLAY: ":0" }]) assert.equal(at(env).relaunch, null);
  for (const platform of ["win32", "darwin"]) assert.deepEqual(at(SESSION, [], platform), { relaunch: null, refusal: null });
  for (const one of [X11, "-ozone-platform=x11", "--ozone-platform=wayland", "--ozone-platform"]) assert.equal(at(SESSION, [one]).relaunch, null, one);
});

test("a computer is shown only when the real command line says X11 or there is no Wayland", () => {
  const refused = (...what) => at(...what).refusal !== null;
  assert.match(at(SESSION).refusal, /^This computer cannot be shown: .*sign.*\.$/);
  for (const args of [[], ["--ozone-platform=wayland"], ["--ozone-platform"], [X11, "--ozone-platform=wayland"], ["--", X11], [`${LINK}${X11}`]]) assert.ok(refused(SESSION, args), args.join(" "));
  assert.ok(refused({ ...SESSION, DISPLAY: undefined }));
  for (const args of [[X11], ["-ozone-platform=x11"], ["--ozone-platform=wayland", X11], [X11, LINK]]) assert.ok(!refused(SESSION, args), args.join(" "));
  assert.ok(!refused({ XDG_SESSION_TYPE: "x11", DISPLAY: ":0" }));
});

test("it starts anew once, even when the switch gets lost on the way", () => {
  const did = [], app = { relaunch: (options) => did.push(options), exit: (code) => did.push(code) }, env = { ...SESSION }, argv = ["/opt/novrin", LINK];
  assert.equal(restartOnX11(app, { platform: "linux", env, argv }), true);
  assert.deepEqual(did, [{ args: [X11, LINK] }, 0]);
  assert.equal(restartOnX11(app, { platform: "linux", env, argv }), false);
  assert.equal(did.length, 2);
  assert.notEqual(decide({ platform: "linux", env, argv }).refusal, null);
});

test("main.js does that before the app, which takes the lock, is even loaded", () => {
  const main = (env, ...args) => {
    const code = `Object.defineProperty(process, "platform", { value: "linux" });
      const put = (name, exports) => { const id = require.resolve(name); require.cache[id] = { id, filename: id, loaded: true, exports }; }, did = [];
      put("electron", { app: { relaunch: ({ args }) => did.push("relaunch " + args), exit: () => did.push("exit") } });
      put("./src/app", { start: () => did.push("start") });
      require("./src/main"); console.log(JSON.stringify(did));`;
    const { stdout, stderr } = spawnSync(process.execPath, ["-e", code, "--", ...args], { cwd: path.join(__dirname, ".."), env: { PATH: process.env.PATH, ...env }, encoding: "utf8" });
    assert.equal(stderr, "");
    return JSON.parse(stdout);
  };
  assert.deepEqual(main(SESSION, LINK), [`relaunch ${X11},${LINK}`, "exit"]);
  assert.deepEqual(main(SESSION, X11, LINK), ["start"]);
  assert.deepEqual(main({ DISPLAY: ":0" }), ["start"]);
});

test("the parts of the system say why this computer cannot be shown", () => {
  const electron = { screen: new EventEmitter(), clipboard: {}, powerMonitor: Object.assign(new EventEmitter(), { getSystemIdleState: () => "active" }) };
  const refusal = (platform, env, ...args) => systemParts(electron, platform, { env, argv: ["/opt/novrin", ...args] }).refusal;
  assert.match(refusal("linux", SESSION), /cannot be shown/);
  assert.deepEqual([refusal("linux", SESSION, X11), refusal("linux", { DISPLAY: ":0" }), refusal("win32", SESSION)], [null, null, null]);
});
