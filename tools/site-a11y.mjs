// Checks the accessibility of the pages of the built site in a headless
// Chromium (ztcl#1197), against WCAG 2.2 level AA:
//
// - The contrast of each visible text with the background behind it, in
//   the light and in the dark theme: 4.5 to 1, or 3 to 1 for large text
//   (24 px, or 18.66 px and bold). The background is the composite of
//   the background colors of the element and its ancestors; text over an
//   image or a gradient is left out, as no color is known there.
// - A name for each control: the accessibility tree of Chromium gives
//   the computed name of each link, button, field, tab, and so on.
// - The language of the page (`<html lang>`), and an `alt` on each image.
//
// The contrast check reads the text nodes, so it leaves out the value and
// the placeholder of a field.
//
// It reports two more things that do not fail the check: a heading that
// skips a level, and a page that needs a horizontal scroll at a width of
// 320 CSS pixels (the reflow of a zoom of 400 percent).
//
//   python3 tools/build-docs.py site
//   node tools/site-a11y.mjs site /usr/bin/chromium [page ...]
//
// With no page, it checks each page of the site. A fault prints once,
// with the count of the pages that have it and the first page. The exit
// code is 1 when a check fails.
//
// The browser reads the messages of the DevTools protocol on fd 3 and
// writes on fd 4 (--remote-debugging-pipe). Each message ends with a
// zero byte.
//
// ztcl and ztk have the same copy of this file: a change goes to both.
// SPDX-License-Identifier: BSD-2-Clause
import { spawn } from "node:child_process";
import fs from "node:fs";
import http from "node:http";
import { tmpdir } from "node:os";
import path from "node:path";

const [siteArg, browserArg, ...only] = process.argv.slice(2);
const site = path.resolve(siteArg || "site");
const browser = browserArg || process.env.CHROME || "/usr/bin/chromium";

// The pages: each index.html of the site, as the path of its folder.
const pages = [];
const walk = (dir, rel) => {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    if (e.isDirectory()) walk(path.join(dir, e.name), `${rel}${e.name}/`);
    else if (e.name === "index.html") pages.push(rel);
  }
};
if (only.length) pages.push(...only.map((p) => p.replace(/^\/+/, "").replace(/\/?$/, "/").replace(/^\/$/, "")));
else walk(site, "");
// A page that moved is a stub with a refresh to its new place, which can
// be off the site (GitHub). The check leaves it out: its target is a
// page of the site on its own, or not ours.
const moved = (p) => {
  const f = path.join(site, p, "index.html");
  if (!fs.existsSync(f)) {
    console.error(`site-a11y: no page ${f}`);
    process.exit(2);
  }
  return /<meta http-equiv="refresh"/i.test(fs.readFileSync(f, "utf8"));
};
pages.splice(0, pages.length, ...pages.filter((p) => !moved(p)));
pages.sort();

const TYPES = { ".html": "text/html", ".mjs": "text/javascript", ".js": "text/javascript", ".css": "text/css", ".wasm": "application/wasm", ".svg": "image/svg+xml", ".ttf": "font/ttf", ".woff2": "font/woff2", ".png": "image/png", ".jpg": "image/jpeg", ".webp": "image/webp", ".json": "application/json", ".txt": "text/plain" };
const server = http.createServer((req, res) => {
  let p = decodeURIComponent(new URL(req.url, "http://x").pathname);
  if (p.endsWith("/")) p += "index.html";
  const f = path.join(site, p);
  if (!f.startsWith(site) || !fs.existsSync(f) || fs.statSync(f).isDirectory()) {
    res.writeHead(404).end();
    return;
  }
  res.writeHead(200, { "Content-Type": TYPES[path.extname(f)] || "application/octet-stream" });
  res.end(fs.readFileSync(f));
});
await new Promise((r) => server.listen(0, "127.0.0.1", r));
const base = `http://127.0.0.1:${server.address().port}/`;

