// Tests the shell of ztcl-shell.wasm (src/wasm_shell.zig) through
// web/ztcl-shell.mjs: completion of commands, subcommands, variables,
// and file names, the history, the vim keys, the colors, the editor key,
// and the compute limit.
//
//     zig build wasm-shell && node tests/web/wasm-shell.mjs zig-out/lib/ztcl-shell.wasm
//
// SPDX-License-Identifier: BSD-2-Clause

import { Shell } from "../../web/ztcl-shell.mjs";
import { readFileSync } from "node:fs";

const wasm = new WebAssembly.Module(readFileSync(process.argv[2] ?? "zig-out/lib/ztcl-shell.wasm"));
let failed = 0;
let count = 0;

function check(name, ok, detail) {
  count++;
  if (!ok) {
    failed++;
    console.log(`FAIL ${name}\n${detail}`);
  }
}

async function shell(opts = {}) {
  return Shell.create(wasm, { cols: 60, rows: 12, computeLimit: 100_000, ...opts });
}

const screen = (s) => s.text().join("\n");
// The region under the command: a thin rule, then the hint row.
const rule = (s) => /^─+$/.test(s.text()[s.cursor.y + 1]);
const hint = (s) => s.text()[s.cursor.y + 2];

{
  const s = await shell();
  s.feed("set answer 42\r");
  check("a command prints its result", screen(s).includes("42"), screen(s));
  s.feed("pu\t");
  check("Tab completes a command", s.text()[s.cursor.y] === "% puts" && s.cursor.x === 7, screen(s));
  s.feed("\x15string tou\t");
  check("Tab completes a subcommand", s.text()[s.cursor.y] === "% string toupper" && s.cursor.x === 17, screen(s));
  s.feed("\x15puts $ans\t");
  check("Tab completes a variable", s.text()[s.cursor.y].includes("$answer"), screen(s));
  s.feed("\x15lre\t");
  check("Tab with many matches shows a menu", screen(s).includes("lrepeat") && screen(s).includes("of 4 · Tab next"), screen(s));
  s.feed("\x15\x10");
  check("Ctrl-P gives the last command", s.text()[s.cursor.y].includes("set answer 42"), screen(s));
  s.feed("\x15puts hi\r");
  check("puts writes a line", s.text().some((l) => l === "hi"), screen(s));
}

{
  const s = await shell({ files: { "hello.tcl": "puts hello\n", "lib/fib.tcl": "proc fib n {}\n" } });
  s.feed("source he\t");
  check("Tab completes a file name", s.text()[s.cursor.y].includes("source hello.tcl"), screen(s));
  s.feed("\r");
  check("source runs a file", s.text().some((l) => l === "hello"), screen(s));
  s.feed("source li\t");
  check("Tab completes a folder with a slash", s.text()[s.cursor.y].includes("source lib/"), screen(s));
  s.feed("\x15glob */*\r");
  check("glob gives the files of a folder", screen(s).includes("lib/fib.tcl"), screen(s));
  // In the place of a subcommand, Tab gives subcommands only (#1130).
  s.feed("string he\t");
  check("Tab after a subcommand prefix lists no file", s.text()[s.cursor.y] === "% string he" && !s.text().slice(s.cursor.y).some((l) => l.includes("hello.tcl")), screen(s));
  // The folder lib/ and the subcommand library both start with li.
  s.feed("\x15info li\t");
  check("Tab gives the subcommand and not the folder", s.text()[s.cursor.y] === "% info library", screen(s));
  s.feed("\x15");
}

{
  const s = await shell();
  check("no result before the first command", s.lastResult === null, String(s.lastResult));
  s.feed("while 1 {}\r");
  check("the compute limit stops a loop", screen(s).includes("compute limit"), screen(s));
  check("the last command used the compute limit", s.lastCompute === 100_000, String(s.lastCompute));
  s.feed("expr {6*7}\r");
  check("a command after the limit runs", s.text().some((l) => l === "42"), screen(s));
  check("a short command uses few compute units", s.lastCompute > 0 && s.lastCompute < 100, String(s.lastCompute));
  check("lastResult is the result of the last command", s.lastResult === "42", String(s.lastResult));
  s.feed("error boom\r");
  check("an error keeps the last result", s.lastResult === "42", String(s.lastResult));
}

