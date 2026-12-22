"use strict";
const assert = require("node:assert/strict");
const { spawnSync } = require("node:child_process");
const fs = require("node:fs");
const path = require("node:path");
const { test } = require("node:test");
const { createAct, LinuxLock, WindowsLock } = require("../src/system/commands");
const { KEYS, keyCode } = require("../src/system/keys");
const { COMMANDS, HelperSink, LINE } = require("../src/system/sink");
const { EventEmitter } = require("node:events");
const { temporary, until, wait } = require("./helpers");

const HARNESS = path.join(__dirname, "input-harness.py"), HELPERS = path.join(__dirname, "../src/system/helpers");
const python = (t) => { const folder = temporary(t); return { folder, command: (how) => ["python3", [HARNESS, folder, how]] }; };
/** The events of a fake device as "type code value", without the marks between them. */
function events(folder, name) {
  const data = fs.readFileSync(path.join(folder, name)), all = [];
  assert.equal(data.length % 24, 0);
  for (let at = 0; at < data.length; at += 24) all.push([data.readUInt16LE(at + 16), data.readUInt16LE(at + 18), data.readInt32LE(at + 20)].join(" "));
  return all.filter((one) => one !== "0 0 0");
}
function ask(t, lines) {
  const { folder, command } = python(t), [file, args] = command("do"), { stdout, stderr } = spawnSync(file, args, { input: lines, encoding: "utf8" });
  assert.equal(stderr, "");
  return { taken: stdout.trim(), keyboard: events(folder, "keyboard"), pointer: events(folder, "pointer"), setup: JSON.parse(fs.readFileSync(path.join(folder, "setup"), "utf8")) };
}

test("key maps: every key of a full keyboard, on both systems, none twice", (t) => {
  const many = (name, from, to) => Array.from({ length: to - from + 1 }, (_, i) => name + (from + i));
  const all = [...[..."ABCDEFGHIJKLMNOPQRSTUVWXYZ"].map((one) => `Key${one}`), ...many("Digit", 0, 9), ...many("Numpad", 0, 9), ...many("F", 1, 24), ...many("Lang", 1, 4),
    ..."Backquote Backslash BracketLeft BracketRight Comma Equal IntlBackslash IntlRo IntlYen Minus Period Quote Semicolon Slash AltLeft AltRight Backspace CapsLock ContextMenu ControlLeft ControlRight Enter MetaLeft MetaRight ShiftLeft ShiftRight Space Tab Convert KanaMode NonConvert Delete End Home Insert PageDown PageUp ArrowDown ArrowLeft ArrowRight ArrowUp NumLock NumpadAdd NumpadComma NumpadDecimal NumpadDivide NumpadEnter NumpadEqual NumpadMultiply NumpadSubtract Escape PrintScreen ScrollLock Pause BrowserBack BrowserFavorites BrowserForward BrowserHome BrowserRefresh BrowserSearch BrowserStop LaunchApp1 LaunchApp2 LaunchMail MediaPlayPause MediaSelect MediaStop MediaTrackNext MediaTrackPrevious AudioVolumeDown AudioVolumeMute AudioVolumeUp".split(" ")];
  assert.deepEqual(all.filter((code) => !KEYS.has(code)), []);
  assert.equal(KEYS.size, all.length);
  for (const side of [0, 1]) assert.equal(new Set([...KEYS.values()].map((one) => one[side])).size, all.length);
  const spot = { KeyA: [30, 0x1e], KeyM: [50, 0x32], Quote: [40, 0x28], Space: [57, 0x39], F10: [68, 0x44], F12: [88, 0x58], F13: [183, 0x64], F24: [194, 0x76], NumpadDecimal: [83, 0x53], ArrowUp: [103, 0xe048], MetaLeft: [125, 0xe05b] };
  for (const [code, both] of Object.entries(spot)) assert.deepEqual([keyCode("linux", code), keyCode("win32", code)], both, code);
  for (const [, windows] of KEYS.values()) assert.ok((windows & 0xff) > 0 && (windows & 0xff) < 0x80 && [0, 0xe0].includes(windows >> 8));
  for (const code of ["Power", "Sleep", "WakeUp", "__proto__", "constructor", ""]) assert.equal(keyCode("linux", code), undefined);
  const { taken, setup } = ask(t, [...KEYS.values()].map(([linux]) => LINE.key(linux, true)).join(""));
  assert.equal(taken, "1".repeat(all.length));
  assert.ok(![116, 142, 143].some((code) => setup.keys.includes(code)));
});

