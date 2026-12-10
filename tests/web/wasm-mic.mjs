// Tests `ztcl::audio listen` in ztcl-host.wasm with a fake microphone:
// a fake getUserMedia, AudioContext, and AudioWorkletNode run the code of
// the worklet of web/ztcl.mjs on a sine of 440 Hz at 48000 Hz.
//
//   node tests/web/wasm-mic.mjs zig-out/lib/ztcl-host.wasm
//
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
import { compile, Interp } from "../../web/ztcl.mjs";

const [hostPath] = process.argv.slice(2);
let failed = 0;
const check = (ok, what) => {
  console.log(`${ok ? "ok" : "FAIL"} ${what}`);
  if (!ok) failed++;
};
const host = await compile(hostPath);

// The fake media of the page.
function fakeMedia({ deny = false } = {}) {
  const blobs = new Map();
  const st = { procs: [], stopped: 0, asked: 0, closed: 0 };
  class FakeContext {
    constructor() {
      this.sampleRate = 48000;
      this.state = "running";
      this.destination = {};
      this.audioWorklet = {
        addModule: async (url) => {
          const src = await blobs.get(url).text();
          const reg = {};
          const rate = this.sampleRate;
          new Function("AudioWorkletProcessor", "registerProcessor", "sampleRate", src)(class {}, (n, c) => (reg[n] = c), rate);
          this.procs = reg;
        },
      };
    }
    createMediaStreamSource() {
      return { connect() {}, disconnect() {} };
    }
    close() {
      st.closed++;
    }
  }
  class FakeNode {
    constructor(ctx, name, o) {
      this.port = { onmessage: null };
      const P = ctx.procs[name];
      const p = new P(o);
      p.port = { postMessage: (d) => this.port.onmessage?.({ data: d }) };
      st.procs.push(p);
    }
    connect() {}
    disconnect() {}
  }
  let n = 0;
  return {
    st,
    media: {
      navigator: {
        mediaDevices: {
          getUserMedia: async () => {
            st.asked++;
            if (deny) throw new Error("Permission denied");
            return { getTracks: () => [{ stop: () => st.stopped++ }] };
          },
        },
      },
      AudioContext: FakeContext,
      AudioWorkletNode: FakeNode,
      Blob,
      URL: { createObjectURL: (b) => { const u = `blob:${++n}`; blobs.set(u, b); return u; }, revokeObjectURL: (u) => blobs.delete(u) },
    },
  };
}

const tick = () => new Promise((r) => setTimeout(r, 5));

// With no `mic`, listen gives an error.
{
  const tcl = await Interp.create(host, {});
  const r = tcl.eval("ztcl::audio listen -command list");
  check(!r.ok && /invalid command name "ztcl::audio"/.test(r.result), `no mic by default (got ${r.result})`);
  tcl.close();
}

// A sine at 48000 Hz reaches the script as blocks of 20 ms at 16000 Hz.
{
  const { st, media } = fakeMedia();
  const runs = [];
  const tcl = await Interp.create(host, { allow: ["mic"], media, onEvents: (r) => runs.push(r) });
  const r = tcl.eval(`
    set ::n 0; set ::lens {}; set ::peak 0.0
    proc take {s} {
      incr ::n
      lappend ::lens [llength $s]
      foreach x $s { if {abs($x) > $::peak} { set ::peak [expr {abs($x)}] } }
    }
    list [ztcl::audio inputs] [set ::h [ztcl::audio listen -rate 16000 -command take]]`);
  check(r.ok && r.result === "default mic1", `listen opens (got ${r.result})`);
  for (let i = 0; i < 20 && !st.procs.length; i++) await tick();
  check(st.asked === 1 && st.procs.length === 1, "the page asks for the microphone once");
  const p = st.procs[0];
  // 0.5 s of sound in quanta of 128 frames.
  let t = 0;
  for (let q = 0; q < 24000 / 128 + 1; q++) {
    const ch = new Float32Array(128);
    for (let i = 0; i < 128; i++, t++) ch[i] = 0.5 * Math.sin((2 * Math.PI * 440 * t) / 48000);
    p.process([[ch]]);
  }
  await tick();
  await tick();
  const g = tcl.eval("list $::n [lsort -unique $::lens] [expr {$::peak > 0.45 && $::peak <= 0.5}]");
  check(g.ok && /^(24|25) 320 1$/.test(g.result), `blocks of 320 samples with the level of the sine (got ${g.result})`);
  check(runs.every((x) => x.ok), "each run of the events is ok");
  const s = tcl.eval("ztcl::audio stop $::h");
  check(s.ok && st.stopped === 1 && st.closed === 1, "stop ends the tracks and the context");
  tcl.close();
}

// A page that gives no permission: onEvents gets the error.
{
  const { media } = fakeMedia({ deny: true });
  const runs = [];
  const tcl = await Interp.create(host, { allow: ["mic"], media, onEvents: (r) => runs.push(r) });
  tcl.eval("ztcl::audio listen -command list");
  for (let i = 0; i < 5; i++) await tick();
  check(runs.some((x) => !x.ok && /Permission denied/.test(x.result)), "a denied microphone reaches onEvents");
  tcl.close();
}

if (failed) {
  console.log(`${failed} failed`);
  process.exit(1);
}
console.log("all passed");
