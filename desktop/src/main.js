"use strict";
const { app } = require("electron");
const { restartOnX11 } = require("./system/wayland");
// Before anything else: the new one needs the single-instance lock.
if (!restartOnX11(app)) require("./app").start();
