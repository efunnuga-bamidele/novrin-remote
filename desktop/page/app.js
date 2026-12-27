// The pages outside a session: my computers, this computer, settings. All of it follows the state the app sends.
import { h, fill } from "./dom.js";
import { emblem, sign, sprite } from "./emblems.js";
import { ask, call, say } from "./talk.js";
import { RULE } from "./rule.js";
import { drawQr } from "./qr.js";
import { askAfter } from "./wakers.js";
import * as session from "./session.js";

const $ = (id) => document.getElementById(id);
const SECTIONS = [["computers", "My computers", "computers"], ["here", "This computer", "here"], ["settings", "Settings", "settings"]];
const RIGHTS = [["see", "See the screen"], ["control", "Mouse and keyboard"], ["clipboard", "Clipboard"]];
const linux = /Linux/.test(navigator.userAgent);
let state = null, section = "computers", adding = null, changing = false, wanting = false, waking = new Map(); // `wanting`: the switch waits for the address of a meeting point

document.body.prepend(sprite());

const chip = (what, words, more) => h("button", { type: "button", class: "chip", "data-do": what, ...more }, words);
const row = (...children) => h("div", { class: "row tight" }, children);
const badge = (level, words) => h("span", { class: `badge ${level === "ok" ? "" : level}` }, sign(level), words);
const banner = (words, ...more) => h("div", { class: "card banner" }, sign("warning"), h("div", { class: "stack" }, h("p", null, words), more));
const head = (title, words) => h("div", { class: "head" }, h("h1", null, title), words && h("p", null, words));
const time = (at) => new Date(at).toLocaleString([], { dateStyle: "medium", timeStyle: "short" });
function howLong(seconds) {
  if (seconds == null) return "still connected";
  if (seconds < 60) return `${seconds} s`;
  const minutes = Math.round(seconds / 60);
  return minutes < 60 ? `${minutes} min` : `${Math.floor(minutes / 60)} h ${minutes % 60} min`;
}

function computerCard(one) {
  const wake = waking.get(one.id), id = { "data-id": one.id };
  return h("li", { class: "card stack", "data-key": one.id },
    h("div", { class: "row" }, h("h2", { class: "name" }, one.name), badge(one.state === "ready" ? "ok" : "unknown", one.words)),
    h("p", { class: "small" }, one.address, one.detail && ` · ${one.detail}`),
    wake && h("div", { class: "steps", role: "status" }, wake.steps.map(({ words, left }) => h("p", null, words, left != null && !wake.over && ` (${left} s)`))),
    row(one.canConnect && chip("connect", "Connect", { ...id, class: "chip strong" }),
      wake && !wake.over ? chip("stopWake", "Stop waking", id) : one.canWake && one.state !== "ready" && chip("wake", "Wake", id),
      chip("rename", "Rename", id), chip("forget", "Forget…", id)));
}
const relayField = () => h("div", { class: "field", "data-key": "relay" }, h("label", { for: "relay" }, "Address of the meeting point"),
  h("input", { id: "relay", autocomplete: "off", spellcheck: "false", placeholder: "wss://name", "aria-describedby": "relay-note" }),
  h("span", { class: "small", id: "relay-note" }, "From whoever runs it. If it wants a key, type it behind the address: name#key"));
