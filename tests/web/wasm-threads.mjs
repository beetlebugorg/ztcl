// Tests the capability `thread` of the WebAssembly builds. Run
// `zig build wasm-threads` first.
//
//   node tests/web/wasm-threads.mjs [node] [browser]
//
// node:    runs the files of tests/thread/ that need no channel with
//          worker_threads, in the shared mode.
// browser: headless Chromium loads a test page from two servers on
//          127.0.0.1. The first server sends the headers COOP and COEP,
//          and the page runs the same files in the shared mode. The
//          second server sends no such header, and the page runs the
//          tests of the async mode (tests/web/threads-async.tcl).
//
// The browser test needs Chromium and playwright-core. Set CHROME to the
// browser and PLAYWRIGHT_CORE to the folder of playwright-core. With no
// PLAYWRIGHT_CORE, the test installs playwright-core in a work folder.
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { launch, serve } from "./browser.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, "../..");
const lib = path.join(root, "zig-out/lib");
const testDir = path.join(root, "tests/thread");
const modes = process.argv.slice(2).length ? process.argv.slice(2) : ["node", "browser"];
let failed = 0;

// The files that need a channel, a file, or a socket. The web builds
// have none of these capabilities.
// meter.tcl needs the capability meter, which ztcl-threads.mjs does not
// give yet, agent.tcl and ai.tcl need sockets, and exec.tcl needs exec
// and files.
const skip = new Set(["lib.tcl", "chan.tcl", "collect.tcl", "meter.tcl", "agent.tcl", "ai.tcl", "exec.tcl"]);
const webDir = path.join(root, "tests/web");

// The limits and capabilities of the line `# thread-tests-flags:`, as
// tools/suite/thread-tests.tcl gives them to the `ztcl` program.
function plan(file) {
  const text = fs.readFileSync(path.join(testDir, file), "utf8");
  const flags = (text.match(/^# thread-tests-flags: (.*)$/m)?.[1] ?? "").split(/\s+/).filter(Boolean);
  const allow = ["thread", "event", "package", "clock"];
  const limits = {};
  const names = { "--threads": "maxThreads", "--thread-compute": "computeLimit", "--thread-mem": "memLimit", "--threads-compute": "totalCompute", "--threads-mem": "totalMem" };
  // The flags of the levels process and vm (src/limitflags.zig) and of
  // exec: the wasm build has no such level and no exec, so the tool reads
  // each one with its value and gives it no effect.
  const absent = new Set(["--threads-process", "--threads-vm", "--exec-allow"]);
  for (let i = 0; i < flags.length; i += 2) {
    if (flags[i] === "--allow") allow.push(...flags[i + 1].split(","));
    else if (names[flags[i]]) limits[names[flags[i]]] = Number(flags[i + 1]);
    else if (absent.has(flags[i])) continue;
    else throw new Error(`${file}: unknown flag ${flags[i]}`);
  }
  return { file, allow, limits, script: fs.readFileSync(path.join(testDir, "lib.tcl"), "utf8") + "\n" + text };
}

// THREAD_FILES limits the run to some files, for example "tsv.tcl sync.tcl".
const only = process.env.THREAD_FILES?.split(/\s+/).filter(Boolean);

export const plans = () =>
  fs
    .readdirSync(testDir)
    .filter((f) => f.endsWith(".tcl") && !skip.has(f) && (!only || only.includes(f)))
    .sort()
    .map(plan);

function report(what, results) {
  for (const r of results) {
    const last = r.output.trimEnd().split("\n").pop();
    const ok = r.ok && / fail 0$/.test(last) && last.startsWith("pass ");
    console.log(`${ok ? "ok" : "FAIL"} ${what} ${r.file}: ${ok ? last : JSON.stringify(r).slice(0, 2000)}`);
    if (!ok) failed++;
  }
}

if (modes.includes("node")) {
  const { runPlan } = await import(pathToFileURL(path.join(webDir, "threads-run.mjs")).href);
  const module = pathToFileURL(path.join(root, "web/ztcl-threads.mjs")).href;
  const wasm = pathToFileURL(path.join(lib, "ztcl-threads.wasm")).href;
  const results = [];
  for (const p of plans()) results.push(await runPlan(p, { mode: "shared", wasm, module }));
  report("node shared", results);
}

async function browserResults(work, url) {
  const browser = await launch(work);
  try {
    const page = await browser.newPage();
    const errors = [];
    page.on("pageerror", (e) => errors.push(e.message));
    await page.goto(url);
    await page.waitForFunction(() => document.getElementById("result")?.textContent, null, { timeout: 600_000 });
    const got = JSON.parse(await page.locator("#result").textContent());
    if (errors.length) got.push({ file: "page errors", ok: false, output: errors.join("\n") });
    return got;
  } finally {
    await browser.close();
  }
}

if (modes.includes("browser")) {
  const work = fs.mkdtempSync(path.join(os.tmpdir(), "ztcl-threads-"));
  const servers = [];
  try {
    const site = path.join(work, "site");
    fs.mkdirSync(site);
    for (const f of ["ztcl.mjs", "ztcl-threads.mjs", "ztcl-thread-worker.mjs"]) fs.copyFileSync(path.join(root, "web", f), path.join(site, f));
    for (const f of ["ztcl-threads.wasm", "ztcl-async.wasm"]) fs.copyFileSync(path.join(lib, f), path.join(site, f));
    fs.copyFileSync(path.join(webDir, "threads-run.mjs"), path.join(site, "threads-run.mjs"));
    const asyncPlan = { file: "threads-async.tcl", allow: ["thread", "package"], limits: { computeLimit: 1_000_000, memLimit: 32 << 20 }, script: fs.readFileSync(path.join(testDir, "lib.tcl"), "utf8") + "\n" + fs.readFileSync(path.join(webDir, "threads-async.tcl"), "utf8") };
    fs.writeFileSync(path.join(site, "plans.json"), JSON.stringify({ shared: plans(), async: [asyncPlan] }));
    fs.writeFileSync(
      path.join(site, "index.html"),
      `<!doctype html><meta charset="utf-8"><title>ztcl threads</title><pre id="result"></pre>
<script type="module">
import { runPlan } from "./threads-run.mjs";
const plans = await (await fetch("plans.json")).json();
const mode = crossOriginIsolated ? "shared" : "async";
const out = [];
for (const p of plans[mode]) out.push({ ...(await runPlan(p, { mode })), isolated: crossOriginIsolated });
document.getElementById("result").textContent = JSON.stringify(out);
</script>
`,
    );
    const isolatedBase = await serve(site, true, servers);
    const plainBase = await serve(site, false, servers);
    report("chromium isolated", await browserResults(work, `${isolatedBase}/index.html`));
    report("chromium not isolated", await browserResults(work, `${plainBase}/index.html`));
  } finally {
    for (const p of servers) p.kill();
    fs.rmSync(work, { recursive: true, force: true });
  }
}

console.log(failed ? `${failed} failed` : "all passed");
process.exit(failed ? 1 : 0);