const profile = fs.mkdtempSync(path.join(tmpdir(), "site-a11y-"));
const child = spawn(browser, ["--headless=new", "--no-sandbox", "--remote-debugging-pipe", `--user-data-dir=${profile}`, "--no-first-run", "--hide-scrollbars", "about:blank"], { stdio: ["ignore", "ignore", "ignore", "pipe", "pipe"] });
let next = 1;
const waiting = new Map();
let buf = Buffer.alloc(0);
child.stdio[4].on("data", (chunk) => {
  buf = Buffer.concat([buf, chunk]);
  let end;
  while ((end = buf.indexOf(0)) >= 0) {
    const msg = JSON.parse(buf.subarray(0, end).toString("utf8"));
    buf = buf.subarray(end + 1);
    if (msg.id && waiting.has(msg.id)) {
      waiting.get(msg.id)(msg);
      waiting.delete(msg.id);
    }
  }
});
let session;
// A call that gets no answer in 30 s fails, so one page that hangs
// does not stop the check.
const send = (method, params = {}) =>
  new Promise((res, rej) => {
    const id = next++;
    const timer = setTimeout(() => {
      waiting.delete(id);
      rej(new Error(`${method}: no answer in 30 s`));
    }, 30000);
    waiting.set(id, (msg) => {
      clearTimeout(timer);
      res(msg);
    });
    child.stdio[3].write(JSON.stringify({ id, method, params, ...(session ? { sessionId: session } : {}) }) + "\0");
  });
const evalJS = async (expr) => {
  const r = await send("Runtime.evaluate", { expression: expr, awaitPromise: true, returnByValue: true });
  if (r.result?.exceptionDetails) throw new Error(r.result.exceptionDetails.exception?.description ?? r.result.exceptionDetails.text);
  return r.result?.result?.value;
};
const pause = (ms) => new Promise((r) => setTimeout(r, ms));
const done = (code) => {
  server.close();
  const finish = () => {
    try {
      fs.rmSync(profile, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 });
    } catch {}
    process.exit(code);
  };
  child.once("exit", finish);
  setTimeout(finish, 5000);
  child.kill();
};
setTimeout(() => {
  console.log("FAIL: timeout");
  done(1);
}, 3600000);

// The checks in the page. It gives a list of faults: {kind, key, detail}.
// The key groups one fault over the pages: the place of the element and
// its colors.
const PAGE_CHECK = String.raw`(() => {
  const out = [];
  const parse = (s) => {
    const m = s.match(/rgba?\(([^)]+)\)/);
    if (!m) return null;
    const p = m[1].split(/[ ,\/]+/).filter(Boolean).map(Number);
    return { r: p[0], g: p[1], b: p[2], a: p.length > 3 ? p[3] : 1 };
  };
  const over = (top, bottom) => ({
    r: top.r * top.a + bottom.r * (1 - top.a),
    g: top.g * top.a + bottom.g * (1 - top.a),
    b: top.b * top.a + bottom.b * (1 - top.a),
    a: 1,
  });
  const lum = (c) => {
    const f = (v) => { v /= 255; return v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4); };
    return 0.2126 * f(c.r) + 0.7152 * f(c.g) + 0.0722 * f(c.b);
  };
  const ratio = (a, b) => { const x = lum(a), y = lum(b); return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05); };
  const hex = (c) => "#" + [c.r, c.g, c.b].map((v) => Math.round(v).toString(16).padStart(2, "0")).join("");
  // The background behind an element: the colors of its ancestors from the
  // root down, each over the one below. Null over an image or a gradient.
  const backdrop = (el) => {
    const chain = [];
    for (let e = el; e; e = e.parentElement) chain.push(e);
    // The canvas is white; the chain has <html> and <body> on it.
    let bg = { r: 255, g: 255, b: 255, a: 1 };
    for (const e of chain.reverse()) {
      const s = getComputedStyle(e);
      if (s.backgroundImage !== "none" && e !== document.documentElement && e !== document.body) return null;
      const c = parse(s.backgroundColor);
      if (c && c.a > 0) bg = over(c, bg);
    }
    return bg;
  };
  const where = (el) => {
    const parts = [];
    for (let e = el; e && e !== document.body && parts.length < 3; e = e.parentElement) {
      let p = e.tagName.toLowerCase();
      if (e.id) p += "#" + e.id;
      else if (e.classList.length) p += "." + [...e.classList].slice(0, 2).join(".");
      parts.unshift(p);
    }
    return parts.join(" > ");
  };
  const seen = new Set();
  const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
  for (let n = walker.nextNode(); n; n = walker.nextNode()) {
    if (!n.data.trim()) continue;
    const el = n.parentElement;
    if (!el || seen.has(el)) continue;
    seen.add(el);
    if (el.closest("[aria-hidden=true], canvas, svg, noscript, template")) continue;
    const s = getComputedStyle(el);
    if (s.visibility !== "visible" || s.display === "none") continue;
    const rects = el.getClientRects();
    if (!rects.length || (rects[0].width < 1 && rects[0].height < 1)) continue;
    // A clipped text for screen readers only has no contrast to see.
    if (rects[0].width <= 1 || rects[0].height <= 1) continue;
    // WCAG leaves out the text of a disabled control.
    if (el.closest(":disabled")) continue;
    let opacity = 1;
    for (let e = el; e; e = e.parentElement) opacity *= Number(getComputedStyle(e).opacity);
    if (opacity < 0.1) continue;
    const fg0 = parse(s.color);
    const bg = backdrop(el);
    if (!fg0 || !bg) continue;
    const fg = over({ ...fg0, a: fg0.a * opacity }, bg);
    const size = parseFloat(s.fontSize);
    const bold = Number(s.fontWeight) >= 700;
    const large = size >= 24 || (size >= 18.66 && bold);
    const need = large ? 3 : 4.5;
    const r = ratio(fg, bg);
    if (r + 0.005 < need) {
      out.push({ kind: "contrast", key: where(el) + " " + hex(fg) + " on " + hex(bg), detail: r.toFixed(2) + " (needs " + need + ") " + JSON.stringify(n.data.trim().slice(0, 40)) });
    }
  }
  if (!document.documentElement.lang) out.push({ kind: "lang", key: "html", detail: "no lang" });
  for (const img of document.querySelectorAll("img:not([alt])")) out.push({ kind: "alt", key: where(img), detail: img.getAttribute("src") });
  let last = 0, h1 = 0;
  for (const h of document.querySelectorAll("h1, h2, h3, h4, h5, h6")) {
    if (h.closest("[hidden], [aria-hidden=true]")) continue;
    const lv = Number(h.tagName[1]);
    if (lv === 1) h1++;
    if (last && lv > last + 1) out.push({ kind: "heading", key: "h" + last + " to h" + lv, detail: JSON.stringify(h.textContent.trim().slice(0, 40)) });
    last = lv;
  }
  if (h1 !== 1) out.push({ kind: "heading", key: h1 + " h1", detail: "" });
  return out;
})()`;

