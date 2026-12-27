// Pictures of every page and question, made without a window coming up: `npm run look <folder>`. The app and its page are the real ones; the
// states shown are made up here, and nobody is connected.
"use strict";
const { BrowserWindow, nativeImage } = require("electron");
const fs = require("node:fs");
const path = require("node:path");
const { standIn, finish, wait } = require("./stand-in");

const folder = path.resolve(process.argv.at(-1)), now = Date.now(), minutes = (n) => now - n * 60000, LONG = "The computer with a really long name in the room upstairs <b>x</b>";
const computer = (id, name, state, words, more) => ({ id, name, system: "linux", address: `192.168.1.${id}:47600`, state, words, detail: null, canConnect: true, canWake: true, ...more });
const host = { on: false, wanted: false, name: "Desk at home", port: 47600, fingerprint: "0".repeat(64), addresses: [], pairing: null, devices: [], connected: null, connections: [], cards: [], anywhere: { on: false, state: null, words: null }, input: { ready: true, localWins: false, problem: null }, problem: null };
const base = { host, meeting: { relay: null, key: false, builtIn: false }, computers: [], notice: null, session: null, start: { can: true, on: true, trouble: null } };
const phone = { id: "p", name: "My phone", kind: "android", rights: ["see", "control", "clipboard"], paired: minutes(9000), seen: minutes(4) }, laptop = { id: "l", name: LONG, kind: "windows", rights: ["see"], paired: minutes(90000), seen: null };
const full = { ...host, on: true, addresses: ["192.168.1.20", "10.8.0.2"], devices: [phone, laptop], connected: { id: "p", name: phone.name, kind: "android", since: minutes(4) }, cards: [{ name: "Laptop", mac: "aa:bb:cc:dd:ee:01" }],
  connections: [{ device_id: "p", name: phone.name, for: "session", from: minutes(4), seconds: null }, { device_id: "l", name: LONG, for: "session", from: minutes(3000), seconds: 5000 }] };
const list = [computer("20", "Desk at home", "ready", "Ready"), computer("21", LONG, "away", "Not reached", { detail: "This computer is on, but does not let this device in. Look there whether “Let my devices see this computer” is on." }), computer("22", "Laptop", "asleep", "Asleep or off")];
let number = 100;
const session = (status, more) => ({ ...base, computers: list, session: { computer: "20", name: "Desk at home", status, reason: null, words: null, until: null, locked: false, paused: false, screens: [{ id: "1", name: "Screen 1", width: 1600, height: 1000, main: true }, { id: "2", name: "Screen 2", width: 1600, height: 1000, main: false }], screen: "1", can: { see: true, control: true, clipboard: true }, number, ...more } });

