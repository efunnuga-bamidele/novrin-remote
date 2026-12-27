// The listening side: who may knock, how often, and how long a stranger may stay. Everything here happens before anybody is known.
"use strict";
const net = require("node:net");
const tls = require("node:tls");
const { Line } = require("../protocol/line");
const { isAllowed, plain } = require("../protocol/networks");

const LIMITS = { early: 10_000, far: 25_000, waiting: 8, perAddress: 3, perSecond: 4 };

/**
 * `greet(line)` gets every new connection; line.welcomed() frees its place among the strangers.
 * `peerOf` gives the address of the caller as the system knows it (for tests).
 */
function createDoor({ identity, greet, limits, times, peerOf = (socket) => socket.remoteAddress }) {
  const { early, far, waiting: most, perAddress, perSecond } = { ...LIMITS, ...limits };
  const secureContext = tls.createSecureContext({ key: identity.key, cert: identity.cert, minVersion: "TLSv1.2" });
  const waiting = new Map(), lines = new Set(), knocks = new Map();

  function mayKnock(address) {
    const now = Date.now(), recent = (knocks.get(address) ?? []).filter((at) => now - at < 1000);
    if (knocks.size > 500) for (const [one, at] of knocks) if (now - at.at(-1) >= 1000) knocks.delete(one);
    if (recent.length >= perSecond) return false;
    knocks.set(address, [...recent, now]);
    return true;
  }
  const server = net.createServer((raw) => {
    const address = peerOf(raw), caller = plain(address); // one caller alone must not take every place
    raw.on("error", () => {});
    if (!isAllowed(address) || !mayKnock(caller) || waiting.size >= most || [...waiting.values()].filter((one) => one === caller).length >= perAddress) return raw.destroy();
    const socket = new tls.TLSSocket(raw, { isServer: true, secureContext });
    socket.disableRenegotiation();
    const line = new Line(socket, { early: true, times });
    line.port = /(^|:)127\.0\.0\.1$/.test(raw.remoteAddress) ? raw.remotePort : null; // tells a line from the meeting point from one of this computer itself
    const leave = () => { clearTimeout(timer); waiting.delete(line); };
    const timer = setTimeout(() => line.cut(), caller === "127.0.0.1" ? Math.max(early, far) : early); // through the meeting point lines can be slow
    line.welcomed = () => { leave(); line.open(); };
    line.on("close", () => { leave(); lines.delete(line); });
    waiting.set(line, caller);
    lines.add(line);
    greet(line);
  });
  return {
    listen: (port, bind) => new Promise((resolve, reject) => {
      server.once("error", reject);
      server.listen({ port, host: bind }, () => { server.off("error", reject); server.on("error", () => {}); resolve(server.address().port); });
    }),
    /** Closes the door and cuts whoever is still there. */
    close: () => new Promise((resolve) => { server.close(() => resolve()); for (const line of [...lines]) line.cut(); }),
  };
}
module.exports = { createDoor };
