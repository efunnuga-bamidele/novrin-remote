// Which addresses are the home network or the VPN, and what this computer has there.
"use strict";
const net = require("node:net");
const os = require("node:os");

const list = new net.BlockList();
for (const [address, bits] of [["127.0.0.0", 8], ["10.0.0.0", 8], ["172.16.0.0", 12], ["192.168.0.0", 16], ["169.254.0.0", 16], ["100.64.0.0", 10]]) list.addSubnet(address, bits, "ipv4");
for (const [address, bits] of [["::1", 128], ["fc00::", 7], ["fe80::", 10]]) list.addSubnet(address, bits, "ipv6");

/** One spelling per caller: no zone, and an IPv4 caller of an IPv6 socket (::ffff:10.0.0.1, ::ffff:a00:1) as IPv4. null: no address. */
function plain(address) {
  if (typeof address !== "string") return null;
  const bare = address.replace(/%.*$/, "").toLowerCase(), tail = /^(?:::|(?:0{1,4}:){5})ffff:(.+)$/.exec(bare)?.[1];
  if (tail && net.isIPv4(tail)) return tail;
  const hex = tail && /^([0-9a-f]{1,4}):([0-9a-f]{1,4})$/.exec(tail);
  if (hex) { const [a, b] = hex.slice(1).map((part) => parseInt(part, 16)); return [a >> 8, a & 255, b >> 8, b & 255].join("."); }
  return net.isIP(bare) ? bare : null;
}
function isAllowed(address) {
  const bare = plain(address);
  return bare !== null && list.check(bare, net.isIPv4(bare) ? "ipv4" : "ipv6");
}

const own = (interfaces) => Object.values(interfaces).flat().filter((one) => one && !one.internal && isAllowed(one.address));
/** Where the devices can reach this computer, IPv4 first; link-local addresses are left out because they need more than an address. */
const ownAddresses = (interfaces = os.networkInterfaces()) => own(interfaces).filter((one) => !/^(169\.254\.|fe80:)/i.test(one.address))
  .sort((a, b) => (a.family === b.family ? 0 : a.family === "IPv4" ? -1 : 1)).map((one) => one.address);
/** The network cards a magic packet could wake. */
const ownMacs = (interfaces = os.networkInterfaces()) => [...new Set(own(interfaces).map((one) => one.mac.toLowerCase()).filter((mac) => mac !== "00:00:00:00:00:00"))];
/** { address, broadcast } of every private IPv4 network with room for others; a VPN's single address (/32) has none. */
function broadcasts(interfaces = os.networkInterfaces()) {
  const number = (address) => address.split(".").reduce((sum, part) => sum * 256 + Number(part), 0);
  return own(interfaces).filter((one) => one.family === "IPv4" && !one.address.startsWith("100.")).flatMap(({ address, netmask }) => {
    const free = ~number(netmask) >>> 0;
    if (free < 3) return [];
    const last = (number(address) | free) >>> 0;
    return [{ address, broadcast: [24, 16, 8, 0].map((shift) => (last >>> shift) & 255).join(".") }];
  });
}
module.exports = { plain, isAllowed, ownAddresses, ownMacs, broadcasts };
