// SPDX-License-Identifier: BSD-2-Clause
// Checks the top bar of a built site (beetlebugorg/ztk#1874) in a headless Chromium,
// over the DevTools protocol, or in a headless Firefox, over WebDriver
// BiDi. From 1024 px, the brand, the search field, and the buttons are
// in one row of 60 px, in that order with no overlap, and the field
// (#site-q) is 360 to 640 px wide. From 721 to 1023 px, the field has a
// row of its own at the width of the bar. The bar of links under it has
// the same height at each width.
//
// Use: node tests/site-header.mjs chromium|firefox <browser> <profile dir> <url of a page of the site>
// Firefox needs the WebSocket of Node 22 or later.
import { spawn } from "node:child_process";

const [kind, browser, profile, url] = process.argv.slice(2);
const widths = [768, 900, 1024, 1280, 1440, 1920];
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let failed = 0;
const check = (ok, what) => {
  console.log(`${ok ? "ok" : "FAIL"} ${kind} ${what}`);
  if (!ok) failed++;
};

// The boxes of the parts of the bar, as [x, y, width, height].
const measure = `JSON.stringify((() => {
  const box = (s) => { const e = document.querySelector(s); if (!e) return null; const r = e.getBoundingClientRect(); return [r.x, r.y, r.width, r.height]; };
  return { field: box("#site-q"), form: box(".bb-wrap > form.search"), brand: box(".bb-brand"), end: box(".bb-end"), wrap: box(".bb-wrap"), links: box(".bb-links") };
})())`;

// One browser, with open(url, width, height) and evaluate(expr).
async function chromium() {
  const child = spawn(browser, ["--headless=new", "--no-sandbox", "--remote-debugging-pipe", `--user-data-dir=${profile}`,
    "--no-first-run", "--no-default-browser-check", "about:blank"], { stdio: ["ignore", "ignore", "ignore", "pipe", "pipe"] });
  let id = 0, session, buf = Buffer.alloc(0);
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
  const send = (method, params = {}) => new Promise((res) => {
    const n = ++id;
    waiting.set(n, res);
    child.stdio[3].write(JSON.stringify({ id: n, method, params, ...(session ? { sessionId: session } : {}) }) + "\0");
  });
  const t = await send("Target.createTarget", { url: "about:blank" });
  session = (await send("Target.attachToTarget", { targetId: t.result.targetId, flatten: true })).result.sessionId;
  await send("Page.enable");
  return {
    async open(u, w, h) {
      await send("Emulation.setDeviceMetricsOverride", { width: w, height: h, deviceScaleFactor: 1, mobile: false });
      await send("Page.navigate", { url: u });
      for (let i = 0; i < 100 && (await this.evaluate("document.readyState")) !== "complete"; i++) await sleep(100);
    },
    async evaluate(expr) {
      return (await send("Runtime.evaluate", { expression: expr, returnByValue: true, awaitPromise: true })).result?.result?.value;
    },
    close() { child.kill(); },
  };
}

async function firefox() {
  if (typeof WebSocket === "undefined") throw new Error("this Node has no WebSocket: use Node 22 or later");
  const port = 9300 + Math.floor(Math.random() * 500);
  const child = spawn(browser, ["--headless", "--no-remote", "--profile", profile, `--remote-debugging-port=${port}`, "about:blank"],
    { stdio: ["ignore", "ignore", "pipe"] });
  let log = "";
  await new Promise((res, rej) => {
    const t = setTimeout(() => rej(new Error("Firefox gave no WebDriver BiDi address")), 60000);
    child.stderr.on("data", (d) => { log += d; if (/WebDriver BiDi listening/.test(log)) { clearTimeout(t); res(); } });
  });
  const ws = new WebSocket(`ws://127.0.0.1:${port}/session`);
  await new Promise((res, rej) => { ws.onopen = res; ws.onerror = rej; });
  let id = 0;
  const waiting = new Map();
  ws.onmessage = (e) => {
    const msg = JSON.parse(e.data);
    if (msg.id && waiting.has(msg.id)) { waiting.get(msg.id)(msg); waiting.delete(msg.id); }
  };
  const send = (method, params = {}) => new Promise((res) => {
    const n = ++id;
    waiting.set(n, res);
    ws.send(JSON.stringify({ id: n, method, params }));
  });
  await send("session.new", { capabilities: {} });
  const context = (await send("browsingContext.getTree", {})).result.contexts[0].context;
  return {
    async open(u, w, h) {
      await send("browsingContext.setViewport", { context, viewport: { width: w, height: h } });
      await send("browsingContext.navigate", { context, url: u, wait: "complete" });
    },
    async evaluate(expr) {
      const r = await send("script.evaluate", { expression: expr, target: { context }, awaitPromise: true });
      return r.result?.result?.value;
    },
    close() { ws.close(); child.kill(); },
  };
}

const b = kind === "firefox" ? await firefox() : await chromium();
let linksH = null;
for (const w of widths) {
  await b.open(url, w, 800);
  await sleep(300);
  const m = JSON.parse((await b.evaluate(measure)) ?? "{}");
  const { field, form, brand, end, wrap, links } = m;
  if (!field || !form || !brand || !end || !wrap || !links) { check(false, `${w}: the bar has its parts ${JSON.stringify(m)}`); continue; }
  const fw = Math.round(field[2]);
  if (w >= 1024) {
    check(fw >= 360 && fw <= 640, `${w}: the field is ${fw} px wide, from 360 to 640`);
    check(Math.round(wrap[3]) === 60, `${w}: the top bar is one row of 60 px (${Math.round(wrap[3])})`);
    check(brand[0] + brand[2] <= form[0] + 0.5 && form[0] + form[2] <= end[0] + 0.5, `${w}: the brand, the field, and the buttons, with no overlap`);
    check(form[1] < 60 && end[1] < 60, `${w}: the field and the buttons are in the first row`);
  } else {
    check(form[1] >= 60, `${w}: the field has a row of its own`);
    check(Math.abs(form[2] - (wrap[2] - 48)) <= 1, `${w}: the field has the width of the bar (${fw})`);
  }
  if (linksH === null) linksH = Math.round(links[3]);
  check(Math.round(links[3]) === linksH, `${w}: the bar of links is ${Math.round(links[3])} px high`);
}
b.close();
console.log(failed ? `site-header ${kind}: ${failed} failed` : `site-header ${kind}: ok`);
process.exit(failed ? 1 : 0);
