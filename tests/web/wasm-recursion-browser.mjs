// A script that calls itself with no end gives an error in a browser, on the
// page and in a worker, and the next script runs. A worker has a smaller stack
// than a page and than Node.js, so wasm-recursion.mjs cannot test it. Run
// `zig build wasm wasm-threads` first, and `wasm-aot` for `aot`.
//
//   node tests/web/wasm-recursion-browser.mjs [aot]
//
// With `aot` it runs the compiled procs of `ztcl compile --wasm`.
// tests/web/browser.mjs has the variables that name the browser.
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { launch, serve } from "./browser.mjs";
import { kinds } from "./recursion-kinds.mjs";

const aot = process.argv[2] === "aot";
const work = fs.mkdtempSync(path.join(os.tmpdir(), "ztcl-recursion-"));
const site = path.join(work, "site");
fs.mkdirSync(site);
const copy = (from, ...names) => names.forEach((n) => fs.copyFileSync(path.join(from, n), path.join(site, n)));

// V8 optimizes the code after some turns, which changes its frames.
const turns = (script) => `proc run {} {uplevel #0 {${script}}}\nfor {set turn 0} {$turn < 40} {incr turn} {catch run m}\nset m`;

// `threads` is the first interpreter of ThreadInterp, and `thread` is one that a
// script makes. Each one gives a list of {name, said, next}. The page runs them.
async function normal(kinds, where) {
  const { Interp, WorkerInterp } = await import("./ztcl.mjs");
  const { ThreadInterp } = await import("./ztcl-threads.mjs");
  const make = {
    page: () => Interp.create("ztcl.wasm"),
    worker: () => new WorkerInterp("ztcl.wasm"),
    threads: () => ThreadInterp.create({ allow: ["thread"] }),
    thread: () => ThreadInterp.create({ allow: ["thread"] }),
  }[where];
  const out = [];
  for (const [name, script] of Object.entries(kinds)) {
    const it = await make();
    let said, next;
    try {
      if (where === "thread") await it.eval("set id [thread::create -joinable {thread::wait}]");
      const r = await it.eval(where === "thread" ? `thread::send $id {${script}}` : script);
      said = r.result;
      next = (await it.eval(where === "thread" ? "thread::send $id {expr {6 * 7}}" : "expr {6 * 7}")).result;
    } catch (e) {
      said = `${e.name}: ${e.message}`;
    }
    (it.stop ?? it.close)?.call(it);
    out.push({ name, said, next });
  }
  return out;
}

const compiled = `const run = async (names) => {
  const out = [];
  for (const [name, text] of names) {
    const { exports: x } = await WebAssembly.instantiate(await WebAssembly.compile(await (await fetch(name + ".wasm")).arrayBuffer()), {});
    const h = x.ztcl_new();
    if (typeof WorkerGlobalScope === "undefined") x.ztcl_on_page(h);
    const evaluate = (t) => {
      const s = new TextEncoder().encode(t);
      const p = x.ztcl_alloc(s.length);
      new Uint8Array(x.memory.buffer, p, s.length).set(s);
      x.ztcl_eval(h, p, s.length);
      return new TextDecoder().decode(new Uint8Array(x.memory.buffer, x.ztcl_result_ptr(h), x.ztcl_result_len(h)));
    };
    let said, next;
    try {
      said = evaluate(text);
      if (!x.ztcl_aot_stat(0)) said = "no compiled proc ran";
      next = evaluate("expr {6 * 7}");
    } catch (e) {
      said = e.name + ": " + e.message;
    }
    out.push({ name, said, next });
  }
  return out;
};
if (typeof WorkerGlobalScope !== "undefined") onmessage = async (e) => postMessage(await run(e.data));
`;

let failed = 0;
function report(what, results) {
  const bad = results.filter((r) => !/too many nested evaluations/.test(r.said) || r.next !== "42");
  failed += bad.length;
  for (const r of bad) console.log(`FAIL ${what}, ${r.name}: ${String(r.said).slice(0, 200)}; the next script: ${r.next}`);
  if (!bad.length) console.log(`ok ${what}: ${results.length} kinds give an error`);
}

const servers = [];
let browser = null;
try {
  fs.writeFileSync(path.join(site, "index.html"), "<!doctype html><title>ztcl recursion</title>");
  const list = [];
  if (aot) {
    const { compileApp, runIn } = await import("./wasm-aot.mjs");
    const base = await WebAssembly.compile(fs.readFileSync("zig-out/lib/ztcl-aot.wasm"));
    for (const [name, script] of Object.entries(kinds)) {
      const file = path.join(work, "script.tcl");
      fs.writeFileSync(file, turns(script));
      const { record } = await runIn(base, turns(script), { record: true, nativeLimit: 0 });
      fs.renameSync(compileApp(file, record, work).app, path.join(site, `${name}.wasm`));
      list.push([name, turns(script)]);
    }
    fs.writeFileSync(path.join(site, "run.js"), compiled);
  } else {
    copy("web", ...fs.readdirSync("web").filter((f) => f.endsWith(".mjs")));
    copy("zig-out/lib", "ztcl.wasm", "ztcl-threads.wasm", "ztcl-async.wasm");
  }
  browser = await launch(work);
  const open = async (isolate) => {
    const page = await browser.newPage();
    await page.goto(`${await serve(site, isolate, servers)}/index.html`);
    return page;
  };
  if (aot) {
    const page = await open(false);
    await page.addScriptTag({ url: "run.js" });
    report("compiled, on a page", await page.evaluate((l) => run(l), list));
    report("compiled, in a worker", await page.evaluate((l) => new Promise((done, bad) => {
      const w = new Worker("run.js");
      w.onmessage = (e) => done(e.data);
      w.onerror = (e) => bad(new Error(e.message));
      w.postMessage(l);
    }), list));
  } else {
    const scripts = Object.fromEntries(Object.entries(kinds).map(([n, s]) => [n, turns(s)]));
    const run = (page, where) => page.evaluate(([code, k, w]) => new Function(`return (${code})`)()(k, w), [normal.toString().replaceAll('import("./', `import("${new URL(page.url()).origin}/`), scripts, where]);
    const plain = await open(false);
    for (const where of ["page", "worker", "threads"]) report(`with no isolation, ${where}`, await run(plain, where));
    const isolated = await open(true);
    for (const where of ["threads", "thread"]) report(`isolated, ${where}`, await run(isolated, where));
  }
} finally {
  await browser?.close();
  for (const s of servers) s.kill();
  fs.rmSync(work, { recursive: true, force: true });
}
console.log(failed ? `wasm-recursion-browser: ${failed} failed` : "wasm-recursion-browser: all passed");
process.exit(failed ? 1 : 0);
