// The meeting point on this computer only, to try things out: node local.js [port] [key]. Prints its address.
import { fileURLToPath } from "node:url";
import { convertV4MiniflareOptions, Miniflare } from "miniflare";

const here = fileURLToPath(new URL("./", import.meta.url));
export async function start({ port = 0, key = "" } = {}) {
  const place = new Miniflare(convertV4MiniflareOptions({
    modules: true, modulesRoot: here, scriptPath: `${here}src/worker.js`, compatibilityDate: "2026-09-01", host: "127.0.0.1", port, cf: false,
    durableObjects: { ROOMS: { className: "Room", useSQLite: true } }, bindings: { KEY: key },
  }));
  const url = await place.ready;
  return { url: `ws://127.0.0.1:${url.port}`, stop: () => place.dispose() };
}
if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const { url, stop } = await start({ port: Number(process.argv[2] ?? 0), key: process.argv[3] });
  console.log(`meeting point ${url}`);
  for (const signal of ["SIGINT", "SIGTERM"]) process.once(signal, () => stop().then(() => process.exit(0)));
}
