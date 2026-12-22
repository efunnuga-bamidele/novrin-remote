// The magic packet.
"use strict";
const dgram = require("node:dgram");
const { broadcasts } = require("./networks");

const PORTS = [9, 7];
/** aa:bb:cc:dd:ee:ff, or null. Dashes are accepted too. */
function normaliseMac(text) {
  const mac = typeof text === "string" ? text.trim().toLowerCase().replaceAll("-", ":") : "";
  return /^[0-9a-f]{2}(:[0-9a-f]{2}){5}$/.test(mac) && !["00:00:00:00:00:00", "ff:ff:ff:ff:ff:ff"].includes(mac) ? mac : null;
}
const magicPacket = (mac) => Buffer.concat([Buffer.alloc(6, 0xff), ...Array(16).fill(Buffer.from(mac.replaceAll(":", ""), "hex"))]);

/** One packet from one own address to one broadcast address. */
const sendUdp = (packet, { address, broadcast, port }) => new Promise((resolve, reject) => {
  const socket = dgram.createSocket("udp4"), end = (error) => { socket.close(); if (error) reject(error); else resolve(); };
  socket.once("error", end);
  socket.bind(0, address, () => { socket.setBroadcast(true); socket.send(packet, port, broadcast, end); });
});
/** Sends to all own private networks and gives how many of them took it. `send` for tests. */
async function sendWake(mac, { interfaces, send = sendUdp } = {}) {
  const packet = magicPacket(mac), sent = new Set();
  await Promise.all(broadcasts(interfaces).flatMap((net) => PORTS.map((port) => send(packet, { ...net, port }).then(() => sent.add(net.broadcast), () => {}))));
  return sent.size;
}
module.exports = { normaliseMac, magicPacket, sendWake };
