// Between the page and the engine. Whatever the page sends is checked here, and nothing else of the engine can be reached.
"use strict";
const { Trouble } = require("./trouble");

/* ---------------- who asks, and with what ---------------- */

/** Answers only the main frame of one of `contents()`, and only while it shows one of our pages. */
function listen(ipcMain, channel, { contents, home }, answer) {
  ipcMain.handle(channel, (event, name, args) => {
    const frame = event.senderFrame;
    if (!frame || !contents().some((one) => one.mainFrame === frame) || !frame.url.startsWith(home) || typeof name !== "string" || !Array.isArray(args)) throw new Error("Refused");
    return answer(name, args);
  });
}

const flag = (value) => typeof value === "boolean";
const number = (low, high) => (value) => typeof value === "number" && value >= low && value <= high;
const whole = (low, high) => (value) => Number.isInteger(value) && value >= low && value <= high;
const text = (most, least = 1) => (value) => typeof value === "string" && value.length >= least && value.length <= most;
const among = (...all) => (value) => all.includes(value);
const code = (value) => typeof value === "string" && /^[A-Za-z][A-Za-z0-9]{0,31}$/.test(value); // KeyboardEvent.code
const maybe = (check) => Object.assign((value) => value === undefined || check(value), { maybe: true });
const list = (check, most) => (value) => Array.isArray(value) && value.length <= most && value.every(check);
const shape = (fields) => (value) => value !== null && typeof value === "object" && !Array.isArray(value)
  && Object.keys(value).every((key) => Object.hasOwn(fields, key)) && Object.entries(fields).every(([key, check]) => check(value[key]));
const either = (...checks) => (value) => checks.some((check) => check(value));

const id = text(100), side = whole(64, 16384), part = number(0, 1);
const VIEW = shape({ screen: maybe(id), maxSide: maybe(side), fps: maybe(whole(1, 60)), quality: maybe(whole(1, 100)) });
/** Too long or empty names, codes and addresses go on to the engine: it has the words for them. */
const TYPED = text(1000, 0);
const ARGUMENTS = {
  state: [],
  turnOn: [], turnOff: [], startPairing: [], stopPairing: [], setRights: [id, list(among("see", "control", "clipboard"), 3)], removeDevice: [id], forgetCard: [text(17)], disconnect: [], giveClipboard: [], setAnywhere: [flag], setMeeting: [TYPED],
  pair: [either(shape({ link: TYPED }), shape({ address: TYPED, code: TYPED }))], rename: [id, TYPED], forget: [id], check: [id], checkAll: [], remember: [id], wake: [id], stopWake: [id],
  connect: [id, maybe(shape({ view: maybe(VIEW), maxSide: maybe(side) }))], view: [maybe(VIEW)], pause: [], drawn: [whole(1, Infinity), whole(0, Infinity), maybe(flag)], takeOver: [], end: [],
  move: [part, part], button: [among("left", "right", "middle"), flag, maybe(shape({ x: part, y: part, clicks: maybe(whole(1, 3)) }))], scroll: [number(-10000, 10000), number(-10000, 10000)],
  key: [code, flag], text: [text(10000)], releaseAll: [], action: [among("lock", "sleep")], sendClipboard: [], getClipboard: [],
  setStart: [flag], quit: [],
};
const fits = (args, checks) => args.length <= checks.length && checks.every((check, at) => check(args[at]));

/* ---------------- the bridge ---------------- */

