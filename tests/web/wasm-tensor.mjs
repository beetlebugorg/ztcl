// Tests ztcl::tensor in the WebAssembly builds: tests/web/wasm-tensor.tcl
// must print the same lines in each build and in the native `ztcl`
// program, so each op has the same bits. Then it measures `query` of the
// script: the search model of the docs sites on 4,096 rows.
//   zig build && zig build wasm wasm-host wasm-shell
//   node tests/web/wasm-tensor.mjs zig-out/bin/ztcl zig-out/lib/ztcl.wasm zig-out/lib/ztcl-host.wasm zig-out/lib/ztcl-shell.wasm
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import path from "node:path";
import { compile, Interp } from "../../web/ztcl.mjs";

const here = path.dirname(fileURLToPath(import.meta.url));
const script = path.join(here, "wasm-tensor.tcl");
const [native, ...wasms] = process.argv.slice(2);
let failed = 0;
const check = (ok, what) => {
  if (!ok) {
    console.error(`FAIL ${what}`);
    failed++;
  }
};

const p = spawnSync(native, [script], { encoding: "utf8", maxBuffer: 1 << 26 });
check(p.status === 0, `native run: ${p.stderr}`);
const want = p.stdout.split("\n");


for (const file of wasms) {
  const name = path.basename(file);
  const module = await compile(file);
  let out = "";
  const tcl = await Interp.create(module, { memLimit: 256 << 20, onOutput: (t) => (out += t) });
  const r = tcl.eval(readFileSync(script, "utf8"));
  check(r.ok, `${name}: ${r.result}`);
  const got = out.split("\n");
  let diff = 0;
  for (let i = 0; i < Math.max(got.length, want.length); i++) {
    if (got[i] !== want[i]) {
      if (diff++ < 5) console.error(`${name}: line ${i + 1} differs:\n  native ${String(want[i]).slice(0, 200)}\n  wasm   ${String(got[i]).slice(0, 200)}`);
    }
  }
  check(diff === 0, `${name}: ${diff} lines differ from the native run`);
  // The limits hold: a matmul over the compute limit stops before it
  // runs, and a tensor over the memory limit gives an error.
  tcl.computeLimit = 1000;
  const c = tcl.eval("ztcl::tensor matmul [ztcl::tensor ones {256 256}] [ztcl::tensor ones {256 256}]");
  check(!c.ok && c.result === "compute limit reached", `${name}: compute limit: ${c.result}`);
  tcl.computeLimit = null;
  tcl.memLimit = 16 << 20;
  const m = tcl.eval("ztcl::tensor zeros {4096 4096}");
  check(!m.ok, `${name}: memory limit: ${m.result}`);
  tcl.close();

  const b = await Interp.create(module, { memLimit: 256 << 20 });
  check(b.eval("package require ztcl::tensor").ok, `${name}: package require`);
  const s = b.eval(readFileSync(script, "utf8").replace(/\nputs .*|\nout .*/g, ""));
  check(s.ok, `${name}: bench setup: ${s.result}`);
  const top = b.eval("query $ids");
  const runs = 50;
  const t0 = performance.now();
  for (let i = 0; i < runs; i++) b.eval("query $ids");
  const ms = (performance.now() - t0) / runs;
  check(top.ok && `query-top ${top.result}` === want.find((l) => l.startsWith("query-top ")), `${name}: the top 10 of the query`);
  console.log(`${name}: one query ${ms.toFixed(2)} ms`);
  b.close();
}

if (failed) process.exit(1);
console.log("wasm-tensor: ok");
