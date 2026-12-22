// The page of one session: the picture of the other computer, and mouse and keyboard while the picture has the focus.
import { h, fill } from "./dom.js";
import { sideToAskFor, placeIn, shownSize, lines } from "./geometry.js";
import { createKeys, HELD, SPECIAL } from "./keys.js";
import { createPainter } from "./painter.js";
import { ask, call, dropQuestion, say } from "./talk.js";

const $ = (id) => document.getElementById(id), remote = window.novrinRemote;
const canvas = $("picture"), stage = $("stage"), context = canvas.getContext("2d");
const BUTTONS = ["left", "middle", "right"];
let now = null, system = null, real = false, watching = false, special = false, asked = 0, focused = false, begun = 0, paused = false;
const held = new Set(); // mouse buttons that are down over there

const control = () => now?.status === "open" && now.can.control && !watching;
const active = () => focused && control();
const ratio = () => window.devicePixelRatio || 1;
const space = () => ({ width: stage.clientWidth || window.innerWidth, height: stage.clientHeight || window.innerHeight });
const view = () => ({ maxSide: sideToAskFor(space(), { real, ratio: ratio(), screen: now?.screens.find((one) => one.id === now.screen) }), fps: 30, quality: 80 });

function letGo() { held.clear(); keys.forget(); if (now?.status === "open") remote.releaseAll(); }
const keys = createKeys({
  key: (code, down) => remote.key(code, down), text: (text) => remote.text(text),
  leave: () => $("bar").focus(), // the picture loses the focus, and with it everything held is let go
  changed: () => render(),
});

const painter = createPainter({
  decode: (jpeg) => createImageBitmap(new Blob([jpeg], { type: "image/jpeg" })),
  resize: ({ width, height }) => { if (canvas.width !== width || canvas.height !== height) { canvas.width = width; canvas.height = height; place(); } },
  draw: (part, x, y, w, h) => context.drawImage(part, x, y, w, h),
  drawn: (session, id, well) => remote.drawn(session, id, well),
});
export const picture = (one) => painter.add(one);

function place() {
  stage.classList.toggle("real", real);
  const size = shownSize(canvas, space(), { real, ratio: ratio() });
  canvas.style.width = `${size.width}px`; canvas.style.height = `${size.height}px`;
}
let resizing = 0;
new ResizeObserver(() => {
  place();
  clearTimeout(resizing);
  resizing = setTimeout(() => { if (now?.status === "open" && !real && !paused) remote.view(view()); }, 300);
}).observe(stage);

// Mouse. Moving and letting go are heard on the whole window, so a drag may leave the picture and end anywhere.
const at = (event) => placeIn(canvas.getBoundingClientRect(), { x: event.clientX, y: event.clientY }, held.size > 0);
canvas.addEventListener("mousedown", (event) => {
  const name = BUTTONS[event.button];
  if (!active() || !name) return; // the click that gives the picture the focus does nothing over there
  event.preventDefault();
  held.add(name);
  remote.button(name, true, { ...at(event), clicks: Math.max(1, event.detail) });
});
window.addEventListener("mousemove", (event) => {
  if (!active() || (event.target !== canvas && !held.size)) return;
  const place = at(event);
  if (place) remote.move(place.x, place.y);
});
window.addEventListener("mouseup", (event) => {
  const name = BUTTONS[event.button];
  if (!held.has(name)) return;
  const place = at(event);
  held.delete(name);
  remote.button(name, false, { ...place, clicks: Math.max(1, event.detail) });
});
canvas.addEventListener("contextmenu", (event) => event.preventDefault());
canvas.addEventListener("wheel", (event) => {
  if (!active()) return;
  event.preventDefault();
  remote.scroll(lines(event.wheelDeltaX), lines(event.wheelDeltaY));
}, { passive: false });

canvas.addEventListener("keydown", (event) => { if (!active() || event.isComposing) return; event.preventDefault(); keys.down(event); });
canvas.addEventListener("keyup", (event) => { if (!active()) return; event.preventDefault(); keys.up(event); });
canvas.addEventListener("focus", () => { focused = true; render(); });
canvas.addEventListener("blur", () => { focused = false; letGo(); render(); });
window.addEventListener("blur", letGo);

// Nobody looks: nothing needs to travel.
document.addEventListener("visibilitychange", () => {
  if (now?.status !== "open") return;
  paused = document.hidden;
  if (paused) remote.pause(); else remote.view(view());
});

