// Links and addresses.
"use strict";
const net = require("node:net");
const { Trouble } = require("../trouble");
const { normaliseCode } = require("./proofs");

const PORT = 8687;
const NAME = /^(?=.{1,253}$)[a-z0-9_](?:[a-z0-9_-]{0,61}[a-z0-9_])?(?:\.[a-z0-9_](?:[a-z0-9_-]{0,61}[a-z0-9_])?)*\.?$/i;
const isHost = (host) => net.isIP(host) !== 0 || NAME.test(host);
const portOf = (text) => (/^\d{1,5}$/.test(text) && Number(text) >= 1 && Number(text) <= 65535 ? Number(text) : null);
const isFingerprint = (text) => typeof text === "string" && /^[0-9a-f]{64}$/.test(text);

const makeLink = ({ host, port, fingerprint, code }) => `novrinremote://pair?h=${encodeURIComponent(host)}&p=${port}&f=${fingerprint}&c=${code}`;
/** Each of the four parts exactly once; everything else is refused. */
function parseLink(text) {
  const link = typeof text === "string" && text.length <= 600 && URL.canParse(text.trim()) ? new URL(text.trim()) : null;
  const one = (key) => { const all = link.searchParams.getAll(key); return all.length === 1 ? all[0] : ""; };
  if (link?.protocol !== "novrinremote:" || link.host !== "pair" || !["", "/"].includes(link.pathname) || link.username || link.password || link.hash) throw new Trouble("link");
  const host = one("h"), port = portOf(one("p")), fingerprint = one("f"), code = normaliseCode(one("c"));
  if (!isHost(host) || !port || !isFingerprint(fingerprint) || !code) throw new Trouble("link");
  return { host, port, fingerprint, code };
}
/** What people type: 10.66.0.2, my-pc, my-pc:8687, fd00::1, [fd00::1]:8687 */
function parseAddress(text) {
  const typed = typeof text === "string" && text.length <= 300 ? text.trim() : "";
  if (net.isIPv6(typed)) return { host: typed, port: PORT };
  const [, six, name, tail] = /^(?:\[([^\]]+)\]|([^:[\]]+))(?::(\d+))?$/.exec(typed) ?? [];
  const host = six ?? name ?? "", port = tail === undefined ? PORT : portOf(tail);
  if (!port || (six === undefined ? !isHost(host) : !net.isIPv6(host))) throw new Trouble("address");
  return { host, port };
}
const addressOf = ({ host, port }) => (port === PORT ? host : `${net.isIPv6(host) ? `[${host}]` : host}:${port}`);
module.exports = { PORT, makeLink, parseLink, parseAddress, addressOf, isFingerprint };
