// Tests `ztcl::screen capture -command` in ztcl-host.wasm (ztcl#2378):
// a fake `screen()` that gives a PNG, one that is refused, and the
// default path of web/ztcl.mjs with a fake getDisplayMedia, video, and
// canvas.
//
//   node tests/web/wasm-screen.mjs zig-out/lib/ztcl-host.wasm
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
const until = async (f, ms = 3000) => {
  const end = Date.now() + ms;
  while (!f()) {
    if (Date.now() > end) return false;
    await new Promise((r) => setTimeout(r, 5));
  }
  return true;
};

// A PNG of 1 by 1 pixel.
const png = Uint8Array.from(atob("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="), (c) => c.charCodeAt(0));

{
  const tcl = await Interp.create(host, {});
  const r = tcl.eval("ztcl::screen capture");
  check(!r.ok && /invalid command name "ztcl::screen"/.test(r.result), `no screen by default (got ${r.result})`);
}

{
  let asked = 0;
  const tcl = await Interp.create(host, { allow: ["screen"], screen: async () => (asked++, png) });
  let r = tcl.eval("catch {ztcl::screen capture} m o; dict get $o -errorcode");
  check(r.result === "ZTCL SCREEN UNSUPPORTED", `no -command is unsupported (got ${r.result})`);
  r = tcl.eval("ztcl::screen capture -data -region {0 0 1 1} -command {set ::got}");
  check(r.ok && r.result === "", `-command gives at once (got ${r.result})`);
  const came = await until(() => tcl.eval("info exists ::got").result === "1");
  check(came && asked === 1, "the script runs with the picture");
  r = tcl.eval('set b [dict get $::got result]; list [string range $b 1 3] [string length $b]');
  check(r.result.startsWith("PNG "), `the result is a PNG (got ${r.result})`);
  // With no -data and no -file, the wasm build gives the bytes too.
  tcl.eval("unset ::got; ztcl::screen capture -command {set ::got}");
  await until(() => tcl.eval("info exists ::got").result === "1");
  r = tcl.eval("string range [dict get $::got result] 1 3");
  check(r.result === "PNG", `the default result is the bytes (got ${r.result})`);
}

{
  const no = new Error("Permission denied");
  no.name = "NotAllowedError";
  const tcl = await Interp.create(host, { allow: ["screen"], screen: async () => { throw no; } });
  tcl.eval("ztcl::screen capture -command {set ::got}");
  await until(() => tcl.eval("info exists ::got").result === "1");
  const r = tcl.eval("list [dict get $::got error] [dict get $::got code]");
  check(r.result === "{Permission denied} {ZTCL SCREEN DENIED}", `a refusal is DENIED (got ${r.result})`);
}

{
  // The default path: getDisplayMedia, a video, a canvas, and a PNG.
  const st = { stopped: 0, drawn: 0, asked: null };
  const track = { stop: () => st.stopped++ };
  const media = {
    navigator: { mediaDevices: { getDisplayMedia: async (c) => ((st.asked = c), { getTracks: () => [track] }) } },
    document: {
      createElement: (tag) =>
        tag === "video"
          ? { videoWidth: 4, videoHeight: 3, play: async () => {}, requestVideoFrameCallback: (f) => setTimeout(f, 0) }
          : { getContext: () => ({ drawImage: () => st.drawn++ }), toBlob: (f, type) => f(new Blob([png], { type })) },
    },
  };
  const tcl = await Interp.create(host, { allow: ["screen"], media });
  tcl.eval("ztcl::screen capture -command {set ::got}");
  await until(() => tcl.eval("info exists ::got").result === "1");
  const r = tcl.eval("string range [dict get $::got result] 1 3");
  check(r.result === "PNG" && st.drawn === 1 && st.stopped === 1 && st.asked?.video === true, `getDisplayMedia gives one frame and stops (got ${r.result} ${JSON.stringify(st)})`);
}

{
  const tcl = await Interp.create(host, { allow: ["screen"], media: { navigator: {} } });
  tcl.eval("ztcl::screen capture -command {set ::got}");
  await until(() => tcl.eval("info exists ::got").result === "1");
  const r = tcl.eval("dict get $::got code");
  check(r.result === "ZTCL SCREEN UNSUPPORTED", `no getDisplayMedia is unsupported (got ${r.result})`);
}

if (failed) {
  console.log(`${failed} failed`);
  process.exit(1);
}