{
  const s = await shell({ cols: 70 });
  s.feed("lsort -dic\t");
  check("Tab completes an option from the command table", s.text()[s.cursor.y] === "% lsort -dictionary", screen(s));
  check("a thin rule starts the region under the command", rule(s), screen(s));
  // The usage line: the synopsis with the number of the argument, the
  // option at the cursor, and the options with a mark on each one given.
  check("the usage line marks an option that is given", s.text()[s.cursor.y + 3].includes("-dictionary ✓"), screen(s));
  s.feed("\x15lsort -dic");
  check("the usage line gives the line of the option at the cursor", hint(s).startsWith("lsort ?OPTION ...? LIST   option") && s.text()[s.cursor.y + 3].startsWith("-dictionary  Compares"), screen(s));
  s.feed("\x15lsort ");
  check("the usage line gives the synopsis and the number of the argument", hint(s) === "lsort ?OPTION ...? LIST   argument 1 of 1", screen(s));
  s.feed("\x15regsub -all {[aeiou]} $text ");
  check("the usage line counts the arguments after the options", hint(s).endsWith("argument 3 of 3–4"), screen(s));
  s.feed("a b ");
  check("the usage line marks the end of the arguments", hint(s).endsWith("no more arguments"), screen(s));
  s.feed("\x15string ran\t");
  check("Tab completes a subcommand from the command table", s.text()[s.cursor.y] === "% string range", screen(s));
  s.feed(" ");
  check("the hint row shows the subcommand", hint(s).startsWith("string range STRING FIRST LAST  "), screen(s));
  s.feed("\x15dict ");
  check("a long hint ends at the edge of the screen", s.text().every((l) => l.length <= 70), screen(s));
}

{
  // The menu at the word: the mark of the kind, the name, one line of the
  // reference, and a footer; Tab, Shift-Tab, Enter, Esc, and typing.
  const s = await shell({ cols: 90, rows: 24 });
  s.feed("string ma\t");
  const row = s.text()[s.cursor.y + 1];
  check("the menu starts at the column of the word", row.slice(0, 10).trim() === "" && row.indexOf("› map") === 10, screen(s));
  check("a row of the menu has one line of the reference", row.includes("Replaces each key of a list"), screen(s));
  check("the footer of the menu has the count and the keys", s.text()[s.cursor.y + 3].includes("2 of 2 · Tab next  Shift-Tab back"), screen(s));
  check("the menu has no rule over it", !screen(s).includes("───"), screen(s));
  s.feed("\t");
  check("Tab selects the first item", s.text()[s.cursor.y] === "% string map", screen(s));
  s.feed("\t");
  check("Tab again selects the next item", s.text()[s.cursor.y] === "% string match", screen(s));
  s.feed("\x1b[Z");
  check("Shift-Tab selects the item before", s.text()[s.cursor.y] === "% string map", screen(s));
  s.feed("\r");
  check("Enter keeps the item in the line and runs no command", s.text()[s.cursor.y] === "% string map" && !screen(s).includes("Tab next") && s.lastResult === null, screen(s));
  s.feed("\x15lre\t");
  s.feed("p");
  check("a typed letter filters the menu", s.text()[s.cursor.y] === "% lrep" && screen(s).includes("2 of 2") && !screen(s).includes("lremove"), screen(s));
  s.feed("\x1b");
  check("Esc closes the menu and keeps the word", s.text()[s.cursor.y] === "% lrep" && !screen(s).includes("Tab next"), screen(s));
  s.feed("\x15");
}

{
  // The help view: F1, Alt-H, and ?word open the entry of the command on
  // the alternate screen; Tab selects an example, Enter puts it in the
  // line, and Escape gives back the screen as it was.
  const s = await shell({ cols: 80, rows: 30 });
  s.feed("puts before\r");
  s.feed("lsort ");
  s.feed("\x1bOP");
  const help = screen(s);
  check("F1 opens the help of the command at the cursor", s.text()[0].startsWith("lsort  command reference") && help.includes("Gives a sorted copy of a list.") && help.includes("-dictionary"), help);
  check("the help has the examples of the reference", help.includes("Examples") && help.includes("lsort -integer {10 9 100}  → 9 10 100"), help);
  check("the help has the row of its keys", s.text()[29].includes("Esc back to the line"), help);
  s.feed("\t\t\r");
  check("Enter puts the selected example in the line", s.text()[s.cursor.y] === "% lsort {10 9 100}" && s.text()[0] === "% puts before", screen(s));
  s.feed("\x1bh");
  check("Alt-H opens the help too", s.text()[0].startsWith("lsort  command reference"), screen(s));
  s.feed("\x1b");
  check("Escape gives back the screen and the line", s.text()[0] === "% puts before" && s.text()[s.cursor.y] === "% lsort {10 9 100}", screen(s));
  const before = s.lastResult;
  s.feed("\x15?string\r");
  check("?word opens the help of the word, and runs no command", s.text()[0].startsWith("string  command reference") && s.lastResult === before, screen(s));
  s.feed("q");
  check("q closes the help with an empty line", s.text()[s.cursor.y] === "%", screen(s));
}

