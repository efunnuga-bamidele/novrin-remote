// One code at a time: ten minutes, one use, five wrong tries, counted over all connections together.
"use strict";
const { newCode, showCode, viewerProof, same } = require("../protocol/proofs");
const { Trouble } = require("../trouble");

const LIFE = 10 * 60_000, TRIES = 5;
function createPairing({ fingerprint, now = Date.now, code: make = newCode }) {
  let current = null; // { code, expires, tries }
  return {
    /** `length` of the code; left out: the short one. */
    start(length) { current = { code: make(length), expires: now() + LIFE, tries: 0 }; return this.current(); },
    stop() { current = null; },
    current: () => (current && current.tries < TRIES && now() < current.expires ? { code: current.code, shown: showCode(current.code), expires: current.expires } : null),
    /** Gives the code when the proof is right, and it is used up. Nothing here waits, so tries at the same moment come one after the other. */
    use(name, proof) {
      if (!current || now() >= current.expires) { current = null; throw new Trouble("code_expired"); }
      if (current.tries >= TRIES) throw new Trouble("too_many_tries");
      const { code } = current;
      if (!same(viewerProof({ code, fingerprint, name }), proof)) { current.tries += 1; throw new Trouble("wrong_code"); }
      current = null;
      return code;
    },
  };
}
module.exports = { createPairing };
