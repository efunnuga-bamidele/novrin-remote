// What the page can ask for. Everything goes the same way, so the order holds; src/bridge.js checks it.
"use strict";
const { contextBridge, ipcRenderer } = require("electron");

const NAMES = ["state", "turnOn", "turnOff", "startPairing", "stopPairing", "setRights", "removeDevice", "forgetCard", "disconnect", "giveClipboard", "setAnywhere", "setMeeting",
  "pair", "rename", "forget", "check", "checkAll", "remember", "wake", "stopWake",
  "connect", "view", "pause", "drawn", "takeOver", "end", "move", "button", "scroll", "key", "text", "releaseAll", "action", "sendClipboard", "getClipboard", "setStart", "quit"];
contextBridge.exposeInMainWorld("novrinRemote", {
  ...Object.fromEntries(NAMES.map((name) => [name, (...args) => ipcRenderer.invoke("remote", name, args)])),
  onEvent: (listener) => { ipcRenderer.on("remote-event", (_event, what) => listener(what)); },
});