test("lines: only numbers in their range are written", () => {
  assert.deepEqual([LINE.move(0, 65535), LINE.button(2, true), LINE.scroll(-40, 120), LINE.key(30, false), LINE.sign(0x1f44b)], ["m 0 65535\n", "b 2 1\n", "s -40 120\n", "k 30 0\n", "u 1F44B\n"]);
  for (const bad of [() => LINE.move(65536, 0), () => LINE.move("1", 0), () => LINE.move(0.5, 0), () => LINE.move(NaN, 0), () => LINE.button(-1, true), () => LINE.key("30\nk 31", true), () => LINE.key(undefined, true), () => LINE.sign(10)]) assert.throws(bad, RangeError);
});

test("the Linux helper refuses every other line", (t) => {
  const bad = ["m 65536 0", "m 1", "m 1 2 3", " m 1 2", "m -1 2", "m 1 2 ", "M 1 2", "b 3 1", "b 0 2", "s 1", "s 1.5 0", "s 100000 0", "k 0 1", "k 116 1", "k 142 1", "k 249 1", "k 999 1", "k 30 2", "k KeyA 1", "u", "u 1", "u 0A", "u 1f600", "u D800", "u 7F", "u 110000", "u 1234567", "x 1", "", "k 30 1\r", "m \u0661 1", "k 30 1;k 31 1"];
  const { taken, keyboard, pointer } = ask(t, bad.map((one) => `${one}\n`).join("") + "k 30 1"); // and one without an end
  assert.equal(taken, "0".repeat(bad.length + 1));
  assert.deepEqual([keyboard, pointer], [[], []]);
});

test("the Linux helper's bytes: pointer, buttons, wheel, keys and text", (t) => {
  const { taken, keyboard, pointer, setup } = ask(t, "m 1 65535\nb 0 1\nb 0 1\nb 0 0\nb 1 0\ns -40 80\ns 0 80\ns 0 -40\nk 30 1\nk 30 0\nu 41\nu E9\n");
  assert.equal(taken, "1".repeat(12));
  assert.deepEqual(pointer, ["3 0 1", "3 1 65535", "1 272 1", "1 272 0", "2 12 -40", "2 11 80", "2 11 80", "2 8 1", "2 11 -40"]);
  const tap = (code) => [`1 ${code} 1`, `1 ${code} 0`];
  assert.deepEqual(keyboard, [...tap(30), "1 42 1", ...tap(30), "1 42 0", "1 29 1", "1 42 1", ...tap(22), "1 42 0", "1 29 0", ...tap(18), ...tap(10), ...tap(57)]);
  const of = (call) => setup.calls.filter(([one]) => one === call).map(([, value]) => value);
  assert.deepEqual([of(0x40045564), of(0x40045566), of(0x40045567)], [[1, 1, 2, 3], [8, 6, 11, 12], [0, 1]]);
  assert.deepEqual(of(0x405c5503).map((one) => one.length / 2), [92, 92]);
  assert.deepEqual(of(0x401c5504).map((one) => one.length / 2), [28, 28]);
  assert.equal(of(0x5501).length, 2);
});

test("the whole way to the Linux helper; what is down is let go when its line closes", async (t) => {
  const { folder, command } = python(t), sink = new HelperSink({ platform: "linux", command: command("work") });
  t.after(() => sink.stop());
  assert.equal(sink.key("KeyA", true), null); // not ready: nothing is kept for later
  sink.start();
  await until(() => sink.state().ready, "ready");
  assert.deepEqual(sink.state(), { ready: true, localWins: false, problem: null });
  sink.move(5, 6);
  sink.button("right", true);
  sink.scroll(1, -3);
  assert.equal(sink.key("ShiftLeft", true), true);
  assert.equal(sink.key("Nonsense", true), false);
  sink.text("a\r\n\u0007\ud800");
  await until(() => events(folder, "keyboard").length === 5, "typed");
  sink.stop();
  await until(() => events(folder, "pointer").at(-1) === "1 273 0", "the button let go");
  assert.deepEqual(events(folder, "keyboard"), ["1 42 1", "1 30 1", "1 30 0", "1 28 1", "1 28 0", "1 42 0"]);
  assert.deepEqual(events(folder, "pointer"), ["3 0 5", "3 1 6", "1 273 1", "2 12 -40", "2 11 -120", "2 8 -1", "1 273 0"]);
});

