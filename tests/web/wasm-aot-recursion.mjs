// A compiled proc that calls itself with no end gives an error, and not a
// RangeError of JavaScript. The frames of compiled procs are in the stack of
// the browser, about 1 MB, which the module cannot measure. The run is on the
// main thread, with that stack.
//
//   node tests/web/wasm-aot-recursion.mjs
//
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { compileApp, runIn } from "./wasm-aot.mjs";

const kinds = {
  proc: "proc r {} {incr ::d; r}",
  words: "proc r {{a 1} {b 2} {c 3}} {incr ::d; r $a $b $c}",
  expr: "proc r {} {incr ::d; expr {[r] + 1}}",
  loops: "proc r {} {incr ::d; foreach x 1 {if 1 {while 1 {r}}}}",
  catch: "proc r {} {incr ::d; catch {r} m; error $m}",
  uplevel: "proc r {} {incr ::d; uplevel 1 r}",
  dict: "proc r {} {incr ::d; dict for {k v} {a 1} {r}}",
  lsort: "proc r {{a 1} {b 2}} {incr ::d; lsort -command r {1 2}; return 0}",
  regsub: "proc r {{m x}} {incr ::d; regsub -all -command . ab r}",
  method: "oo::class create C {method m {} {incr ::d; my m}}; C create o; proc r {} {o m}",
  trace: "proc t args {incr ::d; set ::w$::d 1; trace add variable ::w$::d write t; set ::w$::d 2}; proc r {} t",
};

const base = await WebAssembly.compile(fs.readFileSync("zig-out/lib/ztcl-aot.wasm"));
const dir = fs.mkdtempSync(path.join(os.tmpdir(), "wasm-aot-recursion-"));
const file = path.join(dir, "script.tcl");
let fails = 0;
const depths = [];
for (const [name, script] of Object.entries(kinds)) {
  // The many turns let V8 optimize the code, which changes its frames.
  const text = `${script}\nfor {set i 0} {$i < 60} {incr i} {set d 0; catch {r} m}\nlist $d $m`;
  fs.writeFileSync(file, text);
  const a = await runIn(base, text, { record: true, nativeLimit: 0 });
  const b = a.rc === "trap" ? a : await runIn(await WebAssembly.compile(fs.readFileSync(compileApp(file, a.record, dir).app)), text, { nativeLimit: 0 });
  const depth = parseInt(b.result, 10);
  // A compiled proc never stops before the interpreter does.
  if (b.found > 0 && /too many nested evaluations/.test(b.result) && depth >= parseInt(a.result, 10)) depths.push(`${name} ${depth}`);
  else {
    fails += 1;
    console.log(`FAIL ${name}: ${b.found} functions found, ${b.result.slice(0, 200)}; the interpreter: ${a.result.slice(0, 60)}`);
  }
}
fs.rmSync(dir, { recursive: true, force: true });
console.log(fails ? `wasm-aot-recursion: ${fails} failed` : `wasm-aot-recursion: ${depths.length} kinds give an error. Levels: ${depths.join(", ")}`);
process.exit(fails ? 1 : 0);
