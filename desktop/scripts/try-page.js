// One session through the page itself, hidden: `npm run try:page`. The mouse and the keys are events inside that page, never of this computer.
"use strict";
const assert = require("node:assert/strict");
const { standIn, finish, wait, until } = require("./stand-in");

finish(async () => {
  const { novrin, win, page, did } = await standIn({ width: 1600, height: 1000 });
  win.setContentSize(1100, 760);
  const errors = [];
  win.webContents.on("console-message", (event) => { if (event.level === "error") errors.push(event.message); });
  const tell = win.webContents.debugger;
  tell.attach();
  await tell.sendCommand("Emulation.setFocusEmulationEnabled", { enabled: true }); // the page believes it has the focus; the window stays hidden
  const mouse = (type, x, y, more) => tell.sendCommand("Input.dispatchMouseEvent", { type, x, y, ...more });
  const key = (type, code, more) => tell.sendCommand("Input.dispatchKeyEvent", { type, code, key: code, ...more });
  const click = (what) => page(`document.querySelector(${JSON.stringify(what)}).click()`);
  const text = (what) => page(`document.querySelector(${JSON.stringify(what)}).textContent`);

  await click("nav a[href='#here']"); await click("#on");
  await until(() => page("!!document.querySelector('[data-do=startPairing]')"), "it is on");
  await click("[data-do=startPairing]");
  const code = await until(() => page("document.querySelector('.shown-code')?.textContent"), "a code");
  await click("nav a[href='#computers']"); await click("[data-do=add]");
  await page(`document.querySelector("#address").value = "127.0.0.1:${novrin.host().state().port}"; document.querySelector("#code").value = ${JSON.stringify(code)}; document.querySelector("#add .strong").click()`);
  await until(() => page("!!document.querySelector('[data-do=connect]')"), "the computer is in the list");
  await click("[data-do=connect]");
  await until(() => page("document.activeElement.id === 'picture' && document.querySelector('#picture').width > 300"), "a picture, with the focus");
  assert.match(await text("#hint"), /Ctrl\+Alt\+Shift leaves/);
  const pixel = await until(() => page("(() => { const c = document.querySelector('#picture'); const [r, g, b] = c.getContext('2d').getImageData(5, 5, 1, 1).data; return r + g + b > 0 && [r, g, b]; })()"), "something is drawn");
  assert.ok(pixel[2] > pixel[0], `the blue of the other screen: ${pixel}`);

  // Fitted: a quarter in from the left and three quarters down.
  const box = () => page("(({ left, top, width, height }) => ({ left, top, width, height }))(document.querySelector('#picture').getBoundingClientRect())");
  const near = (one, x, y) => one && Math.abs(one[1] - x) < 0.01 && Math.abs(one[2] - y) < 0.01;
  const moved = () => // a place is 0 to 65535 at the sink
     did.filter(([what]) => what === "move").at(-1);
  let at = await box();
  await mouse("mouseMoved", at.left + at.width / 4, at.top + at.height * 0.75);
  await until(() => did.some(([what]) => what === "move"), "a move");
  await until(() => near([0, moved()[1] / 65535, moved()[2] / 65535], 0.25, 0.75), `a quarter and three quarters, not ${moved()}`);

  // Real size and scrolled: the same point of the page is another place.
  await click("[data-do=size]");
  const ratio = await page("devicePixelRatio");
  await until(async () => Math.abs((await box()).width - 1600 / ratio) < 1, "real size");
  await page("document.querySelector('#stage').scrollTo(200, 50)");
  at = await box();
  const point = { x: 400, y: 300 }, wanted = [(point.x - at.left) / at.width, (point.y - at.top) / at.height];
  await mouse("mouseMoved", point.x, point.y);
  await until(() => near([0, moved()[1] / 65535, moved()[2] / 65535], ...wanted), `the scrolled place ${wanted}`);
  await click("[data-do=size]");
  await wait(400);

  // The wheel turned towards the person goes down over there too.
  await mouse("mouseWheel", 500, 400, { deltaX: 0, deltaY: 120 });
  const [, across, down] = await until(() => did.find(([what]) => what === "scroll"), "the wheel");
  assert.deepEqual([across, down], [0, -3]);

  did.length = 0;
  await mouse("mousePressed", 500, 400, { button: "left", clickCount: 1 }); await mouse("mouseReleased", 500, 400, { button: "left", clickCount: 1 });
  await key("rawKeyDown", "Tab", { windowsVirtualKeyCode: 9 }); await key("keyUp", "Tab", { windowsVirtualKeyCode: 9 });
  await page("document.querySelector('[data-do=special]').click(); document.querySelector('[data-code=ControlLeft]').click()");
  await key("rawKeyDown", "KeyC"); await key("keyUp", "KeyC");
  const pressed = () => did.filter(([what]) => !["move", "scroll"].includes(what)).map(([what, down]) => `${what} ${down}`);
  await until(() => pressed().length >= 8, "all of it arrives");
  assert.deepEqual(pressed(), ["left true", "left false", "Tab true", "Tab false", "ControlLeft true", "KeyC true", "KeyC false", "ControlLeft false"]);
  assert.equal(await page("document.activeElement.id"), "picture", "Tab stayed with the other computer");

  // Leaving: everything held is let go, and nothing goes there any more.
  did.length = 0;
  for (const code of ["ControlLeft", "AltLeft", "ShiftLeft"]) await key("rawKeyDown", code);
  await until(() => pressed().includes("AltLeft false") && pressed().includes("ControlLeft false"), "what was held is let go");
  assert.equal(await page("document.activeElement.id"), "bar");
  did.length = 0;
  await key("rawKeyDown", "KeyA"); await key("keyUp", "KeyA"); await mouse("mouseMoved", 510, 410); await wait(300);
  assert.deepEqual(did, [], "the picture has no focus");
  // The click that takes the picture does nothing over there; view only sends nothing at all.
  await mouse("mousePressed", 500, 400, { button: "left", clickCount: 1 }); await mouse("mouseReleased", 500, 400, { button: "left", clickCount: 1 });
  await until(() => page("document.activeElement.id === 'picture'"), "the picture has the focus again");
  await wait(200); assert.deepEqual(pressed(), []);
  await click("[data-do=watch]"); did.length = 0;
  await key("rawKeyDown", "KeyA"); await key("keyUp", "KeyA"); await wait(300);
  assert.deepEqual(did, [], "view only");

  await click("[data-do=end]");
  await until(() => page("document.querySelector('#session').hidden && !document.querySelector('#shell').hidden"), "back at my computers");
  assert.deepEqual(errors, []);
  assert.equal(win.isVisible(), false);
}, "The page works: a session from the code to Disconnect.");
