// Prints the commands of `web::` in ztcl-host.wasm for
// tools/docs/ref-coverage.tcl: one line `names<TAB>NAME ...`, as the
// script of the native runner prints. Each group of the bridge is
// granted, so the commands of each group are there. A group of the
// commands of src/wasmweb.zig, such as web::serial, has no namespace,
// so the walk also asks for each group by name.
//
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause
//
//   node tools/docs/ref-coverage-web.mjs zig-out/lib/ztcl-host.wasm

import fs from "node:fs";
import { Interp } from "../../web/ztcl.mjs";
import * as web from "../../web/ztcl-web.mjs";

const groups = ["serial", "usb", "bluetooth", "hid", "midi", "gamepad", "websocket"];
const tcl = await Interp.create(fs.readFileSync(process.argv[2]), { allow: groups.map((g) => "web:" + g), web, webRoot: {} });
const r = tcl.eval(`
proc walk {ns} {
    set out [info commands ${"$"}{ns}::*]
    foreach n [namespace children $ns] { lappend out {*}[walk $n] }
    return $out
}
set all [walk ::web]
foreach g {${groups.join(" ")}} { lappend all {*}[info commands ::web::${"$"}{g}::*] }
set names {}
foreach c [lsort -unique $all] { lappend names [string range $c 2 end] }
return $names`);
if (!r.ok) { console.error(r.result); process.exit(1); }
console.log("names\t" + r.result);
