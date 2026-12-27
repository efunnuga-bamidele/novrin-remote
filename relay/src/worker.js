// The meeting point: joins a computer that waits with a device that calls, and passes their bytes on. What they say is encrypted between them.
// The rules are in ../../docs/design.md, "From anywhere".
import { DurableObject } from "cloudflare:workers";

const CLOSE = { ended: 4000, nobody: 4001, refused: 4002, busy: 4003, replaced: 4004, broken: 4005 };
const MOST = { text: 1024, bytes: 65_536, unanswered: 3, lines: 8, answer: 20_000 };
const PATH = /^\/v1\/(?:(wait|call)\/([0-9a-f]{64})|(answer)\/([0-9a-f]{64})\/([0-9a-f]{32}))$/;

const hex = (bytes) => [...new Uint8Array(bytes)].map((one) => one.toString(16).padStart(2, "0")).join("");
const sha256 = async (text) => hex(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text)));

export default {
  async fetch(request, env) {
    const { pathname, search } = new URL(request.url), [, first, one, answer, other] = PATH.exec(pathname) ?? [];
    if (pathname === "/" && request.method === "GET") return new Response("This is a meeting point of Novrin Remote.\n");
    if (!(first ?? answer) || search) return new Response("Not found\n", { status: 404 });
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") return new Response("Only for Novrin Remote\n", { status: 426 });
    if (request.headers.has("Origin")) return new Response("Not for web pages\n", { status: 403 });
    return env.ROOMS.get(env.ROOMS.idFromName(one ?? other)).fetch(request);
  },
};

/** One room. Each socket carries what it is: { role: "new" | "host" | "caller" | "answerer", room, line, joined, at }. Nothing is stored. */
export class Room extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong")); // without waking the room
  }

  #all(role) { return this.ctx.getWebSockets().filter((one) => one.readyState === WebSocket.OPEN && one.deserializeAttachment()?.role === role); }
  #on(line, role) { return this.#all(role).find((one) => one.deserializeAttachment().line === line); }

  fetch(request) {
    const [, first, one, , other, called] = PATH.exec(new URL(request.url).pathname), room = one ?? other;
    const { 0: theirs, 1: ours } = new WebSocketPair(), at = Date.now();
    // Who is turned away never becomes a socket of the room: one of those cannot be closed before this answer is out.
    const refuse = (code) => { ours.accept(); ours.close(code); };
    const take = (what) => { this.ctx.acceptWebSocket(ours); ours.serializeAttachment(what); };
    this.#tidy(at);
    if (first === "wait") {
      const [oldest, ...more] = this.#all("new").sort((a, b) => a.deserializeAttachment().at - b.deserializeAttachment().at);
      if (more.length + 1 >= MOST.unanswered) this.#end(oldest, CLOSE.busy); // silent ones cannot keep the owner out
      take({ role: "new", room, at });
    } else if (first === "call") {
      const [host] = this.#all("host"), callers = this.#all("caller").map((each) => each.deserializeAttachment());
      if (!host) refuse(CLOSE.nobody);
      else if (callers.length >= MOST.lines || callers.filter((each) => !each.joined).length >= MOST.unanswered) refuse(CLOSE.busy);
      else {
        const line = hex(crypto.getRandomValues(new Uint8Array(16)));
        take({ role: "caller", line, joined: false, at });
        host.send(JSON.stringify({ t: "call", line }));
      }
    } else {
      const caller = this.#on(called, "caller"), state = caller?.deserializeAttachment();
      if (!caller || state.joined) refuse(CLOSE.nobody);
      else {
        take({ role: "answerer", line: called, joined: true, at });
        caller.serializeAttachment({ ...state, joined: true });
        for (const side of [ours, caller]) side.send('{"t":"open"}');
      }
    }
    return new Response(null, { status: 101, webSocket: theirs });
  }

  /** Who did not get further in time makes place. */
  #tidy(now) {
    for (const one of [...this.#all("new"), ...this.#all("caller")]) {
      const { joined, at } = one.deserializeAttachment();
      if (!joined && now - at > MOST.answer) this.#end(one, CLOSE.nobody);
    }
  }
  #end(socket, code) { socket.serializeAttachment({ role: "over" }); try { socket.close(code); } catch { /* it is gone already */ } }

  /** The word first: an end started from here can take ten seconds until the other side hears it. */
  #over(socket) { try { socket.send('{"t":"ended"}'); } catch { /* it is gone already */ } this.#end(socket, CLOSE.ended); }

  async webSocketMessage(socket, message) {
    const { role, room, line, joined } = socket.deserializeAttachment() ?? {};
    if (role === "caller" || role === "answerer") {
      const other = this.#on(line, role === "caller" ? "answerer" : "caller");
      if (!joined || typeof message === "string" || message.byteLength > MOST.bytes) { this.#end(socket, CLOSE.broken); if (other) this.#over(other); }
      else if (other) other.send(message); else this.#end(socket, CLOSE.ended);
    } else if (role === "new") {
      let said = null;
      try { if (typeof message === "string" && message.length <= MOST.text) said = JSON.parse(message); } catch { /* not ours */ }
      const wanted = this.env.KEY ?? "", mayWait = wanted === "" || await sha256(String(said?.key)) === await sha256(wanted);
      if (said?.t !== "wait" || typeof said.secret !== "string" || !mayWait || await sha256(said.secret) !== room) return this.#end(socket, CLOSE.refused);
      for (const old of this.#all("host")) this.#end(old, CLOSE.replaced);
      socket.serializeAttachment({ role: "host" });
      socket.send('{"t":"waiting"}');
    } else if (role === "host") this.#end(socket, CLOSE.broken);
  }
  webSocketClose(socket) { this.#left(socket); }
  webSocketError(socket) { this.#left(socket); }
  #left(socket) {
    const { role, line } = socket.deserializeAttachment() ?? {};
    this.#end(socket, CLOSE.ended);
    const other = role === "caller" ? this.#on(line, "answerer") : role === "answerer" ? this.#on(line, "caller") : null;
    if (other) this.#over(other);
  }
}
