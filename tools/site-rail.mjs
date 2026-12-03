// SPDX-License-Identifier: BSD-2-Clause
// Checks the left rail of the built site on the pages of the command
// reference, in a headless Chromium (ztk#815, ztcl#1287). It drives the browser
// through the DevTools protocol on a pipe (--remote-debugging-pipe):
// each JSON message ends with a zero byte.
//
// It opens a guide page and opens one more group of the rail, then
// opens the page of a command of the reference and follows its Next
// link. On each page of the reference:
// - the group Command reference is open;
// - the entry of the command of the page is the current entry, and it
//   is inside the visible part of the rail;
// - the group that the reader opened is still open;
// - the page has the links Previous or Next, and the link to the index.
// A move to the next command keeps the scroll place of the rail when
// the new entry is already in view.
//
// Use: node tools/site-rail.mjs <browser> <profile dir> <base URL>
//      (base URL: the root of the built site, served over HTTP)
// Exit status: 0 pass, 1 fail.
import { spawn } from "node:child_process";

const [browser, profile, base] = process.argv.slice(2);
if (!base) { console.log("use: node tools/site-rail.mjs <browser> <profile dir> <base URL>"); process.exit(1); }
const child = spawn(browser, [
  "--headless=new", "--no-sandbox", "--remote-debugging-pipe", `--user-data-dir=${profile}`,
  "--no-first-run", "--no-default-browser-check", "about:blank",
], { stdio: ["ignore", "ignore", "ignore", "pipe", "pipe"] });
let nextId = 1;
let buf = Buffer.alloc(0);
const waiting = new Map();
child.stdio[4].on("data", (chunk) => {
  buf = Buffer.concat([buf, chunk]);
  let end;
  while ((end = buf.indexOf(0)) >= 0) {
    const msg = JSON.parse(buf.subarray(0, end).toString("utf8"));
    buf = buf.subarray(end + 1);
    if (msg.id && waiting.has(msg.id)) { waiting.get(msg.id)(msg); waiting.delete(msg.id); }
  }
});
const send = (method, params = {}, sessionId) => new Promise((done) => {
  const id = nextId++;
  waiting.set(id, done);
  child.stdio[3].write(JSON.stringify({ id, method, params, sessionId }) + "\0");
});
const sleep = (ms) => new Promise((done) => setTimeout(done, ms));
const timer = setTimeout(() => { console.log("FAIL: rail: timeout"); child.kill(); process.exit(1); }, 120000);

const target = await send("Target.createTarget", { url: "about:blank" });
const session = (await send("Target.attachToTarget", { targetId: target.result.targetId, flatten: true })).result.sessionId;
const run = async (expression) => (await send("Runtime.evaluate", { expression, returnByValue: true, awaitPromise: true }, session)).result.result?.value;
await send("Page.enable", {}, session);
await send("Emulation.setDeviceMetricsOverride", { width: 1280, height: 800, deviceScaleFactor: 1, mobile: false }, session);
const loaded = async () => {
  for (let i = 0; i < 100; i++) {
    await sleep(100);
    if (await run("document.readyState === 'complete' && !!document.querySelector('.sidebar')")) break;
  }
  await sleep(200);
};
const go = async (url) => { await send("Page.navigate", { url: new URL(url, base).href }, session); await loaded(); };
let fail = 0;
const check = (ok, what) => { if (!ok) { fail++; console.log(`FAIL: rail: ${what}`); } };

// A guide page: the reader opens one more group of the rail.
await go("overview/");
const opened = await run(`(() => {
  const d = [...document.querySelectorAll(".sidebar details")].find((d) => !d.open && !/reference/i.test(d.querySelector("summary").textContent));
  if (!d) return "";
  d.querySelector("summary").click();
  return d.querySelector("summary").textContent;
})()`);
check(opened, "no closed group to open on overview/");

// The state of a page of the reference.
const state = () => run(`(() => {
  const s = document.querySelector(".sidebar"), sr = s.getBoundingClientRect();
  const cur = s.querySelector("a.cmd[aria-current]");
  const cr = cur && cur.getBoundingClientRect();
  const group = [...s.querySelectorAll("details")].find((d) => d.querySelector("a.cmd"));
  const other = [...s.querySelectorAll("details")].find((d) => d.querySelector("summary").textContent === ${JSON.stringify(opened)});
  return {
    path: location.pathname, refOpen: !!group && group.open, current: cur ? cur.getAttribute("href") : "",
    inView: !!cr && cr.top >= sr.top && cr.bottom <= sr.bottom, otherOpen: !!other && other.open,
    next: (document.querySelector(".pager .next") || {}).href || "", index: !!document.querySelector(".pager .up"),
    scroll: s.scrollTop,
  };
})()`);

await go("reference/");
const first = await run(`(document.querySelector(".sidebar a.cmd:nth-of-type(5)") || {}).href || ""`);
check(first, "the rail of reference/ has no entries of commands");
await go(first);
let a = await state();
for (const [k, what] of [["refOpen", "the group Command reference is closed"], ["current", "no current command"], ["inView", "the current command is not in view"], ["otherOpen", `the group ${opened} closed`], ["index", "no link to the index"]]) check(a[k], `${a.path}: ${what}`);
check(a.next, `${a.path}: no Next link`);
await go(a.next);
const b = await state();
for (const [k, what] of [["refOpen", "the group Command reference is closed"], ["current", "no current command"], ["inView", "the current command is not in view"], ["otherOpen", `the group ${opened} closed`], ["index", "no link to the index"]]) check(b[k], `${b.path}: ${what}`);
check(b.path !== a.path, "Next did not change the page");
check(Math.abs(b.scroll - a.scroll) < 80, `${b.path}: the rail jumped from ${a.scroll} to ${b.scroll}`);
console.log(fail ? `rail: ${fail} failed` : `rail: ok (${a.path} → ${b.path})`);
clearTimeout(timer);
child.kill();
process.exit(fail ? 1 : 0);
