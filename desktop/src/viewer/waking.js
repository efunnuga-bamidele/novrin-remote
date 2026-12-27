// Waking a computer: the signal from here, the same from every helper, and then honest waiting.
"use strict";
const { EventEmitter } = require("node:events");
const { setTimeout: sleep } = require("node:timers/promises");
const { ask, reach, seldom } = require("./connection");
const { Trouble } = require("../trouble");

const TIMES = { wake: 90_000, try: 4000, rest: 2000, helper: 5000, second: 1100, far: 10_000 };
const HINTS = {
  mac: "A Mac wakes only from sleep, not when it is off, and “Wake for network access” must be on.",
  other: "Waking must be allowed in its BIOS and in the settings of its network card.",
};

/** One line that only wakes. `talk` gets ask(message, answer). */
async function withHelper(helper, options, talk) {
  const { line } = await reach(helper, options), say = (message, answer) => ask(line, message, answer, options);
  try {
    await say({ t: "hello", v: 1, token: helper.token, for: "wake" }, "welcome");
    line.open();
    return await talk(say);
  } finally { line.end({ t: "bye", why: "disconnected" }); }
}
/** Tells a helper the network cards of a computer. */
const teach = (helper, computer, options) => withHelper(helper, options, async (say) => {
  for (const mac of computer.mac) await say({ t: "remember", name: computer.name, mac }, "remembered");
});

/**
 * Events: "step" ({ step, words, left }): own, helper, waiting (again and again, `left` in seconds), awake, failed. stop() ends it.
 * `done` never fails: { awake, reason, words }.
 */
class Waking extends EventEmitter {
  #stop = new AbortController(); #with; #sent = 0;
  constructor({ computer, helpers, wake, interfaces, now = Date.now, pause = (ms, signal) => sleep(ms, null, { signal }).catch(() => {}), times, trouble = () => {} }) {
    super();
    this.#with = { computer, helpers, wake, interfaces, now, pause, trouble, times: { ...TIMES, ...times } };
    this.computer = computer.id;
    this.done = Promise.resolve().then(() => this.#run()).catch((error) => this.#end(error instanceof Trouble ? error : new Trouble("internal", undefined, { cause: error })));
  }
  stop() { this.#stop.abort(); }

  #tell(step, words, left = null) { if (!this.#stop.signal.aborted || step === "failed") this.emit("step", { step, words, left }); }
  #end(trouble) { this.#tell("failed", trouble.message); return { awake: false, reason: trouble.kind, words: trouble.message }; }
  #pause(ms) { return this.#with.pause(ms, this.#stop.signal); }

  async #run() {
    const { computer, helpers, now, times } = this.#with, { signal } = this.#stop, { name } = computer, begun = now(), visit = seldom(times.far, now);
    await Promise.all([this.#own(), ...helpers.map((helper) => this.#help(helper))]);
    let last = null;
    for (;;) {
      if (signal.aborted) throw new Trouble("stopped");
      const left = begun + times.wake - now();
      if (left <= 0) break;
      if (this.#sent) this.#tell("waiting", last === "refused" ? `${name} is on, but Novrin Remote does not answer there yet…` : `Waiting for ${name} to answer…`, Math.ceil(left / 1000));
      try {
        (await reach(computer, { limit: Math.min(times.try, left), far: Math.min(times.far, left), signal, visit })).line.cut();
        const words = `${name} is awake.`;
        this.#tell("awake", words);
        return { awake: true, reason: null, words };
      } catch (error) {
        if (["certificate", "stopped"].includes(error.kind)) throw error; // somebody else has its address now: no use in waiting
        last = error.kind;
      }
      if (!this.#sent) throw new Trouble("no_sender"); // it might have been awake all the time, but nobody called it
      await this.#pause(times.rest);
    }
    throw last === "refused" ? new Trouble("refused", `${name} is on, but Novrin Remote does not answer there. It may be waiting for somebody to log in.`)
      : new Trouble("unreachable", `Nothing came back from ${name}. Nobody can tell from here whether the wake signal arrived. ${HINTS[computer.system === "mac" ? "mac" : "other"]} Over Wi-Fi waking often does not work.`);
  }
  async #own() {
    const { computer, wake, interfaces } = this.#with;
    let nets = 0;
    for (const mac of computer.mac) nets = Math.max(nets, await wake(mac, { interfaces }));
    this.#sent += nets;
    this.#tell("own", nets ? `This device sent the wake signal for ${computer.name} into its own network.` : "This device is in no home network, so it cannot send the wake signal itself.");
  }
  /** One card, one wake a second. false: this helper does not know it. */
  async #ask(say, { system }, mac, wait) {
    const { computer, times } = this.#with;
    let taught = system !== "waker";
    for (let tries = 0; ; tries++) {
      if (wait) await this.#pause(times.second);
      wait = true;
      try { await say({ t: "wake", mac }, "woken"); return true; } catch (error) {
        if (error.kind === "busy" && tries < 3) continue;
        if (error.kind !== "unauthorized") throw error;
        if (taught) return false; // hosts wake only what they know themselves
        // Its user just asked for this very computer, so a waker may learn it.
        taught = true;
        await say({ t: "remember", name: computer.name, mac }, "remembered");
      }
    }
  }
  async #help(helper) {
    const { computer, times, trouble } = this.#with, options = { limit: times.helper, signal: this.#stop.signal }, { name } = helper;
    let known = false;
    try {
      const woke = await withHelper(helper, options, async (say) => {
        known = true;
        let any = false;
        for (const mac of computer.mac) any = (await this.#ask(say, helper, mac, any)) || any;
        return any;
      });
      if (woke) this.#sent += 1;
      this.#tell("helper", woke ? `${name} sent the wake signal too.` : `${name} does not know ${computer.name}, so it could not help.`);
    } catch (error) {
      if (!known) trouble(helper.id, error);
      this.#tell("helper", known ? `${name} could not send the wake signal. ${error.message}` : error.kind === "unauthorized" ? `${name} does not know this device any more, so it could not help. Pair again.` : `${name} could not be reached to help.`);
    }
  }
}
module.exports = { Waking, teach };