const DO = {
  end: () => call("end"),
  again: () => connect({ id: now.computer, system }),
  back: () => { begun = -now.number; window.dispatchEvent(new Event("session-left")); },
  size: () => { real = !real; place(); render(); call("view", view()); },
  watch: () => { if (!watching) letGo(); watching = !watching; render(); },
  special: () => { special = !special; render(); },
  hold: (button) => keys.hold(button.dataset.code),
  tap: (button) => keys.tap(...button.dataset.code.split(" ")),
  give: async () => { const done = await call("sendClipboard"); if (done === true) say(`The text of your clipboard is in that of ${now.name} now.`); else if (done === false) say("There is no text in your clipboard."); },
  take: async () => { if (await call("getClipboard") === false) say(`There is no text in the clipboard of ${now.name}.`); },
  lock: () => call("action", "lock"),
  sleep: async () => { if (await ask({ title: `Let ${now.name} sleep?`, words: "The session ends. You can wake it from here if it can be woken.", yes: "Sleep" })) call("action", "sleep"); },
};
for (const id of ["bar", "special", "over"]) {
  // With the mouse the picture keeps the keyboard, so a held key goes with the next one typed. Disconnect is reached either way.
  $(id).addEventListener("mousedown", (event) => { if (event.target.closest("button")) event.preventDefault(); });
  $(id).addEventListener("click", (event) => { const button = event.target.closest("[data-do]"); if (button && now) DO[button.dataset.do](button); });
}
$("bar").addEventListener("change", (event) => { if (event.target.id === "screen") call("view", { ...view(), screen: event.target.value }); });

const button = (what, words, more) => h("button", { type: "button", class: "chip", "data-do": what, ...more }, words);
function hint() {
  if (now.status !== "open") return "";
  if (now.locked) return `${now.name} is locked.`;
  if (!now.can.control) return now.words ?? `You only see ${now.name}. It does not allow control.`;
  if (watching) return `View only: nothing you press goes to ${now.name}.`;
  return focused ? `Mouse and keyboard go to ${now.name}, Tab too. Ctrl+Alt+Shift leaves the picture.` : `Click the picture to use ${now.name} with mouse and keyboard. Ctrl+Alt+Shift leaves it again.`;
}
function render() {
  if (!now) return;
  const open = now.status === "open", ended = now.status === "ended", may = open && now.can.control && !watching;
  fill($("bar"),
    ended ? button("back", "Back to my computers") : button("end", "Disconnect", { class: "chip end-it" }),
    h("strong", { class: "name", title: now.name }, now.name),
    !ended && [now.screens.length > 1 && h("select", { id: "screen", "aria-label": "Screen", disabled: !open }, now.screens.map((one) => h("option", { value: one.id }, one.name))),
    button("size", "Real size", { "aria-pressed": String(real), disabled: !open }),
    button("watch", "View only", { "aria-pressed": String(watching || (open && !now.can.control)), disabled: !open || !now.can.control }),
    button("special", "Keys", { "aria-expanded": String(special && may), "aria-controls": "special", disabled: !may }),
    button("give", "Send clipboard", { disabled: !open || !now.can.clipboard }), button("take", "Get clipboard", { disabled: !open || !now.can.clipboard }),
    button("lock", "Lock", { disabled: !may }), button("sleep", "Sleep…", { disabled: !may })]);
  if ($("screen") && now.screen) $("screen").value = now.screen;
  $("special").hidden = !(special && may);
  fill($("special"),
    HELD.map(([code, words]) => button("hold", words, { "data-code": code, "aria-pressed": String(keys.waiting.has(code)), title: "Holds for the next key" })),
    SPECIAL.map(([code, words, heard]) => button("tap", words, { "data-code": code, "aria-label": heard })),
    system === "linux" && button("tap", "Ctrl+Alt+Del", { "data-code": "ControlLeft AltLeft Delete" })); // Windows takes it from its own keyboard only
  canvas.classList.toggle("gray", !open);
  canvas.setAttribute("aria-label", `The screen of ${now.name}. While it has the focus, every key goes there. Ctrl+Alt+Shift leaves it.`);
  $("over").hidden = open;
  const left = now.until ? Math.max(0, Math.ceil((now.until - Date.now()) / 1000)) : null;
  fill($("over"), !open && [h("p", null, now.words ?? "Connecting…", left ? ` Still trying for ${left} s.` : ""), ended && h("div", { class: "row tight" }, button("again", "Connect again", { class: "chip strong" }), button("back", "Back to my computers"))]);
  if ($("hint").textContent !== hint()) $("hint").textContent = hint();
}
setInterval(() => { if (now?.status === "again") render(); }, 1000);

export function connect(computer) {
  system = computer.system;
  return call("connect", computer.id, { view: view() });
}
/** Takes the session of the app's state. Gives true while this page is to be seen. */
export function show(session, computers) {
  const before = now;
  if (!session || begun === -session.number || (session.status === "ended" && session.reason === "you")) { now = null; $("session").hidden = true; if (before) { dropQuestion(); $("said").textContent = ""; } return false; }
  now = session;
  system = computers.find((one) => one.id === session.computer)?.system ?? system;
  if (before?.number !== session.number) { real = watching = special = paused = false; canvas.width = canvas.height = 0; keys.forget(); }
  $("session").hidden = false;
  if (before?.status === "open" && now.status !== "open") { held.clear(); keys.forget(); dropQuestion(); }
  render();
  if (now.status === "busy" && asked !== now.number) {
    asked = now.number;
    ask({ title: "Take over?", words: now.words, yes: "Take over", no: "Leave it" }).then((yes) => { if (now?.status === "busy" && now.number === session.number) call(yes ? "takeOver" : "end"); });
  } else if (now.status !== "busy") { asked = 0; if (before?.status === "busy") dropQuestion(); }
  if (now.status === "open" && begun !== now.number) { begun = now.number; place(); if (now.can.control) canvas.focus(); } // after the question is gone: behind one nothing takes the focus
  return true;
}
