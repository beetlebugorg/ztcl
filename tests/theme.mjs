// SPDX-License-Identifier: BSD-2-Clause
// Checks the color theme of the docs site (docs/site/theme.js) in a
// headless Chromium with a light system scheme. It saves the theme "dark"
// in localStorage, loads the page again, and checks three things: the
// background of the body is dark, each <picture> with a dark source picks
// its dark source, and the button of the header says "Dark". It then
// clicks the button (Dark to Auto) and checks that the page is light again.
// It drives the browser through the DevTools protocol on a pipe
// (--remote-debugging-pipe): each JSON message ends with a zero byte.
// Use: node tests/theme.mjs <browser> <profile dir> <url>
// Exit status: 0 pass, 1 fail.
import { spawn } from "node:child_process";

const [browser, profile, url] = process.argv.slice(2);
const child = spawn(browser, [
  "--headless=new", "--no-sandbox", "--remote-debugging-pipe", `--user-data-dir=${profile}`,
  "--no-first-run", "--no-default-browser-check", "--blink-settings=preferredColorScheme=1", "about:blank",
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
const timer = setTimeout(() => { console.log("FAIL: theme: timeout"); child.kill(); process.exit(1); }, 60000);

const target = await send("Target.createTarget", { url: "about:blank" });
const session = (await send("Target.attachToTarget", { targetId: target.result.targetId, flatten: true })).result.sessionId;
const run = async (expression) => (await send("Runtime.evaluate", { expression, returnByValue: true, awaitPromise: true }, session)).result.result.value;
await send("Page.enable", {}, session);
await send("Page.navigate", { url }, session);
await sleep(1500);
await run(`localStorage.setItem("beetlebug-theme", "dark")`);
await send("Page.navigate", { url }, session);
await sleep(2500);

// The state of the page: the lightness of the body background (0 to 255),
// the pictures with a dark source and the count of them that show a light
// picture, and the text of the button.
const state = () => run(`(() => {
  const [r, g, b] = getComputedStyle(document.body).backgroundColor.match(/\\d+/g).map(Number);
  const pics = [...document.querySelectorAll("picture")].filter((p) => p.querySelector('source[srcset*="-dark."]'));
  // A lazy picture has no currentSrc yet: the media of its dark source decides.
  const light = pics.filter((p) => !matchMedia(p.querySelector('source[srcset*="-dark."]').media).matches);
  const button = document.querySelector(".theme-toggle");
  return { bg: Math.round(0.3 * r + 0.59 * g + 0.11 * b), pics: pics.length, light: light.length, button: button ? button.querySelector(".tt-text").textContent : null };
})()`);

let fail = 0;
const dark = await state();
if (dark.bg > 80) { console.log(`FAIL: theme dark: the background is light (${dark.bg})`); fail = 1; }
if (dark.light > 0) { console.log(`FAIL: theme dark: ${dark.light} of ${dark.pics} pictures show the light picture`); fail = 1; }
if (dark.button !== "Dark") { console.log(`FAIL: theme dark: the button says ${dark.button}`); fail = 1; }
await run(`document.querySelector(".theme-toggle").click()`);
await sleep(1500);
const auto = await state();
if (auto.bg < 160) { console.log(`FAIL: theme auto: the background is dark on a light system (${auto.bg})`); fail = 1; }
if (auto.pics && auto.light !== auto.pics) { console.log(`FAIL: theme auto: ${auto.pics - auto.light} of ${auto.pics} pictures show the dark picture`); fail = 1; }
if (await run(`localStorage.getItem("beetlebug-theme")`) !== null) { console.log("FAIL: theme auto: the choice stays in localStorage"); fail = 1; }
if (!fail) console.log(`ok: the theme Dark gives a dark page and ${dark.pics} dark pictures on a light system, and Auto gives the light page again`);
clearTimeout(timer);
child.kill();
process.exit(fail);
