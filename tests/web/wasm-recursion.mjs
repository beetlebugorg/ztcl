// A script that calls itself with no end gives an error in a module, and
// the module goes on. A module has the stack of the browser for its frames
// too, about 1 MB, and without a limit below it the script ended with a
// RangeError in the middle of the interpreter. The test of a worker is
// wasm-recursion-browser.mjs.
//
//   node tests/web/wasm-recursion.mjs zig-out/lib/ztcl.wasm [zig-out/lib/ztcl-host.wasm]
//
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
import fs from "node:fs";
import { Interp } from "../../web/ztcl.mjs";
import { kinds } from "./recursion-kinds.mjs";


const [lib, host] = process.argv.slice(2);
const module = await WebAssembly.compile(fs.readFileSync(lib));
let fails = 0;
const check = (name, ok, text) => {
  if (ok) return;
  fails += 1;
  console.log(`FAIL ${name}: ${text}`);
};

for (const [name, script] of Object.entries(kinds)) {
  const it = await Interp.create(module);
  let said;
  try {
    const r = it.eval(script);
    said = r.ok ? `no error: ${r.result}` : r.result;
  } catch (e) {
    said = `${e.name}: ${e.message}`;
  }
  check(name, /too many nested evaluations/.test(said), said.slice(0, 200));
  check(`${name}, the next script`, it.eval("expr {6 * 7}").result === "42", "the module is dead");
}

// The levels that a script can use: a change of the limit shows here.
const it = await Interp.create(module);
const depth = Number(it.eval("proc r {} {incr ::d; r}; catch r; set d").result);
check("depth", depth >= 400, `a proc runs ${depth} levels deep`);

// A callback of JavaScript that runs a script, which calls it again: its
// frames are only in the stack of the browser.
if (host) {
  let levels = 0, said = "";
  const nested = await Interp.create(await WebAssembly.compile(fs.readFileSync(host)), { onOutput: () => {
    levels += 1;
    const r = nested.eval("puts x");
    if (!r.ok) said ||= r.result;
  } });
  try {
    nested.eval("puts x");
  } catch (e) {
    said = `${e.name}: ${e.message}`;
  }
  check("a callback of JavaScript", /too many nested evaluations/.test(said), `${said} after ${levels} levels`);
  check("a callback, the next script", nested.eval("expr {6 * 7}").result === "42", "the module is dead");
}

console.log(fails ? `wasm-recursion: ${fails} failed` : `wasm-recursion: ${Object.keys(kinds).length} kinds give an error, a proc runs ${depth} levels deep`);
process.exit(fails ? 1 : 0);