{
  const s = await shell({ files: { "notes.json": "[1]\n" } });
  const last = (cmd) => (s.feed(cmd + "\r"), s.lastResult);
  check("open w writes a file in memory", last("set f [open notes.json w]; puts $f {[2]}; close $f; set f [open notes.json]; set t [read $f]; close $f; set t") === "[2]\n", screen(s));
  check("a file opened with a appends", last("set f [open log.txt a]; puts $f one; close $f; set f [open log.txt a]; puts -nonewline $f two; close $f; set f [open log.txt]; set t [read $f]; close $f; set t") === "one\ntwo", screen(s));
  check("glob gives a written file", last("lsort [glob *]") === "log.txt notes.json", screen(s));
  check("a path outside the mount is an error", last("catch {open /etc/x w} m; set m") === 'couldn\'t open "/etc/x": permission denied', screen(s));
  check("after and vwait run on the virtual clock", last("set l {}; after 200 {lappend l b}; after 100 {lappend l a}; after 300 {set done 1}; vwait done; set l") === "a b", screen(s));
  check("vwait with no event gives an error", last("catch {vwait nothing} m; set m").includes("would wait forever"), screen(s));
  check("chan pipe gives a pair of channels", last("lassign [chan pipe] r w; fconfigure $w -buffering line; puts $w hello; gets $r") === "hello", screen(s));
  check("a line with no end blocks", last("puts -nonewline $w hi; flush $w; list [gets $r x] [fblocked $r]") === "-1 1", screen(s));
  check("a readable handler runs in vwait", last("fileevent $r readable {set got [gets $r]}; puts $w { there}; vwait got; set got") === "hi there", screen(s));
  check("close of the writer gives eof", last("fileevent $r readable {}; close $w; list [gets $r] [eof $r]") === "{} 1", screen(s));
  s.feed("proc tick {} {after 10 tick}; tick; vwait forever\r");
  check("the compute limit stops an endless loop of timers", screen(s).includes("compute limit"), screen(s));
  s.computeLimit = 1000;
  s.feed("while 1 {}\r");
  check("a new compute limit counts for the next command", s.lastCompute === 1000, String(s.lastCompute));
}

{
  const s = await shell();
  s.vi = true;
  s.feed("puts abc");
  s.feed("\x1b");
  s.feed("0");
  s.feed("w");
  s.feed("D");
  check("vim keys edit the line", s.text()[s.cursor.y].trimEnd().endsWith("puts"), screen(s));
  s.feed("v");
  check("v asks for the editor", s.editorText === "puts ", String(s.editorText));
  s.setLine("puts edited");
  check("setLine puts the text in the line", s.editorText === null && s.text()[s.cursor.y].includes("puts edited"), screen(s));
}

{
  const s = await shell();
  s.feed("set");
  const row = s.cells()[s.cursor.y];
  const at = row.findIndex((c, i) => c.ch === "s" && row[i + 1].ch === "e");
  check("a command name has a color", at >= 0 && row[at].fg !== null, JSON.stringify(row[at]));
  s.resize(40, 8);
  check("a resize keeps the line", s.text()[s.cursor.y].includes("set"), screen(s));
}

console.log(`${count - failed}/${count} shell checks pass`);
// The exit status goes in exitCode, and the process ends when its loop
// is empty. process.exit can hang (#1186): it joins the worker threads
// of V8 before the isolate ends, and a background compile of Maglev on
// one of them can wait for a garbage collection of the main thread,
// which waits in the join.
process.exitCode = failed ? 1 : 0;
