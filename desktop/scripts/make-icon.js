// Draws the icons from the emblem in page/emblems.js: assets/icon.png (1024), assets/tray.png and assets/tray-connected.png (32).
// Run with `npm run icon`. Nothing is shown on the screen.
"use strict";
const { app, BrowserWindow } = require("electron");
const fs = require("node:fs");
const path = require("node:path");

const assets = path.join(__dirname, "..", "assets");
const stops = (...all) => all.map(([at, color, opacity = 1]) => `<stop offset="${at}" stop-color="${color}" stop-opacity="${opacity}"/>`).join("");
const line = (id, x1, y1, x2, y2, ...all) => `<linearGradient id="${id}" gradientUnits="userSpaceOnUse" x1="${x1}" y1="${y1}" x2="${x2}" y2="${y2}">${stops(...all)}</linearGradient>`;
const svg = (box, size, inside) => `<svg xmlns="http://www.w3.org/2000/svg" viewBox="${box}" width="${size}" height="${size}">${inside}</svg>`;

function drawings([light, middle, dark, body, marks]) {
  const glyph = (paint) => marks.map(([d, width]) => (width ? `<path d="${d}" fill="none" stroke="${paint}" stroke-width="${width}" stroke-linecap="round" stroke-linejoin="round"/>` : `<path d="${d}" fill="${paint}" fill-rule="evenodd"/>`)).join("");
  const defs = `<defs>${line("b", 60, 20, 170, 215, [0, light, 0.92], [0.45, middle, 0.95], [1, dark])}${line("r", 30, 20, 210, 215, [0, "#fff", 0.95], [0.4, "#fff", 0.12], [1, light, 0.8])}${line("m", 120, 66, 120, 176, [0, "#fff"], [1, light])}
<radialGradient id="l" gradientUnits="userSpaceOnUse" cx="120" cy="-30" r="125">${stops([0, "#fff", 0.62], [1, "#fff", 0])}</radialGradient><clipPath id="c"><path d="${body}"/></clipPath>
<mask id="k"><rect width="240" height="240" fill="#fff"/><circle cx="166" cy="166" r="80" fill="#000"/></mask></defs>`;
  const emblem = `<path d="${body}" fill="${dark}" opacity=".85" transform="translate(0 11)"/><path d="${body}" fill="url(#b)"/><ellipse cx="120" cy="30" rx="112" ry="70" fill="url(#l)" clip-path="url(#c)"/>
<path d="${body}" fill="none" stroke="url(#r)" stroke-width="3"/><g opacity=".4" transform="translate(0 7)">${glyph(dark)}</g>${glyph("url(#m)")}`;
  // The app icon is the emblem on a dark rounded square (novrin-kit, AppIconView).
  const icon = svg("0 0 1024 1024", 1024, `${defs}<defs><linearGradient id="p" x1="0" y1="0" x2="1" y2="1">${stops([0, "#7C1650"], [1, "#35071F"])}</linearGradient><radialGradient id="q" cx=".35" cy=".25" r=".7">${stops([0, "#C0286F"], [1, "#C0286F", 0])}</radialGradient></defs>
<rect x="40" y="40" width="944" height="944" rx="212" fill="url(#p)"/><rect x="42" y="42" width="940" height="940" rx="210" fill="url(#q)" stroke="#fff" stroke-opacity=".18" stroke-width="4"/>
<svg x="170" y="162" width="684" height="684" viewBox="0 0 240 240">${emblem}</svg>`);
  // Somebody sees this computer: an eye takes the corner, with a gap around it, so the shape is another one at 16 pixels and without colour too.
  const eye = `<circle cx="166" cy="166" r="64" fill="#fff"/><circle cx="166" cy="166" r="28" fill="${dark}"/>`;
  return { icon, tray: svg("8 8 224 224", 32, defs + emblem), connected: svg("8 8 224 224", 32, `${defs}<g mask="url(#k)">${emblem}</g>${eye}`) };
}

app.commandLine.appendSwitch("force-device-scale-factor", "1");
app.setPath("userData", path.join(process.env.NOVRIN_REMOTE_TRY, "electron"));
app.setActivationPolicy?.("accessory");
app.on("window-all-closed", () => {});
async function run() {
  await app.whenReady();
  const { EMBLEMS } = await import("../page/emblems.js"), { icon, tray, connected } = drawings(EMBLEMS.remote);
  for (const [text, size, file] of [[icon, 1024, "icon.png"], [tray, 32, "tray.png"], [connected, 32, "tray-connected.png"]]) {
    const win = new BrowserWindow({ show: false, width: size, height: size, useContentSize: true, frame: false, transparent: true, webPreferences: { offscreen: true } });
    await win.loadURL(`data:text/html,${encodeURIComponent(`<body style="margin:0;overflow:hidden">${text}`)}`);
    await new Promise((done) => setTimeout(done, 300));
    fs.writeFileSync(path.join(assets, file), (await win.webContents.capturePage()).resize({ width: size, height: size, quality: "best" }).toPNG());
    win.destroy();
  }
}
run().then(() => app.exit(0), (error) => { console.error(error); app.exit(1); });
