// The AppImage this app was started from. A program inherits APPIMAGE from the one that started it, such as an editor with a terminal:
// it is ours only when we run from the folder it was opened in.
"use strict";
const path = require("node:path");
const ownAppImage = (env = process.env, execPath = process.execPath) => (env.APPIMAGE && env.APPDIR && execPath.startsWith(path.join(env.APPDIR, "/")) ? env.APPIMAGE : null);
module.exports = { ownAppImage };