// The roles of the controls that need a name.
const CONTROLS = new Set(["link", "button", "checkbox", "radio", "textbox", "searchbox", "combobox", "listbox", "slider", "spinbutton", "switch", "tab", "menuitem", "menuitemcheckbox", "menuitemradio", "treeitem", "option"]);

const { result: { targetId } } = await send("Target.createTarget", { url: "about:blank" });
session = (await send("Target.attachToTarget", { targetId, flatten: true })).result.sessionId;
await send("Runtime.enable");
await send("Page.enable");
await send("DOM.enable");
await send("Accessibility.enable");

const faults = new Map();
const note = (kind, key, page, scheme, detail) => {
  const id = `${kind}\t${key}`;
  const f = faults.get(id) ?? { kind, key, pages: new Set(), schemes: new Set(), first: page, detail };
  f.pages.add(page);
  f.schemes.add(scheme);
  faults.set(id, f);
};

const load = async (page) => {
  await send("Page.navigate", { url: base + page });
  // The document of the page, not the one before it: that one can still
  // say "complete" before the navigation commits, and the new one can
  // have no body yet.
  const want = JSON.stringify(new URL(base + page).pathname);
  let ready = false;
  for (let i = 0; i < 100 && !ready; i++) {
    await pause(50);
    ready = (await evalJS(`location.pathname === ${want} && document.readyState === "complete" && !!document.body`).catch(() => false)) === true;
  }
  // After 5 s the page counts as one that did not answer.
  if (!ready) throw new Error("the page did not load in 5 s");
  // The fonts, for at most 3 s: a font that never loads does not stop the page.
  await evalJS("Promise.race([document.fonts.ready, new Promise((r) => setTimeout(r, 3000))]).then(() => 1)").catch(() => 0);
  // Each image loads now, also a lazy one below the fold, for at most 5 s.
  await evalJS(`Promise.race([Promise.all([...document.images].map((i) => { i.loading = "eager"; return i.decode().catch(() => 0); })), new Promise((r) => setTimeout(r, 5000))]).then(() => 1)`).catch(() => 0);
};