const COMMAND = "rm -r /home/me/old things";
test("a text that is cut off gets no Enter, no click and no other key any more", async (t) => {
  const { folder, command } = python(t), sink = new HelperSink({ platform: "linux", command: command("slow") }), typed = () => events(folder, "keyboard");
  t.after(() => sink.stop());
  sink.start();
  await until(() => sink.state().ready, "ready");
  sink.key("ControlRight", true);
  sink.text(COMMAND);
  sink.key("Enter", true); sink.key("Enter", false); sink.text("\n"); sink.move(5, 6); sink.button("left", true); sink.scroll(0, 3);
  await until(() => typed().length > 8, "the text has begun");
  sink.stop();
  await until(() => typed().at(-1) === "1 97 0", "what was held is let go");
  await wait(200);
  assert.ok(typed().length < 2 * COMMAND.length, "it stopped in the middle");
  assert.equal(typed().at(-1), "1 97 0");
  assert.ok(!typed().includes("1 28 1"), "no Enter");
  assert.deepEqual(events(folder, "pointer"), []);
});

test("little waits in the Linux helper, so the limit holds; rest() stops all of it at once", async (t) => {
  const { folder, command } = python(t), sink = new HelperSink({ platform: "linux", command: command("slow") }), typed = () => events(folder, "keyboard");
  t.after(() => sink.stop());
  sink.start();
  await until(() => sink.state().ready, "ready");
  sink.key("ControlRight", true);
  for (let i = 0; i < 40; i++) { sink.text("a".repeat(10000)); await wait(5); } // 2 MB of lines
  await wait(300);
  assert.equal(sink.key("Enter", true), null, "full");
  assert.equal(sink.key("ControlLeft", false), true, "letting go always goes in");
  sink.rest();
  await until(() => typed().at(-1) === "1 97 0", "what was held is let go", 1000);
  const { length } = typed();
  await until(() => sink.state().ready, "ready again");
  await wait(200);
  assert.equal(typed().length, length, "nothing of the old text");
  assert.equal(sink.key("KeyB", true), true);
  await until(() => typed().at(-1) === "1 48 1", "it works again");
});

test("what the keyboard layout was read from is given back", (t) => {
  const [file, args] = python(t).command("layout"), { stdout, stderr } = spawnSync(file, args, { encoding: "utf8" });
  assert.deepEqual([stderr, JSON.parse(stdout)], ["", [7, 5]]);
});

test("a helper that cannot work says why; one that dies comes back", async (t) => {
  const node = (code) => [process.execPath, ["-e", code]], start = (platform, command) => { const sink = new HelperSink({ platform, command }); t.after(() => sink.stop()); sink.start(); return sink; };
  const denied = start("linux", node("console.log('denied')")), missing = start("win32", ["/nowhere/powershell.exe", []]), failed = start("win32", node("process.exit(3)"));
  await until(() => [denied, missing, failed].every((one) => one.state().problem));
  assert.match(denied.state().problem, /udev rule/);
  assert.match(missing.state().problem, /not found/);
  assert.match(failed.state().problem, /did not start/);
  const local = [], sink = start("win32", node("console.log('ready\\nnonsense\\nlocal'); setTimeout(() => process.exit(1), 100)"));
  let ready = 0;
  sink.on("local", () => local.push(1)).on("change", () => { if (sink.state().ready) ready += 1; });
  await until(() => ready === 2, "ready again");
  assert.ok(local.length >= 1);
});