/** The address of the meeting point, or the field for it. On This computer beside the switch, and in the settings for those who only look at others. */
function meetingSetting() {
  const { relay, key } = state.meeting;
  return !relay || changing
    ? h("form", { class: "stack", id: "meeting", "data-key": "meeting" }, relayField(), row(h("button", { class: "chip strong" }, wanting ? "Save and turn on" : "Save"), changing && chip("noMeeting", "Cancel")))
    : h("div", { class: "row", "data-key": "met" }, h("p", { class: "small" }, `Meeting point: ${relay}${key ? " (with a key)" : ""}`), chip("changeMeeting", "Change…", { "aria-label": "Change the meeting point…" }));
}
function anywhereCard({ anywhere }) {
  return h("div", { class: "card stack", "data-key": "anywhere" },
    h("div", { class: "row" },
      h("label", { for: "anywhere" }, "Connect from anywhere", h("span", { class: "small" }, anywhere.on ? "" : "Off until you turn it on. Then a paired device can reach this computer from any place. ", "Everything goes through a meeting point, which sees neither your screen nor your keys.")),
      h("input", { type: "checkbox", class: "switch", role: "switch", id: "anywhere", checked: anywhere.on })),
    h("p", { role: "status", hidden: !anywhere.words }, anywhere.words),
    meetingSetting());
}
/** A long code without an address goes through the meeting point, so its address is needed. */
const needsMeeting = () => !state.meeting.relay && $("address")?.value.trim() === "" && $("code").value.replace(/[\s-]/g, "").length === 16;
function addForm() {
  const way = (value, words) => h("label", null, h("input", { type: "radio", name: "way", value, checked: adding === value }), h("span", null, words));
  const field = (id, words, more) => h("div", { class: "field", "data-key": id }, h("label", { for: id }, words), h("input", { id, autocomplete: "off", spellcheck: "false", required: true, ...more, note: null }), more.note && h("span", { class: "small", id: more["aria-describedby"] }, more.note));
  return h("form", { class: "card stack", id: "add", "data-key": "add" },
    h("p", null, "On the other computer open Novrin Remote, “This computer”, and choose “Show a code”."),
    h("div", { class: "ways", role: "radiogroup", "aria-label": "How to add" }, way("code", "Address and code"), way("link", "Link")),
    adding === "link" ? field("link", "Link", { placeholder: "novrinremote://pair?…" }) : [field("address", "Address", { placeholder: "192.168.1.20", required: false, "aria-describedby": "address-note", note: "Leave it empty to connect from anywhere. The code then has 16 characters." }), field("code", "Code", { class: "code", maxlength: "24" }), needsMeeting() && relayField()],
    row(h("button", { class: "chip strong" }, "Add"), chip("noAdd", "Cancel")));
}
const pages = {
  computers: () => [
    head("My computers", "See, control and wake your own computers from here."),
    adding && addForm(),
    state.computers.length > 0 && h("ul", { class: "cards" }, state.computers.map(computerCard)),
    !state.computers.length && !adding && h("div", { class: "card stack" }, h("p", null, "No computer yet. Add one that has Novrin Remote on it.")),
    h("div", { class: "row tight end" }, state.computers.length > 0 && chip("checkAll", "Look again"), !adding && chip("add", "Add a computer", { class: "chip strong" }))],
  here: () => {
    const { host } = state, { pairing, connected } = host;
    return [
      head("This computer", host.name),
      host.problem && banner(host.problem),
      h("div", { class: "group" }, h("div", { class: "card" }, h("div", { class: "row" },
        h("label", { for: "on" }, "Let my devices see this computer", h("span", { class: "small" }, host.on ? `On. Address: ${host.addresses.map((one) => `${one}:${host.port}`).join(", ") || "no network"}` : "Off. Nobody can connect.")),
        h("input", { type: "checkbox", class: "switch", role: "switch", id: "on", checked: host.on }))), host.on && anywhereCard(host)),
      host.on && host.input?.problem && banner(host.input.problem, linux && h("p", { class: "small" }, "With the AppImage, run this once in a terminal and start Novrin Remote again:"), linux && h("code", { class: "copy" }, RULE)),
      host.lockUnknown && banner("This computer cannot tell whether it is locked. To be safe it counts as locked, so your devices see nothing. On Linux this needs a desktop that is signed in through systemd (loginctl)."),
      connected && h("section", { class: "group" }, h("h2", null, "Connected now"), h("div", { class: "card row" },
        h("div", null, h("p", { class: "name" }, connected.name), h("p", { class: "small" }, `since ${time(connected.since)}`)),
        row(host.devices.find((one) => one.id === connected.id)?.rights.includes("clipboard") && chip("giveClipboard", "Send my clipboard there"), chip("disconnect", "Disconnect", { class: "chip strong" })))),
      host.on && h("section", { class: "group" }, h("h2", null, "Add a device"), h("div", { class: "card stack" }, pairing
        ? [h("p", null, host.anywhere.on ? "Enter this code on the other device. The code alone is enough from any place: leave the address empty there. At home the address above, the picture and the link work too." : "Enter this code on the other device, with the address above, or scan the picture or open the link there."), h("p", { class: "shown-code" }, pairing.shown),
          pairing.links.map((one) => h("div", { class: "pairing-link", "data-key": one.address }, h("canvas", { class: "qr", role: "img", "aria-label": `QR code of the link for ${one.address}`, "data-qr": one.link }), h("code", { class: "copy" }, one.link))), h("p", { class: "small" }, `Good for one device, until ${new Date(pairing.expires).toLocaleTimeString([], { timeStyle: "short" })}.`), row(chip("stopPairing", "Hide the code"))]
        : [h("p", null, host.anywhere.on ? "A code lets one of your own devices in, from any place. Give it to nobody else." : "A code lets one of your own devices in. Give it to nobody else."), row(chip("startPairing", "Show a code", { class: "chip strong" }))])),
      h("section", { class: "group" }, h("h2", null, "Devices that may connect"), host.devices.length ? h("ul", { class: "cards one" }, host.devices.map((one) => h("li", { class: "card stack", "data-key": one.id },
        h("div", { class: "row" }, h("div", null, h("p", { class: "name" }, one.name), h("p", { class: "small" }, `Paired ${time(one.paired)}${one.seen ? `, last here ${time(one.seen)}` : ""}`)), chip("removeDevice", "Remove…", { "data-id": one.id })),
        h("div", { class: "rights", role: "group", "aria-label": `What ${one.name} may do` }, RIGHTS.map(([right, words]) => h("label", null, h("input", { type: "checkbox", class: "switch", role: "switch", "data-device": one.id, value: right, checked: one.rights.includes(right) }), words)))))) : h("p", { class: "card empty" }, "None yet.")),
      host.cards.length > 0 && h("section", { class: "group" }, h("h2", null, "Computers this one can wake"), h("ul", { class: "cards one" }, host.cards.map((one) => h("li", { class: "card row", "data-key": one.mac },
        h("div", null, h("p", { class: "name" }, one.name), h("p", { class: "small" }, one.mac)), chip("forgetCard", "Forget", { "data-id": one.mac }))))),
      h("section", { class: "group" }, h("h2", null, "Last connections"), host.connections.length ? h("ul", { class: "card lines" }, host.connections.slice(0, 20).map((one) => h("li", { class: "row" }, h("span", null, one.name), h("span", { class: "small" }, `${time(one.from)} · ${one.for === "wake" ? `only to wake a computer${one.times > 1 ? `, ${one.times} times` : ""}` : howLong(one.seconds)}`)))) : h("p", { class: "card empty" }, "None yet."))];
  },
  settings: () => [
    head("Settings"),
    h("div", { class: "group" }, h("div", { class: "card" }, h("div", { class: "row" },
      h("label", { for: "start" }, "Start with this computer", h("span", { class: "small" }, state.start.trouble ?? (state.start.can ? "So your devices reach it after a restart, once you have signed in." : "Not possible with the way this app was started."))),
      h("input", { type: "checkbox", class: "switch", role: "switch", id: "start", checked: state.start.on, disabled: !state.start.can })))),
    h("section", { class: "group" }, h("h2", null, "From anywhere"), h("div", { class: "card stack" },
      h("p", { class: "small" }, "Only needed to reach a computer that is not in your home network or VPN."), meetingSetting())),
    h("section", { class: "group" }, h("h2", null, "About"), h("div", { class: "card stack" },
      h("p", null, "Novrin Remote connects your own devices directly, at home or through your VPN. Only with “Connect from anywhere” it can go through a meeting point, which sees neither screen nor keys. There is no account, and a session is always encrypted."),
      h("p", null, "While somebody sees this computer, a bar on every screen says who, with a button that ends it."),
      h("p", { class: "small" }, "BJTM Technologies · MIT License"))),
    h("div", { class: "row tight end" }, chip("quit", "Quit Novrin Remote"))],
};