const t0 = Date.now();
const checkOne = async (page, scheme) => {
  {
    await send("Emulation.setEmulatedMedia", { features: [{ name: "prefers-color-scheme", value: scheme }, { name: "prefers-reduced-motion", value: "reduce" }] });
    await send("Emulation.setDeviceMetricsOverride", { width: 1280, height: 900, deviceScaleFactor: 1, mobile: false });
    await load(page);
    // The choice of the theme button stays in localStorage: follow the scheme.
    await evalJS(`document.documentElement.setAttribute("data-theme", "${scheme}")`);
    for (const f of await evalJS(PAGE_CHECK)) {
      if (scheme === "dark" && f.kind !== "contrast") continue;
      note(f.kind, f.key, page, scheme, f.detail);
    }
    if (scheme === "dark") return;
    // The names of the controls, from the accessibility tree.
    // Chromium updates the tree some time after an image loads, so a
    // control with no name gets a second look after a pause.
    const nameless = async () => ((await send("Accessibility.getFullAXTree")).result?.nodes ?? [])
      .filter((n) => !n.ignored && CONTROLS.has(n.role?.value) && !(n.name?.value ?? "").trim());
    let missing = await nameless();
    if (missing.length) {
      await pause(1500);
      missing = await nameless();
    }
    for (const n of missing) {
      let what = n.role.value;
      if (n.backendDOMNodeId) {
        const d = await send("DOM.describeNode", { backendNodeId: n.backendDOMNodeId });
        const node = d.result?.node;
        if (node) {
          const a = node.attributes ?? [];
          const attr = (k) => { const i = a.indexOf(k); return i >= 0 ? a[i + 1] : null; };
          what += ` <${node.localName}${attr("id") ? "#" + attr("id") : ""}${attr("class") ? "." + attr("class").split(/\s+/).slice(0, 2).join(".") : ""}>`;
          if (attr("href")) what += ` href=${attr("href")}`;
        }
      }
      note("name", what, page, scheme, "no name");
    }
    // The reflow at 320 CSS pixels: a page that needs a horizontal scroll.
    await send("Emulation.setDeviceMetricsOverride", { width: 320, height: 640, deviceScaleFactor: 1, mobile: true });
    await pause(50);
    const wide = await evalJS(`(() => {
      const w = document.documentElement.clientWidth;
      if (document.documentElement.scrollWidth <= w + 1) return null;
      let worst = null;
      for (const e of document.body.querySelectorAll("*")) {
        const r = e.getBoundingClientRect();
        if (r.right <= w + 1 || e.closest("pre, table, .scroll, [style*=overflow]")) continue;
        let inScroll = false;
        for (let p = e.parentElement; p; p = p.parentElement) { const o = getComputedStyle(p).overflowX; if (o === "auto" || o === "scroll" || o === "hidden") { inScroll = true; break; } }
        if (inScroll) continue;
        if (!worst || r.right > worst.right) worst = { right: Math.round(r.right), tag: e.tagName.toLowerCase() + (e.className && typeof e.className === "string" ? "." + e.className.split(/\s+/)[0] : "") };
      }
      return worst;
    })()`);
    if (wide) note("reflow", wide.tag, page, "light", `${wide.right} px wide at 320`);
  }
};

// Each page in each scheme. A page that hangs is a fault, and the check
// goes on with the next one. A line on stderr every 100 pages shows the
// progress, and the end names the slowest pages.
const times = [];
for (const [i, page] of pages.entries()) {
  const start = Date.now();
  for (const scheme of ["light", "dark"]) {
    // A page can be between two documents when a check runs (the
    // playground loads its wasm and then changes the page), so a failed
    // page gets one more try before it is a fault.
    for (let attempt = 1; attempt <= 2; attempt++) {
      try {
        await checkOne(page, scheme);
        break;
      } catch (e) {
        await send("Page.navigate", { url: "about:blank" }).catch(() => 0);
        // One line: the first line of the error, with no stack.
        if (attempt === 2) note("timeout", String(e.message).split("\n")[0], page, scheme, "the page did not answer");
      }
    }
  }
  times.push([Date.now() - start, page]);
  if ((i + 1) % 100 === 0) console.error(`site-a11y: ${i + 1} of ${pages.length} pages, ${Math.round((Date.now() - t0) / 1000)} s`);
}
times.sort((a, b) => b[0] - a[0]);
console.error(`site-a11y: the slowest pages: ${times.slice(0, 5).map(([ms, p]) => `/${p} ${(ms / 1000).toFixed(1)} s`).join(", ")}`);

const FAIL = new Set(["contrast", "name", "lang", "alt", "timeout"]);
const list = [...faults.values()].sort((a, b) => a.kind.localeCompare(b.kind) || b.pages.size - a.pages.size);
let failed = 0;
for (const f of list) {
  const bad = FAIL.has(f.kind);
  if (bad) failed++;
  console.log(`${bad ? "FAIL" : "note"} ${f.kind}: ${f.key} [${[...f.schemes].join(",")}] ${f.detail}: ${f.pages.size} page(s), first /${f.first}`);
}
console.log(`${pages.length} pages, ${failed} faults, ${list.length - failed} notes, ${Math.round((Date.now() - t0) / 1000)} s`);
done(failed ? 1 : 0);
