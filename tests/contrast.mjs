// SPDX-License-Identifier: BSD-2-Clause
// Checks the contrast of the text in the head of a table of the docs site
// (docs/site/site.css) in a headless Chromium. It adds a table to the
// first .prose of the page whose head has a code word, a link, a code word
// in a link, and bold text, then for the theme light and the theme dark
// computes the contrast of each against the background behind it, as
// WCAG 2.2 defines it. Each must be 4.5 to 1 or more.
// It drives the browser through the DevTools protocol on a pipe
// (--remote-debugging-pipe): each JSON message ends with a zero byte.
// Use: node tests/contrast.mjs <browser> <profile dir> <url>
// Exit status: 0 pass, 1 fail.
import { spawn } from "node:child_process";

const [browser, profile, url] = process.argv.slice(2);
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
const timer = setTimeout(() => { console.log("FAIL: contrast: timeout"); child.kill(); process.exit(1); }, 60000);

const target = await send("Target.createTarget", { url: "about:blank" });
const session = (await send("Target.attachToTarget", { targetId: target.result.targetId, flatten: true })).result.sessionId;
const run = async (expression) => (await send("Runtime.evaluate", { expression, returnByValue: true, awaitPromise: true }, session)).result.result.value;
await send("Page.enable", {}, session);
await send("Page.navigate", { url }, session);
await sleep(2000);

// The contrast of each item in a theme: [name, ratio]. A color is
// rgb(), rgba(), or color(srgb R G B / A); a background with alpha is
// laid on the background of its parent.
const measure = (theme) => run(`(() => {
  document.documentElement.setAttribute("data-theme", ${JSON.stringify(theme)});
  const prose = document.querySelector(".prose");
  if (!prose) return null;
  let t = document.getElementById("contrast-check");
  if (!t) {
    t = document.createElement("table");
    t.id = "contrast-check";
    t.innerHTML = '<thead><tr><th><code>ZTK_RENDERER</code></th><th><a href="#">link</a></th><th><a href="#"><code>linked</code></a></th><th><strong>bold</strong></th><th>plain</th></tr></thead><tbody><tr><td>1</td><td>2</td><td>3</td><td>4</td><td>5</td></tr></tbody>';
    prose.appendChild(t);
  }
  const parse = (c) => {
    let m = c.match(/^rgba?\\(([^)]*)\\)/);
    if (m) { const v = m[1].split(/[ ,\\/]+/).filter(Boolean).map(Number); return [v[0], v[1], v[2], v.length > 3 ? v[3] : 1]; }
    m = c.match(/^color\\(srgb ([^)]*)\\)/);
    if (m) { const v = m[1].split(/[ \\/]+/).filter(Boolean).map(Number); return [v[0] * 255, v[1] * 255, v[2] * 255, v.length > 3 ? v[3] : 1]; }
    return [0, 0, 0, 0];
  };
  const over = (top, under) => top.slice(0, 3).map((x, i) => x * top[3] + under[i] * (1 - top[3])).concat(1);
  const behind = (el) => {
    const layers = [];
    for (let e = el; e; e = e.parentElement) layers.push(parse(getComputedStyle(e).backgroundColor));
    let bg = [255, 255, 255, 1];
    for (const l of layers.reverse()) bg = over(l, bg);
    return bg;
  };
  const lum = (c) => { const [r, g, b] = c.slice(0, 3).map((x) => { x /= 255; return x <= 0.04045 ? x / 12.92 : ((x + 0.055) / 1.055) ** 2.4; }); return 0.2126 * r + 0.7152 * g + 0.0722 * b; };
  const ratio = (a, b) => { const [x, y] = [lum(a), lum(b)].sort((p, q) => q - p); return (x + 0.05) / (y + 0.05); };
  const items = [["code", "th > code"], ["link", "th > a"], ["code in a link", "th > a > code"], ["bold", "th > strong"], ["plain", "th:last-child"]];
  return items.map(([name, sel]) => {
    const el = t.querySelector(sel);
    const bg = behind(el);
    return [name, Math.round(ratio(over(parse(getComputedStyle(el).color), bg), bg) * 100) / 100];
  });
})()`);

let fail = 0;
for (const theme of ["light", "dark"]) {
  const got = await measure(theme);
  if (!got) { console.log(`FAIL: contrast: the page ${url} has no .prose`); fail = 1; break; }
  for (const [name, r] of got) {
    if (r < 4.5) { console.log(`FAIL: contrast ${theme}: ${name} in a table head is ${r} to 1, under 4.5`); fail = 1; }
  }
  if (!fail) console.log(`ok: contrast ${theme}: the text of a table head is 4.5 to 1 or more (${got.map(([n, r]) => `${n} ${r}`).join(", ")})`);
}
clearTimeout(timer);
child.kill();
process.exit(fail);
