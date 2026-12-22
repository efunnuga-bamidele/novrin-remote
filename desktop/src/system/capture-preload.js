"use strict";
const { contextBridge, ipcRenderer } = require("electron");
contextBridge.exposeInMainWorld("host", {
  onAsk: (answer) => ipcRenderer.on("ask", (_, id, what, options) => answer(what, options).then((result) => ipcRenderer.send("answer", id, null, result), (error) => ipcRenderer.send("answer", id, String(error?.name ?? "Error")))),
  ended: () => ipcRenderer.send("ended"),
});
