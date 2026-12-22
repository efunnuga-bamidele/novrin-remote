"use strict";
module.exports = Object.assign({}, ...["frames", "picture", "proofs", "links", "networks", "wake", "line"].map((name) => require(`./${name}`)));