function render() {
  if (!state) return;
  const inSession = session.show(state.session, state.computers);
  $("shell").hidden = inSession;
  document.title = inSession ? `${state.session.name} – Novrin Remote` : "Novrin Remote";
  fill($("side"), h("div", { class: "brand" }, emblem("remote"), "Novrin Remote"),
    h("nav", { "aria-label": "Sections" }, h("ul", null, SECTIONS.map(([id, words, look]) => h("li", { class: id === "settings" && "last" }, h("a", { href: `#${id}`, "aria-current": id === section && "page" }, emblem(look), words))))));
  fill($("main"), h("div", { class: "page" }, state.notice && banner(state.notice), pages[section]()));
  for (const canvas of $("main").querySelectorAll("canvas[data-qr]")) drawQr(canvas, canvas.dataset.qr);
  for (const input of $("main").querySelectorAll("input[type=checkbox], input[type=radio]")) input.checked = input.hasAttribute("checked"); // what the app says, not what was last clicked
}

const byId = (id) => state.computers.find((one) => one.id === id);
async function added(id, again) {
  if (!id) return;
  adding = null;
  state = await call("state") ?? state; // the answer to "pair" comes before the event with the new list
  render();
  const about = askAfter(id, state.computers, again);
  if (!about) return;
  const names = (all) => new Intl.ListFormat("en").format(all.map((one) => one.name)), name = names(about.computers), wakers = names(about.wakers), many = about.computers.length > 1;
  if (!await ask({ title: `Let ${wakers} wake ${name}?`, words: `The network address${many ? "es" : ""} of ${name} ${many ? "are" : "is"} kept there, so ${many ? "they" : "it"} can be woken when you are elsewhere.`, yes: "Allow", no: "No" })) return;
  const said = new Set();
  for (const one of about.computers) {
    const told = await call("remember", one.id);
    if (!told) return;
    for (const { words } of told) said.add(words);
    if (!told.some(({ done }) => done)) break; // nobody is there to be told the next one either
  }
  if (said.size) say([...said].join(" "));
}
const DO = {
  add: () => { adding = "code"; render(); $("address").focus(); },
  noAdd: () => { adding = null; render(); },
  changeMeeting: () => { changing = true; render(); $("relay").focus(); },
  noMeeting: () => { changing = false; render(); },
  connect: (id) => session.connect(byId(id)),
  wake: (id) => { waking.set(id, { steps: [], over: false }); render(); call("wake", id).then((data) => { if (data === undefined) { waking.delete(id); render(); } }); },
  rename: async (id) => { const name = await ask({ title: "Rename", words: "The name is only changed on this device.", yes: "Rename", value: byId(id).name }); if (name) call("rename", id, name); },
  forget: async (id) => { if (await ask({ title: `Forget ${byId(id).name}?`, words: "To connect again you need a new code from it.", yes: "Forget" })) call("forget", id); },
  removeDevice: async (id) => { if (await ask({ title: `Remove ${state.host.devices.find((one) => one.id === id).name}?`, words: "It can no longer connect. To let it in again you need a new code.", yes: "Remove" })) call("removeDevice", id); },
  forgetCard: (mac) => call("forgetCard", mac),
  giveClipboard: async () => { const done = await call("giveClipboard"); if (done !== undefined) say(done === false ? "There is no text in your clipboard." : "Sent."); },
};
document.addEventListener("click", (event) => {
  const link = event.target.closest("nav a");
  if (link) { event.preventDefault(); section = link.hash.slice(1); changing = wanting = false; render(); $("main").focus(); $("main").scrollIntoView(); return; }
  const button = event.target.closest("#main [data-do]");
  if (!button) return;
  const { do: what, id } = button.dataset;
  if (DO[what]) DO[what](id); else call(what, ...(id ? [id] : []));
});
document.addEventListener("change", async ({ target }) => {
  if (target.name === "way") { adding = target.value; render(); return; }
  if (target.id === "on") await call(target.checked ? "turnOn" : "turnOff");
  else if (target.id === "anywhere") {
    wanting = target.checked && !state.meeting.relay;
    if (wanting) { render(); $("relay").focus(); say("First enter the address of your meeting point."); return; }
    await call("setAnywhere", target.checked);
  } else if (target.id === "start") await call("setStart", target.checked);
  else if (target.dataset.device) await call("setRights", target.dataset.device, [...$("main").querySelectorAll("input[data-device]")].filter((one) => one.dataset.device === target.dataset.device && one.checked).map((one) => one.value));
  else return;
  render();
});
document.addEventListener("input", ({ target }) => { if (["address", "code"].includes(target.id) && needsMeeting() !== !!$("relay")) render(); });
document.addEventListener("submit", async (event) => {
  if (event.target.id === "meeting") {
    event.preventDefault();
    if (await call("setMeeting", $("relay").value) === undefined) return;
    const on = wanting;
    changing = wanting = false;
    if (on) await call("setAnywhere", true);
    state = await call("state") ?? state; // the answer comes before the event
    render();
    ($("anywhere") ?? $("main").querySelector("[data-do=changeMeeting]"))?.focus(); // the field that had the focus is gone
    return;
  }
  if (event.target.id !== "add") return;
  event.preventDefault();
  const send = event.target.querySelector(".strong");
  send.disabled = true;
  if ($("relay") && await call("setMeeting", $("relay").value) === undefined) { send.disabled = false; return; }
  const before = new Set(state.computers.map((one) => one.id));
  const id = await call("pair", adding === "link" ? { link: $("link").value.trim() } : { address: $("address").value.trim(), code: $("code").value.trim() });
  added(id, before.has(id));
  send.disabled = false;
});
window.addEventListener("session-left", render);

function wakeStep({ id, over, step, words, left, awake }) {
  const one = waking.get(id) ?? { steps: [], over: false };
  if (over) one.over = true;
  const last = one.steps.at(-1);
  if (last && (last.step === step || last.words === words)) Object.assign(last, { words, left }); else one.steps.push({ step, words, left });
  waking.set(id, one);
  if (over && awake) { waking.delete(id); say(words); }
  render();
}
window.novrinRemote.onEvent((one) => {
  if (one.event === "picture") session.picture(one);
  else if (one.event === "state") { state = one.state; render(); }
  else if (one.event === "wake") wakeStep(one);
  else if (one.event === "added") added(one.id, one.again);
  else if (one.event === "notice") say(one.words);
});
call("state").then((first) => { if (first && !state) { state = first; render(); if (state.computers.length) call("checkAll"); } });
