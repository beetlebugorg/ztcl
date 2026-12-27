// Tests web/ztcl.mjs and the Node.js example on ztcl.wasm.
//   node tests/web/wasm-web.mjs zig-out/lib/ztcl.wasm
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
import { spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { Worker as NodeWorker } from "node:worker_threads";
import { compile, Interp, TclError, WorkerInterp } from "../../web/ztcl.mjs";

const wasm = process.argv[2];
let failed = 0;
const check = (ok, what) => {
  if (!ok) {
    console.error(`FAIL ${what}`);
    failed++;
  }
};

const module = await compile(wasm);
let out = "";
const tcl = await Interp.create(module, { computeLimit: 10_000, memLimit: 8 << 20, onOutput: (t) => (out += t) });
let r = tcl.eval("proc price {q u} {expr {$q * $u}}; puts hi; price 3 4.5");
check(r.ok && r.result === "13.5" && r.output === "hi\n" && out === "hi\n", "eval, result, and output");
r = tcl.eval("set x");
check(!r.ok && r.result.startsWith("can't read"), "error message");
r = tcl.eval("set i 0; while 1 {incr i}");
check(!r.ok && r.result === "compute limit reached", "compute limit");
// The compute limit applies to each eval, and the steps are the same on each run.
tcl.computeLimit = null;
check(tcl.eval("set i").result === "4999", "steps of the stopped loop");
check(tcl.eval("set n 0; while {$n < 100000} {incr n}").ok, "no compute limit");
tcl.close();

const big = await Interp.create(module, { computeLimit: 10_000_000, memLimit: 16 << 20 });
r = big.eval("set s x; catch {while 1 {append s $s}}");
check(!r.ok && r.result === "the script used too much memory", "memory limit");
check(big.memorySize <= 3 * (16 << 20) + (16 << 20), "linear memory near the cap");
// The bomb leaves live data above the limit. The next eval runs, and a
// second bomb stops.
r = big.eval("set x 1; expr {$x+1}");
check(r.ok && r.result === "2", "eval after the memory error");
r = big.eval("set s x; catch {while 1 {append s $s}}");
check(!r.ok && r.result === "the script used too much memory", "memory limit after the memory error");
// One more MiB: the place of the free blocks of the first bomb decides
// a page or two of the growth (#2526).
check(big.memorySize <= 3 * (16 << 20) + (17 << 20), "linear memory near the cap after two errors");
big.close();

// Interp.call and the proxy tcl (ztcl#1516): each argument is one word.
{
  // tcl_platform of the host in Node.js (#2539).
  const os = await import("node:os");
  const names = { linux: "Linux", darwin: "Darwin", win32: "Windows NT" };
  const pi = await Interp.create(module);
  const r = pi.eval("list $tcl_platform(os) $tcl_platform(machine) $tcl_platform(wordSize) $tcl_platform(pointerSize) $tcl_platform(osVersion) $tcl_platform(engine)");
  const want = [names[process.platform] ?? process.platform, "wasm32", "4", "4", os.release(), "ztcl"].join(" ");
  check(r.ok && r.result === want, `tcl_platform in Node.js: ${r.result}`);
}
const ti = await Interp.create(module);
const t = ti.tcl;
const hostile = 'a b {c [set v 1] $y "q" \\ ; #z';
check(ti.call("set", "v", hostile) === hostile && ti.eval("set v").result === hostile, "call: a value with spaces, braces, [, and $ is one word");
check(t.string.length(hostile) === String(hostile.length), "call: string length of the value");
const items = ["a b", "{", "}", "", "$x", "[y]", "\\", "#z", ";", "x\ny", "\\{", "{a}b"];
check(t.llength(items) === String(items.length) && items.every((v, i) => t.lindex(items, i) === v), "call: an array is a list of its items");
check(t.lindex([["a", "b c"], "d"], 0, 1) === "b c", "call: an array in an array");
check(t.string.toupper("x y") === "X Y" && t.dict.get(["k", 1], "k") === "1", "call: subcommands of an ensemble");
check(t.set("n", 42) === "42" && t.string.is("boolean", true) === "1", "call: numbers and booleans");
check(t["tcl::mathop::+"](1, 2.5) === "3.5", "call: a name with ::");
check(t.then === undefined, "call: the proxy is no promise");
try {
  t.nosuchcmd("x");
  check(false, "call: an error throws");
} catch (e) {
  check(e instanceof TclError && e.message === 'invalid command name "nosuchcmd"' && e.code === "TCL LOOKUP COMMAND nosuchcmd" && e.info.includes("while executing"), "call: the error has its code and its trace");
}
try {
  t.error("bad", "", "MY CODE");
  check(false, "call: error throws");
} catch (e) {
  check(e instanceof TclError && e.message === "bad" && e.code === "MY CODE", "call: the code of error");
}
check(ti.call("set", "v") === hostile, "call after an error");
ti.close();

// WorkerInterp.call and its proxy, in a worker of worker_threads with
// the Worker of a page around it: `self`, `onmessage`, and
// `postMessage`.
globalThis.Worker ??= class {
  constructor(url) {
    const boot = `const { parentPort } = require("node:worker_threads");
globalThis.self = globalThis;
self.postMessage = (d, t) => parentPort.postMessage(d, t);
parentPort.on("message", (data) => self.onmessage?.({ data }));
// The scripts "stack" and "trap" stop the module as a crash does.
import(${JSON.stringify(String(new URL("ztcl.mjs", url)))}).then(({ Interp }) => {
  const { eval: run, _call } = Interp.prototype, deep = () => deep() + 1;
  let crash = "";
  Interp.prototype.eval = function (s) {
    crash = s;
    return run.call(this, s);
  };
  Interp.prototype._call = function (f, limit) {
    return _call.call(this, () => {
      if (crash === "stack") deep();
      if (crash === "trap") throw new WebAssembly.RuntimeError("unreachable");
      return f();
    }, limit);
  };
  return import(${JSON.stringify(String(url))});
});`;
    this.w = new NodeWorker(boot, { eval: true });
    this.w.on("message", (data) => this.onmessage?.({ data }));
    this.w.on("error", (e) => this.onerror?.(e));
  }
  postMessage(d, t) {
    this.w.postMessage(d, t);
  }
  terminate() {
    this.w.terminate();
  }
};
const wi = new WorkerInterp(pathToFileURL(path.resolve(wasm)).href);
check((await wi.tcl.set("w", hostile)) === hostile && (await wi.call("string", "length", hostile)) === String(hostile.length), "WorkerInterp: call and the proxy");
check((await wi.tcl.string.toupper(["a", "b c"])) === "A {B C}", "WorkerInterp: an ensemble and a list");
try {
  await wi.tcl.nosuchcmd();
  check(false, "WorkerInterp: an error rejects");
} catch (e) {
  check(e instanceof TclError && e.code === "TCL LOOKUP COMMAND nosuchcmd" && e.info.includes("while executing"), "WorkerInterp: the error has its code and its trace");
}
check((await wi.eval("set w")).result === hostile, "WorkerInterp: eval after call");
for (const crash of ["stack", "trap"]) {
  await wi.eval("set old 1");
  const said = await wi.eval(crash).then(() => "no error", (e) => e.message);
  check(said.includes("runs in a new one") && (await wi.eval("info exists old")).result === "0", `WorkerInterp: a new interpreter after a crash (${crash}): ${said}`);
}
let wout = "";
wi.onOutput = (t) => (wout += t);
const wr = await wi.eval("puts a; puts b");
check(wr.output === "a\nb\n" && wout === "a\nb\n", "WorkerInterp: onOutput gets the text of puts one time");
wi.stop();

// A dropped string goes away also when the hash of a dict key or of an
// array name is by chance a number inside it (ztcl#2623). The linear
// memory never shrinks, so its size is the peak.
for (const [what, use] of [
  ["a dict", "set d [dict create {*}$l]; dict get $d k77"],
  ["an array", "array set a $l"],
]) {
  const tcl = await Interp.create(module, { memLimit: 1 << 30 });
  const r = tcl.eval(`
    for {set i 0} {$i < 20000} {incr i} { lappend l k$i $i }
    ${use}
    unset l
    proc make {} { set s [string repeat x 7000000]; return }
    for {set i 0} {$i < 60} {incr i} { make }`);
  check(r.ok && tcl.memorySize < 250e6, `dropped strings next to ${what} of 20000 keys: ${Math.round(tcl.memorySize / 1e6)} MB`);
}

const here = path.dirname(fileURLToPath(import.meta.url));
const run = (...args) =>
  spawnSync(process.execPath, [path.join(here, "../../examples/web/run.mjs"), "--wasm", wasm, ...args], { encoding: "utf8" });
let p = run(path.join(here, "../../examples/web/scripts/fib.tcl"));
check(p.status === 0 && p.stdout === "6765\n", "run.mjs fib");
p = run("--steps", "100000", path.join(here, "../../examples/web/scripts/forever.tcl"));
check(p.status === 1 && p.stderr.includes("error: compute limit reached"), "run.mjs compute limit");
p = run("--mem", "16", path.join(here, "../../examples/web/scripts/bomb.tcl"));
check(p.status === 1 && p.stderr.includes("error: the script used too much memory"), "run.mjs memory limit");

if (failed) process.exit(1);
console.log("wasm web ok");
