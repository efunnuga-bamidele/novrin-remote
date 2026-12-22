"use strict";
const { contextBridge, ipcRenderer } = require("electron");

contextBridge.exposeInMainWorld("novrinSign", { disconnect: () => { ipcRenderer.invoke("remote-sign", "disconnect", []); } });
