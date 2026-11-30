// SPDX-License-Identifier: BSD-2-Clause
// Checks the fonts of the pages of the built site in a headless Chromium.
// It drives the browser through the DevTools protocol on a pipe
// (--remote-debugging-pipe): each JSON message ends with a zero byte.
//
// It opens each page at 1280x800. The body must use the font stack of
// the site (its first family is Inter), the Inter face must load (from
// the computer or from assets/fonts/), and no request to the same site
// may fail (a status of 400 or more, or a failed load). A request below
// /ztk/ goes to the other site (the live ztk windows of the Learn
// course), so the check ignores it.
//
// Use: node tests/pages.mjs <browser> <profile dir> <base URL> fonts PATH...
// Exit status: 0 pass, 1 fail.
import { spawn } from "node:child_process";

const [browser, profile, base, mode, ...rest] = process.argv.slice(2);
const child = spawn(browser, [
  "--headless=new", "--no-sandbox", "--remote-debugging-pipe", `--user-data-dir=${profile}`,
  "--no-first-run", "--no-default-browser-check", "--use-angle=swiftshader", "--enable-unsafe-swiftshader", "about:blank",
], { stdio: ["ignore", "ignore", "ignore", "pipe", "pipe"] });
let nextId = 1;
let buf = Buffer.alloc(0);
const waiting = new Map();
const failed = [];
const urls = new Map();
child.stdio[4].on("data", (chunk) => {
  buf = Buffer.concat([buf, chunk]);
  let end;
  while ((end = buf.indexOf(0)) >= 0) {
    const msg = JSON.parse(buf.subarray(0, end).toString("utf8"));
    buf = buf.subarray(end + 1);
    if (msg.id && waiting.has(msg.id)) { waiting.get(msg.id)(msg); waiting.delete(msg.id); }
    if (msg.method === "Network.requestWillBeSent") urls.set(msg.params.requestId, msg.params.request.url);
    if (msg.method === "Network.responseReceived" && msg.params.response.status >= 400) failed.push(`${msg.params.response.status} ${msg.params.response.url}`);
    if (msg.method === "Network.loadingFailed" && !msg.params.canceled) failed.push(`${msg.params.errorText} ${urls.get(msg.params.requestId)}`);
  }
});
const send = (method, params = {}, sessionId) => new Promise((done) => {
  const id = nextId++;
  waiting.set(id, done);
  child.stdio[3].write(JSON.stringify({ id, method, params, sessionId }) + "\0");
});
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));
const timer = setTimeout(() => { console.log("FAIL: pages: timeout"); child.kill(); process.exit(1); }, 3000000);

const target = await send("Target.createTarget", { url: "about:blank" });
const session = (await send("Target.attachToTarget", { targetId: target.result.targetId, flatten: true })).result.sessionId;
const run = async (expression) => (await send("Runtime.evaluate", { expression, returnByValue: true, awaitPromise: true }, session)).result.result?.value;
await send("Page.enable", {}, session);
await send("Network.enable", {}, session);
await send("Network.setCacheDisabled", { cacheDisabled: true }, session);
const size = (w, h) => send("Emulation.setDeviceMetricsOverride", { width: w, height: h, deviceScaleFactor: 1, mobile: w < 500 }, session);
const origin = new URL(base).origin;
const open = async (path, ready) => {
  failed.length = 0;
  await send("Page.navigate", { url: new URL(path, base).href }, session);
  for (let i = 0; i < 300; i++) {
    await sleep(100);
    if (await run(ready)) break;
  }
  await sleep(500);
  return failed.filter((f) => f.includes(origin) && !f.includes(`${origin}/ztk/`));
};
let fail = 0;

if (mode === "fonts") {
  await size(1280, 800);
  for (const path of rest) {
    const bad = await open(path, `document.readyState === "complete"`);
    const r = await run(`document.fonts.ready.then(() => ({
      font: getComputedStyle(document.body).fontFamily,
      inter: [...document.fonts].some((f) => f.family.replace(/"/g, "") === "Inter" && f.status === "loaded"),
    }))`);
    const first = r.font.split(",")[0].replace(/"/g, "").trim();
    const ok = first === "Inter" && r.inter && bad.length === 0;
    if (!ok) fail = 1;
    console.log(`${ok ? "ok" : "FAIL"} ${path}: body font ${first}${r.inter ? ", Inter loaded" : ", Inter not loaded"}${bad.length ? ", failed requests: " + bad.join("; ") : ""}`);
  }
}
clearTimeout(timer);
child.kill();
process.exit(fail);