/** `meeting`: the setting of meeting/address.js; `clipboard`: { read(), write(text) }; `send(event)` brings an event to the page; `quit()` ends the app. */
function createBridge({ host, viewer, meeting, start, clipboard, send, quit = () => {} }) {
  let session = null, count = 0, away = false, resting = false, blurred = false, planned = false, hostProblem = null;
  const wakings = new Map();

  const state = () => ({
    host: { ...host.state(), problem: hostProblem }, meeting: meeting.state(), computers: viewer.computers(), notice: viewer.notice, session: session && { ...session.state(), number: count },
    start: { can: start.can, on: start.isOn(), trouble: start.trouble ?? null },
  });
  /** Many changes in one go are one event. */
  function changed() {
    if (planned) return;
    planned = true;
    setImmediate(() => { planned = false; send({ event: "state", state: state() }); });
  }
  const problemOf = (error) => {
    if (!(error instanceof Trouble)) console.error(error);
    return error instanceof Trouble ? { kind: error.kind, message: error.message } : { kind: "internal", message: new Trouble("internal").message };
  };
  const notice = (what, words) => send({ event: "notice", what, words });
  const trouble = (error) => { if (error?.kind !== "stopped") notice("trouble", problemOf(error).message); };
  const using = (work) => (session ? work(session) ?? true : false);

  /** A connected device sees this window and can click in it. So it can neither read a new code here nor give itself more rights. */
  function alone(what) {
    const { connected } = host.state();
    if (connected) throw new Trouble("connected", `${connected.name} is connected and could use this window too. Disconnect it first, then ${what}.`);
  }
  host.on("change", () => {
    const { connected, pairing } = host.state();
    if (connected && pairing) host.stopPairing();
    changed();
  });
  viewer.on("change", changed);
  host.on("paired", ({ name }) => notice("paired", `${name} is paired with this computer now.`));
  host.on("trouble", trouble);

  /** Turning on can fail, for example when another program has the port. The page may open only later, so it is kept. */
  async function opening(turning) {
    try { await turning; hostProblem = null; } catch (error) { hostProblem = problemOf(error).message; throw error; } finally { changed(); }
  }
  function connect(computer, how) {
    const next = viewer.connect(computer, how), last = session, mine = count += 1; // throws before the old one is touched
    session = next;
    resting = false;
    last?.end();
    next.on("change", () => { if (session === next) changed(); });
    next.on("picture", ({ parts, ...picture }) => {
      // A copy each: a part of a bigger buffer would take the whole buffer along to the page.
      if (session === next) send({ event: "picture", session: mine, ...picture, parts: parts.map((one) => ({ ...one, jpeg: new Uint8Array(one.jpeg) })) });
    });
    next.on("clipboard", (got) => {
      if (session !== next) return;
      try { clipboard.write(got.text); notice("clipboard", `The text from the clipboard of ${next.state().name} is in yours now.`); } catch (error) { trouble(error); }
    });
    if (away) next.pause();
    changed();
    return mine;
  }
  function wake(computer) {
    if (wakings.has(computer)) return;
    const waking = viewer.wake(computer), tell = (what) => send({ event: "wake", id: computer, ...what });
    wakings.set(computer, waking);
    waking.on("step", (step) => tell({ over: false, ...step }));
    waking.done.then((end) => tell({ over: true, ...end }), (error) => tell({ over: true, awake: false, reason: "internal", words: problemOf(error).message })).finally(() => wakings.delete(computer));
  }

  const commands = {
    state,
    turnOn: () => opening(host.turnOn()), turnOff: () => host.turnOff().then(() => { hostProblem = null; changed(); }),
    startPairing: () => { alone("show a code"); return host.startPairing(); }, stopPairing: () => host.stopPairing(),
    setRights(device, rights) {
      const had = host.state().devices.find((one) => one.id === device)?.rights ?? [];
      if (rights.some((one) => !had.includes(one))) alone("allow more");
      return host.setRights(device, rights);
    }, removeDevice: (device) => host.removeDevice(device), forgetCard: (mac) => host.forgetCard(mac),
    disconnect: () => host.disconnect(), giveClipboard: () => host.sendClipboard(),
    setAnywhere: (on) => { if (on) alone("turn on “Connect from anywhere”"); return host.setAnywhere(on); },
    setMeeting(typed) {
      alone("change the meeting point");
      try { meeting.set(typed); } catch (error) { throw error instanceof Trouble ? error : new Trouble("files", "The address could not be saved. Is the disk full, or the folder of this app locked?", { cause: error }); }
      host.meetingChanged();
      changed();
    },
    pair: (how) => viewer.pair(how), rename: (computer, name) => viewer.rename(computer, name), forget: (computer) => viewer.forget(computer),
    check: (computer) => viewer.check(computer), checkAll: () => viewer.checkAll(), remember: (computer) => viewer.remember(computer),
    wake, stopWake: (computer) => { wakings.get(computer)?.stop(); },
    connect,
    view: (change) => using((one) => { resting = false; one.view(change); if (away) one.pause(); }),
    pause: () => using((one) => { resting = true; one.pause(); }),
    // A picture of the last session may still be on its way to the page when the next one begins.
    drawn: (mine, picture, well) => (mine === count ? using((one) => one.drawn(picture, well)) : false),
    takeOver: () => using((one) => one.takeOver()), end: () => using((one) => one.end()),
    move: (x, y) => using((one) => one.move(x, y)), button: (name, down, more) => using((one) => one.button(name, down, more)), scroll: (dx, dy) => using((one) => one.scroll(dx, dy)),
    // A key that went down just before the window lost the keyboard comes after releaseAll() and would stay down over there.
    key: (key, down) => (blurred && down ? false : using((one) => one.key(key, down))), text: (what) => (blurred ? false : using((one) => one.text(what))),
    releaseAll: () => using((one) => one.releaseAll()), action: (name) => using((one) => one.action(name)),
    sendClipboard: () => using((one) => {
      const held = clipboard.read();
      if (!held) throw new Trouble("empty", "There is no text in your clipboard.");
      return one.sendClipboard(held);
    }),
    getClipboard: () => using((one) => one.getClipboard()),
    setStart: (on) => { try { start.set(on); } finally { changed(); } }, quit: () => quit(),
  };

  /** { data } or { problem: { kind, message } }. The engine is called before anything is awaited, so input arrives in the order it was made. */
  function answer(name, args) {
    try {
      if (!Object.hasOwn(ARGUMENTS, name) || !fits(args, ARGUMENTS[name])) return Promise.resolve({ problem: { kind: "arguments", message: new Trouble("internal").message } });
      return Promise.resolve(commands[name](...args)).then((data) => ({ data }), (error) => ({ problem: problemOf(error) }));
    } catch (error) { return Promise.resolve({ problem: problemOf(error) }); }
  }
  return {
    answer, state, trouble,
    /** Turned on at the last run: on again. */
    startHost: () => opening(host.start()).catch(() => {}),
    blur() { blurred = true; session?.releaseAll(); },
    focus() { blurred = false; },
    away() { if (away) return; away = true; session?.releaseAll(); session?.pause(); },
    back() { if (!away) return; away = false; if (!resting) session?.view(); },
    /** The page is gone, and with it everybody who could let a key go. */
    lost() { session?.end(); for (const one of wakings.values()) one.stop(); },
  };
}
module.exports = { createBridge, listen, ARGUMENTS };