test("the text for Windows: C# 5, balanced, ASCII, warnings ignored; fixed commands", () => {
  const cs = fs.readFileSync(path.join(HELPERS, "input.cs"), "utf8"), ps = fs.readFileSync(path.join(HELPERS, "input.ps1"), "utf8");
  assert.doesNotMatch(cs + ps, /[^\x00-\x7f]/);
  const bare = cs.replace(/\/\/.*$/gm, "").replace(/@"(?:[^"]|"")*"|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])'/g, "0");
  assert.doesNotMatch(bare, /["'`]/);
  const newer = { interpolation: /\$/, "null-conditional": /\?\.|\?\[/, "arrow member or switch": /\)\s*=>|\w\s*=>\s*[^{(]/, "out variable": /\bout\s+(?:var|[A-Za-z_]\w*)\s+\w+\s*[,)](?!\s*;\s*$)/, nameof: /\bnameof\b/, "using static": /using\s+static/, "is pattern": /\bis\s+(?:not\b|[A-Z]\w*\s+\w)/, "property value": /\}\s*=\s*[^=]/, "exception filter": /\bwhen\s*\(/, "digit separator": /\d_\d/, "binary number": /\b0b/, "target-typed new": /=\s*new\s*\(/, "default alone": /\bdefault\b(?!\s*[(:])/, "null assignment": /\?\?=/, "using declaration": /\busing\s+(?:var|[A-Z]\w*)\s+\w+\s*=/, tuple: /\(\s*\w+\s+\w+\s*,[^()]*\)\s*(?:=[^=]|\w+\s*\()/, record: /\brecord\b/ };
  const code = bare.split("\n").filter((line) => !line.includes("extern")).join("\n");
  for (const [name, form] of Object.entries(newer)) assert.doesNotMatch(code, form, name);
  const open = [];
  for (const sign of bare.replace(/[^(){}[\]]/g, "")) if ("({[".includes(sign)) open.push(sign); else assert.equal(open.pop() + sign, { ")": "()", "}": "{}", "]": "[]" }[sign]);
  assert.deepEqual(open, []);
  assert.match(bare, /while \(\(line = Next\(\)\) != null\) \{ lock \(Gate\) \{ if \(!over\) Do\(line\); \} \}/); // after the end nothing that waits is done
  assert.doesNotMatch(bare, /ReadLine/);
  // Windows may refuse input. So its answer is looked at, what is down stays on the list until it was let go, and that is tried again.
  const body = (name) => { const all = bare.split(new RegExp(`static \\w+ ${name}\\(`)); assert.equal(all.length, 2, name); return all[1].split(/\n {8}\}/)[0]; };
  assert.equal(bare.match(/\bSendInput\(/g).length, 2, "its declaration and one use");
  assert.match(body("Send"), /uint count = SendInput\([^]*if \(count > 0\)\s*\{\s*own = [^}]*\}\s*return count == packets\.Length;/);
  assert.equal(bare.match(/\.Remove\(/g).length, 1);
  assert.match(body("Change"), /bool done = Send\(packet\);\s*if \(!done\) \{ if \(!down\) list\[what\] = true; \}\s*else if \(down\) list\[what\] = false;\s*else list\.Remove\(what\);/);
  assert.match(body("Button"), /return Change\(Pressed, which, down, /);
  assert.match(body("Key"), /return Change\(Keys, code, down, /);
  assert.match(body("Move"), /if \(!Send\([^]*\) return false;[^]*Targets\.Enqueue/);
  assert.match(body("Watch"), /lock \(Gate\) \{ Local\(\); LetGo\(false\); /);
  assert.match(body("ReleaseAll"), /LetGo\(true\);\s*for \(int left = Tries; left > 0 && Keys\.Count \+ Pressed\.Count > 0; left--\) \{ Thread\.Sleep\(Pause\); LetGo\(true\); \}/);
  const [, tries, pause] = bare.match(/const int Tries = (\d+), Pause = (\d+);/), [, kill] = fs.readFileSync(path.join(__dirname, "../src/system/sink.js"), "utf8").match(/\bKILL = (\d+)/);
  assert.ok(tries > 1 && tries * pause <= kill / 2, "done before it is killed");
  assert.match(ps, /-IgnoreWarnings/);
  assert.doesNotMatch(ps, /\$args|param|Invoke-Expression|iex/i);
  const [file, args] = COMMANDS.win32();
  assert.match(file, /^[A-Z]:\\[^"]*\\System32\\WindowsPowerShell\\v1\.0\\powershell\.exe$/i);
  assert.ok(args.at(-2) === "-File" && fs.existsSync(args.at(-1)) && fs.existsSync(COMMANDS.linux()[1].at(-1)));
  const rule = fs.readFileSync(path.join(__dirname, "../linux/60-novrin-remote.rules"), "utf8");
  assert.match(rule, /^KERNEL=="uinput".*TAG\+="uaccess"$/m);
});

test("lock and sleep are fixed commands, and the lock is watched", async () => {
  const ran = [], act = (platform, env) => createAct({ platform, env, run: async (...what) => { ran.push(what.flat().join(" ")); return "c2"; } });
  await act("win32")("lock"); await act("linux", { XDG_SESSION_ID: "3" })("lock"); await act("linux", {})("lock"); await act("linux", {})("sleep");
  assert.match(ran[0], /^C:\\Windows\\System32\\rundll32\.exe user32\.dll,LockWorkStation$/i);
  assert.deepEqual([ran[1], ...ran.slice(3)], ["/usr/bin/loginctl lock-session 3", "/usr/bin/loginctl lock-session c2", "/usr/bin/systemctl suspend"]);
  for (const name of ["format", "constructor", "__proto__"]) await assert.rejects(act("linux", {})(name), /No such action/);
  await assert.rejects(act("linux", { XDG_SESSION_ID: "3; reboot" })("lock"), /No session/);
  const power = Object.assign(new EventEmitter(), { getSystemIdleState: () => "locked" }), windows = new WindowsLock({ powerMonitor: power }), told = [];
  windows.on("change", () => told.push(windows.locked()));
  power.emit("lock-screen"); power.emit("unlock-screen"); power.emit("lock-screen");
  assert.deepEqual(told, [false, true]);
  const linux = new LinuxLock({ env: { XDG_SESSION_ID: "3" }, run: async (file, args) => (args.includes("LockedHint") ? "yes" : "") });
  linux.start();
  await until(() => linux.locked());
  linux.stop();
  await wait(0);
});

test("Linux: start() waits for the first answer, and what cannot be found out is unknown, never open", async (t) => {
  let answer = "no";
  const lock = new LinuxLock({ env: { XDG_SESSION_ID: "3" }, limit: 20, run: async () => (typeof answer === "function" ? answer() : answer) }), told = [], now = () => [lock.locked(), lock.unknown];
  t.after(() => lock.stop());
  lock.on("change", () => told.push(now()));
  assert.deepEqual(now(), [true, true], "nobody has asked yet");
  const started = lock.start();
  assert.deepEqual(now(), [true, true], "asked, but not answered");
  await started;
  assert.deepEqual([now(), told], [[false, false], [[false, false]]]);
  for (const [name, bad] of Object.entries({ "no LockedHint": "", nonsense: "maybe", constructor: "constructor", error: () => { throw new Error("Failed to connect to bus"); }, timeout: () => new Promise(() => {}) })) {
    answer = "no"; await lock.start();
    answer = bad; await lock.start();
    assert.deepEqual(now(), [true, true], name);
  }
  answer = "yes"; await lock.start();
  assert.deepEqual(now(), [true, false]);
  answer = "no"; await lock.start();
  lock.stop();
  assert.deepEqual(now(), [true, true], "an old answer does not count for the next time");
});

test("Linux: an error while the host is on makes it unknown, with an event", { timeout: 10000 }, async (t) => {
  let works = true;
  const lock = new LinuxLock({ env: { XDG_SESSION_ID: "3" }, run: async () => { if (!works) throw new Error("gone"); return "no"; } }), told = [];
  t.after(() => lock.stop());
  await lock.start();
  lock.on("change", () => told.push([lock.locked(), lock.unknown]));
  works = false;
  await until(() => told.length === 1, "told", 4000);
  works = true;
  await until(() => told.length === 2, "told again", 4000);
  assert.deepEqual(told, [[true, true], [false, false]]);
});

test("Windows: known as soon as it has answered, unknown until then", async (t) => {
  let state = "unknown";
  const power = Object.assign(new EventEmitter(), { getSystemIdleState: () => state }), lock = new WindowsLock({ powerMonitor: power }), told = [], now = () => [lock.locked(), lock.unknown];
  lock.on("change", () => told.push(now()));
  await lock.start();
  assert.deepEqual([now(), told], [[true, true], []]);
  state = "idle"; await lock.start();
  assert.deepEqual(now(), [false, false]);
  power.emit("lock-screen");
  assert.deepEqual([now(), told], [[true, false], [[false, false], [true, false]]]);
  lock.stop();
  const saver = new WindowsLock({ powerMonitor: power, again: 10 });
  t.after(() => saver.stop());
  state = "locked"; await saver.start();
  assert.equal(saver.locked(), true);
  state = "active"; // a screen saver ended, and nobody tells
  await until(() => !saver.locked(), "it is open again");
});