finish(async () => {
  fs.mkdirSync(folder, { recursive: true });
  const { win, page } = await standIn({ width: 1600, height: 1000 });
  const tell = win.webContents.debugger;
  tell.attach();
  await tell.sendCommand("Emulation.setFocusEmulationEnabled", { enabled: true });
  await tell.sendCommand("Emulation.setUserAgentOverride", { userAgent: "Linux" }); // there the page has the command for the AppImage
  win.webContents.reload();
  await wait(1000);
  const other = new BrowserWindow({ show: false, width: 1600, height: 1000, useContentSize: true, webPreferences: { partition: "look" } });
  await other.loadURL(`data:text/html,${encodeURIComponent("<!doctype html><body style='margin:0;background:linear-gradient(120deg,#246,#7ac);font:28px sans-serif;color:#123'><div style='margin:120px;padding:40px;width:900px;background:#fff;border-radius:12px'><h1>A letter</h1><p>The other computer, 1600 by 1000.</p></div>")}`);
  await wait(300);
  const jpeg = new Uint8Array((await other.webContents.capturePage(undefined, { stayHidden: true })).resize({ width: 1600, height: 1000 }).toJPEG(85));
  const send = (what) => win.webContents.send("remote-event", what);
  const click = (what) => page(`document.querySelector(${JSON.stringify(what)}).click()`), at = (section) => click(`nav a[href='#${section}']`);
  const picture = () => send({ event: "picture", session: number, id: 1, number: 1, screen: 0, whole: true, width: 1600, height: 1000, ms: 1, parts: [{ x: 0, y: 0, w: 1600, h: 1000, jpeg }] });
  const open = async (more) => { number++; send({ event: "state", state: session("open", more) }); picture(); await wait(300); };
  const state = (one) => { number++; send({ event: "state", state: one }); };
  const LOOKS = {
    computersnone: () => { state(base); at("computers"); },
    computers: () => { state({ ...base, computers: list }); send({ event: "wake", id: "22", over: false, step: "own", words: "This device sent the wake signal for Laptop into its own network.", left: null }); send({ event: "wake", id: "22", over: false, step: "waiting", words: "Waiting for Laptop to answer…", left: 74 }); },
    addcode: () => click("[data-do=add]"),
    addlink: () => click("input[value=link]"),
    rename: async () => { await click("[data-do=noAdd]"); await click("[data-do=rename]"); },
    forget: async () => { await click("#ask-no"); await wait(50); await click("[data-do=forget]"); },
    hereoff: async () => { await click("#ask-no"); await at("here"); state(base); },
    here: () => state({ ...base, host: full }),
    herecode: async () => { state({ ...base, host: { ...full, connected: null, pairing: { code: "TYAEPH2YF8", shown: "TYAEP-H2YF8", expires: now + 600000, links: full.addresses.map((address) => ({ address, link: `novrinremote://pair?h=${address}&p=47600&f=${"a1".repeat(32)}&c=TYAEPH2YF8` })) } } }); await wait(100); await page("document.querySelector('.shown-code').scrollIntoView()"); },
    hereanywhere: async () => { state({ ...base, meeting: { relay: "wss://meet.example.org", key: true, builtIn: false }, host: { ...full, connected: null, anywhere: { on: true, state: "waiting", words: "On. Your paired devices can reach this computer from any place." }, pairing: { code: "TYAEPH2YF8KMNPQR", shown: "TYAE-PH2Y-F8KM-NPQR", expires: now + 600000, links: [] } } }); await page("scrollTo(0, 0)"); },
    hereaddress: () => state({ ...base, host: { ...full, connected: null } }),
    heretrouble: () => state({ ...base, host: { ...full, connected: null, pairing: { code: "TYAEPH2YF8", shown: "TYAEP-H2YF8", expires: now + 600000, links: [{ address: "192.168.1.20", link: `novrinremote://pair?h=192.168.1.20&p=47600&f=${"a1".repeat(32)}&c=TYAEPH2YF8` }] }, input: { ready: false, localWins: false, problem: "Novrin Remote may not use mouse and keyboard on this computer yet, so your devices only see it." } } }),
    remove: async () => { await page("document.querySelector('[data-do=removeDevice]').scrollIntoView()"); await click("[data-do=removeDevice]"); },
    settings: async () => { await click("#ask-no"); await at("settings"); state({ ...base, notice: "A notice from the app stands here." }); },
    connecting: () => state(session("connecting", { words: "Connecting to Desk at home…", screens: [], screen: null })),
    busy: () => state(session("busy", { words: "Another device is connected to Desk at home. Disconnect it and take over?", screens: [], screen: null })),
    session: async () => { await open(); },
    sessionkeys: async () => { await click("[data-do=special]"); await click("[data-code=ControlLeft]"); },
    sessionreal: async () => { await click("[data-do=special]"); await click("[data-do=size]"); },
    sleep: () => click("[data-do=sleep]"),
    again: async () => { await click("#ask-no"); await click("[data-do=size]"); send({ event: "state", state: session("again", { words: "Connecting again…", until: Date.now() + 42000 }) }); },
    seeonly: () => open({ can: { see: true, control: false, clipboard: false }, words: "This computer does not allow control yet. Allow it there in the settings." }),
    ended: () => send({ event: "state", state: session("ended", { reason: "taken_over", words: "Another device took over Desk at home." }) }),
  };
  for (const [name, make] of Object.entries(LOOKS)) {
    await make();
    for (const [width, height] of [[1100, 760], [760, 560]]) {
      win.setContentSize(width, height);
      await wait(450);
      fs.writeFileSync(path.join(folder, `${name}-${width}.png`), (await win.webContents.capturePage(undefined, { stayHidden: true })).resize({ width }).toPNG());
      const wide = await page("document.documentElement.scrollWidth - innerWidth");
      if (wide > 0) console.log(`${name} at ${width}: ${wide} pixels too wide`);
    }
    if (win.isVisible()) throw new Error("The window came up");
  }
  const sign = new BrowserWindow({ show: false, width: 420, height: 44, useContentSize: true, frame: false, webPreferences: { partition: "look" } });
  for (const [name, who] of [["sign", "My phone"], ["signlong", LONG]]) {
    await sign.loadURL("about:blank"); // another name alone would not load the page again
    await sign.loadFile(path.join(__dirname, "../page/sign.html"), { hash: encodeURIComponent(who) }); await wait(200);
    fs.writeFileSync(path.join(folder, `${name}.png`), (await sign.webContents.capturePage(undefined, { stayHidden: true })).toPNG());
  }
}, `The pictures are in ${folder}`);
