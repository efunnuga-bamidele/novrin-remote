// "Connect from anywhere" through the page itself, hidden, against the small meeting point: node scripts/hidden.js ../test/page-anywhere.js
"use strict";
const assert = require("node:assert/strict");
const { standIn, finish, until } = require("../scripts/stand-in");
const { startRelay } = require("./fake-relay");

finish(async () => {
  const relay = await startRelay({ key: "sesame" }), { win, page } = await standIn({ width: 800, height: 500 }), errors = [];
  win.webContents.on("console-message", (event) => { if (event.level === "error") errors.push(event.message); });
  const find = (what) => `document.querySelector(${JSON.stringify(what)})`, click = (what) => page(`${find(what)}.click()`), there = (what) => page(`!!${find(what)}`);
  const type = (what, words) => page(`(() => { const one = ${find(what)}; one.value = ${JSON.stringify(words)}; one.dispatchEvent(new Event("input", { bubbles: true })); })()`);
  await click("nav a[href='#here']");
  assert.equal(await there("#anywhere"), false, "only while this computer can be seen");
  await click("#on");
  await until(() => there("#anywhere"), "the switch");
  await click("#anywhere");
  assert.deepEqual(await page("[document.activeElement.id, document.querySelector('#anywhere').checked, document.querySelector('#meeting .strong').textContent]"), ["relay", false, "Save and turn on"]);
  await type("#relay", "http://nowhere"); await click("#meeting .strong");
  await until(() => page("/not the address of a meeting point/.test(document.querySelector('#said').textContent)"), "a wrong address is told");
  await type("#relay", `${relay.url}#sesame`); await click("#meeting .strong");
  await until(() => page("document.querySelector('#anywhere').checked && /^On\\. Your paired/.test(document.querySelector('[data-key=anywhere] [role=status]').textContent)"), "it waits there");
  assert.equal(await page("document.documentElement.outerHTML.includes('sesame')"), false);
  await click("[data-do=startPairing]");
  const code = await until(() => page("document.querySelector('.shown-code')?.textContent"), "a code");
  assert.match(code, /^(\w{4}-){3}\w{4}$/);
  assert.match(await page("document.querySelector('.shown-code').previousSibling.textContent"), /code alone is enough from any place/);

  await click("nav a[href='#computers']"); await click("[data-do=add]");
  await type("#code", code);
  assert.deepEqual([await there("#relay"), await page("document.querySelector('#code').value.length <= document.querySelector('#code').maxLength && document.querySelector('#add').checkValidity()")], [false, true]);
  await click("#add .strong");
  await until(() => there("[data-do=connect]"), "the computer is in the list");
  assert.match(await page("document.querySelector('.cards .small').textContent"), /^From anywhere/);

  // Who only looks at others changes it in the settings; the field never holds what is set.
  await click("nav a[href='#settings']"); await click("[data-do=changeMeeting]");
  assert.deepEqual(await page("[document.activeElement.id, document.querySelector('#relay').value]"), ["relay", ""]);
  await type("#relay", `${relay.url}/second`); await click("#meeting .strong");
  await until(() => page("/\\/second$/.test(document.querySelector('[data-key=met] .small')?.textContent) && document.activeElement.dataset.do === 'changeMeeting'"), "the new address is shown");
  await click("nav a[href='#computers']");

  // Without a meeting point the form asks for one, and only when it is needed.
  const none = { ...await page("window.novrinRemote.state()").then(({ data }) => data), meeting: { relay: null, key: false, builtIn: false } };
  win.webContents.send("remote-event", { event: "state", state: none });
  await click("[data-do=add]");
  const asks = async (address, typed) => { await type("#address", address); await type("#code", typed); return there("#relay"); };
  assert.deepEqual([await asks("", "ABCDE-FGHJK"), await asks("192.168.1.2", code), await asks("", code), await asks("192.168.1.2", code)], [false, false, true, false]);
  assert.deepEqual(errors, []);
  assert.equal(win.isVisible(), false);
  await relay.stop();
}, "The page connects from anywhere.");
