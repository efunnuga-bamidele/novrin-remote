// The window, the end of the app, and links from outside: what must hold whatever the page does.
"use strict";
const { addressOf, parseLink } = require("./protocol/links");

/** Nothing stays pressed on the other computer when this window loses the keyboard, and no pictures come while nobody sees them. */
function watchWindow(win, bridge) {
  for (const [event, what] of [["blur", "blur"], ["focus", "focus"], ["hide", "away"], ["minimize", "away"], ["show", "back"], ["restore", "back"]]) win.on(event, () => bridge[what]());
  win.webContents.on("render-process-gone", () => bridge.lost());
}

/** For before-quit: the first time it says goodbye to everybody, and only then the app ends. */
function createQuit({ app, viewer, host, limit = 4000 }) {
  let step = "running";
  return (event) => {
    if (step === "over") return;
    event.preventDefault();
    if (step === "closing") return;
    step = "closing";
    let timer;
    const late = new Promise((done) => { timer = setTimeout(done, limit, false); });
    try { viewer.close(); } catch (error) { console.error(error); }
    Promise.race([host.close().then(() => true, (error) => { console.error(error); return false; }), late]).then((well) => {
      clearTimeout(timer);
      step = "over";
      // Not closed: then the connection, the sign and the program go in one moment.
      if (well) app.quit(); else app.exit(0);
    });
  };
}

/** Any web page can open a link, so a link only asks. `show()` brings the window, `ask(options)` is true for yes, `pair(link)` gives what the bridge answers. */
function createLinks({ show, ask, pair }) {
  let asking = false;
  return async (link) => {
    await show();
    if (asking) return; // one question at a time, however often a page sends the link
    asking = true;
    try {
      let target;
      try { target = parseLink(link); } catch (error) { return void await ask({ type: "warning", message: "This link does not work", detail: error.message, buttons: ["Close"] }); }
      const yes = await ask({
        type: "question", message: `Pair with the computer at ${addressOf(target)}?`, buttons: ["Cancel", "Pair"], defaultId: 0, cancelId: 0, noLink: true,
        detail: "A link asks for this. Go on only if you made the link yourself, just now, on your own computer.",
      });
      if (!yes) return;
      const { problem } = await pair(link);
      if (problem) await ask({ type: "warning", message: "Not paired", detail: problem.message, buttons: ["Close"] });
    } finally { asking = false; }
  };
}
module.exports = { watchWindow, createQuit, createLinks };
