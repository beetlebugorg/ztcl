# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests the shell of ztcl-shell.wasm (src/wasm_shell.zig) through
# web/ztcl-shell.mjs in a headless browser: completion of commands,
# subcommands, variables, and file names, the history, the vim keys, the
# colors, the editor key, and the compute limit.
#
#   zig build wasm-shell
#   zig-out/bin/ztcl --allow file,channels,exec,socket,package,clock,event --tclsh tests/web/wasm-shell.tcl zig-out/lib/ztcl-shell.wasm

source [file join [file dirname [file normalize [info script]]] .. .. tools lib webtest.tcl]
set wasm [webtest::url [expr {[llength $argv] > 0 ? [lindex $argv 0] : "zig-out/lib/ztcl-shell.wasm"}]]
set page [webtest::start]

browser suite {
    page $page {
        js "
            const { Shell } = await import('/web/ztcl-shell.mjs');
            const mod = await WebAssembly.compile(await (await fetch('$wasm')).arrayBuffer());
            globalThis.shell = (opts = {}) => Shell.create(mod, { cols: 60, rows: 12, computeLimit: 100_000, ...opts });
            globalThis.screen = (s) => s.text().join('\\n');
            // The region under the command: a thin rule, then the hint row.
            globalThis.rule = (s) => /^─+$/.test(s.text()\[s.cursor.y + 1\]);
            globalThis.hint = (s) => s.text()\[s.cursor.y + 2\];
        "
        test "completion, the history, and puts" -timeout 60000 {
            js {globalThis.s = await shell();}
            js {s.feed("set answer 42\r");}
            chk {a command prints its result} {screen(s).includes("42")} {screen(s)}
            js {s.feed("pu\t");}
            chk {Tab completes a command} {s.text()[s.cursor.y] === "% puts" && s.cursor.x === 7} {screen(s)}
            js {s.feed("\x15string tou\t");}
            chk {Tab completes a subcommand} {s.text()[s.cursor.y] === "% string toupper" && s.cursor.x === 17} {screen(s)}
            js {s.feed("\x15puts $ans\t");}
            chk {Tab completes a variable} {s.text()[s.cursor.y].includes("$answer")} {screen(s)}
            js {s.feed("\x15lre\t");}
            chk {Tab with many matches shows a menu} {screen(s).includes("lrepeat") && screen(s).includes("of 4 · Tab next")} {screen(s)}
            js {s.feed("\x15\x10");}
            chk {Ctrl-P gives the last command} {s.text()[s.cursor.y].includes("set answer 42")} {screen(s)}
            js {s.feed("\x15puts hi\r");}
            chk {puts writes a line} {s.text().some((l) => l === "hi")} {screen(s)}
        }

        test "files of the shell" -timeout 60000 {
            js {globalThis.s = await shell({ files: { "hello.tcl": "puts hello\n", "lib/fib.tcl": "proc fib n {}\n" } });}
            js {s.feed("source he\t");}
            chk {Tab completes a file name} {s.text()[s.cursor.y].includes("source hello.tcl")} {screen(s)}
            js {s.feed("\r");}
            chk {source runs a file} {s.text().some((l) => l === "hello")} {screen(s)}
            js {s.feed("source li\t");}
            chk {Tab completes a folder with a slash} {s.text()[s.cursor.y].includes("source lib/")} {screen(s)}
            js {s.feed("\x15glob */*\r");}
            chk {glob gives the files of a folder} {screen(s).includes("lib/fib.tcl")} {screen(s)}
            # In the place of a subcommand, Tab gives subcommands only (#1130).
            js {s.feed("string he\t");}
            chk {Tab after a subcommand prefix lists no file} {s.text()[s.cursor.y] === "% string he" && !s.text().slice(s.cursor.y).some((l) => l.includes("hello.tcl"))} {screen(s)}
            # The folder lib/ and the subcommand library both start with li.
            js {s.feed("\x15info li\t");}
            chk {Tab gives the subcommand and not the folder} {s.text()[s.cursor.y] === "% info library"} {screen(s)}
            js {s.feed("\x15");}
        }

        test "the compute limit" -timeout 60000 {
            js {globalThis.s = await shell();}
            chk {no result before the first command} {s.lastResult === null} {String(s.lastResult)}
            js {s.feed("while 1 {}\r");}
            chk {the compute limit stops a loop} {screen(s).includes("compute limit")} {screen(s)}
            chk {the last command used the compute limit} {s.lastCompute === 100_000} {String(s.lastCompute)}
            js {s.feed("expr {6*7}\r");}
            chk {a command after the limit runs} {s.text().some((l) => l === "42")} {screen(s)}
            chk {a short command uses few compute units} {s.lastCompute > 0 && s.lastCompute < 100} {String(s.lastCompute)}
            chk {lastResult is the result of the last command} {s.lastResult === "42"} {String(s.lastResult)}
            js {s.feed("error boom\r");}
            chk {an error keeps the last result} {s.lastResult === "42"} {String(s.lastResult)}
        }

        test "the usage line" -timeout 60000 {
            js {globalThis.s = await shell({ cols: 70 });}
            js {s.feed("lsort -dic\t");}
            chk {Tab completes an option from the command table} {s.text()[s.cursor.y] === "% lsort -dictionary"} {screen(s)}
            chk {a thin rule starts the region under the command} {rule(s)} {screen(s)}
            # The usage line: the synopsis with the number of the argument, the
            # option at the cursor, and the options with a mark on each one given.
            chk {the usage line marks an option that is given} {s.text()[s.cursor.y + 3].includes("-dictionary ✓")} {screen(s)}
            js {s.feed("\x15lsort -dic");}
            chk {the usage line gives the line of the option at the cursor} {hint(s).startsWith("lsort ?OPTION ...? LIST   option") && s.text()[s.cursor.y + 3].startsWith("-dictionary  Compares")} {screen(s)}
            js {s.feed("\x15lsort ");}
            chk {the usage line gives the synopsis and the number of the argument} {hint(s) === "lsort ?OPTION ...? LIST   argument 1 of 1"} {screen(s)}
            js {s.feed("\x15regsub -all {[aeiou]} $text ");}
            chk {the usage line counts the arguments after the options} {hint(s).endsWith("argument 3 of 3–4")} {screen(s)}
            js {s.feed("a b ");}
            chk {the usage line marks the end of the arguments} {hint(s).endsWith("no more arguments")} {screen(s)}
            js {s.feed("\x15string ran\t");}
            chk {Tab completes a subcommand from the command table} {s.text()[s.cursor.y] === "% string range"} {screen(s)}
            js {s.feed(" ");}
            chk {the hint row shows the subcommand} {hint(s).startsWith("string range STRING FIRST LAST  ")} {screen(s)}
            js {s.feed("\x15dict ");}
            chk {a long hint ends at the edge of the screen} {s.text().every((l) => l.length <= 70)} {screen(s)}
        }

        test "the menu at the word" -timeout 60000 {
            # The menu at the word: the mark of the kind, the name, one line of the
            # reference, and a footer; Tab, Shift-Tab, Enter, Esc, and typing.
            js {globalThis.s = await shell({ cols: 90, rows: 24 });}
            js {s.feed("string ma\t");}
            js {globalThis.row = s.text()[s.cursor.y + 1];}
            chk {the menu starts at the column of the word} {row.slice(0, 10).trim() === "" && row.indexOf("› map") === 10} {screen(s)}
            chk {a row of the menu has one line of the reference} {row.includes("Replaces each key of a list")} {screen(s)}
            chk {the footer of the menu has the count and the keys} {s.text()[s.cursor.y + 3].includes("2 of 2 · Tab next  Shift-Tab back")} {screen(s)}
            chk {the menu has no rule over it} {!screen(s).includes("───")} {screen(s)}
            js {s.feed("\t");}
            chk {Tab selects the first item} {s.text()[s.cursor.y] === "% string map"} {screen(s)}
            js {s.feed("\t");}
            chk {Tab again selects the next item} {s.text()[s.cursor.y] === "% string match"} {screen(s)}
            js {s.feed("\x1b[Z");}
            chk {Shift-Tab selects the item before} {s.text()[s.cursor.y] === "% string map"} {screen(s)}
            js {s.feed("\r");}
            chk {Enter keeps the item in the line and runs no command} {s.text()[s.cursor.y] === "% string map" && !screen(s).includes("Tab next") && s.lastResult === null} {screen(s)}
            js {s.feed("\x15lre\t");}
            js {s.feed("p");}
            chk {a typed letter filters the menu} {s.text()[s.cursor.y] === "% lrep" && screen(s).includes("2 of 2") && !screen(s).includes("lremove")} {screen(s)}
            js {s.feed("\x1b");}
            chk {Esc closes the menu and keeps the word} {s.text()[s.cursor.y] === "% lrep" && !screen(s).includes("Tab next")} {screen(s)}
            js {s.feed("\x15");}
        }

        test "the help view" -timeout 60000 {
            # The help view: F1, Alt-H, and ?word open the entry of the command on
            # the alternate screen; Tab selects an example, Enter puts it in the
            # line, and Escape gives back the screen as it was.
            js {globalThis.s = await shell({ cols: 80, rows: 30 });}
            js {s.feed("puts before\r");}
            js {s.feed("lsort ");}
            js {s.feed("\x1bOP");}
            js {globalThis.help = screen(s);}
            chk {F1 opens the help of the command at the cursor} {s.text()[0].startsWith("lsort  command reference") && help.includes("Gives a sorted copy of a list.") && help.includes("-dictionary")} {help}
            chk {the help has the examples of the reference} {help.includes("Examples") && help.includes("lsort -integer {10 9 100}  → 9 10 100")} {help}
            chk {the help has the row of its keys} {s.text()[29].includes("Esc back to the line")} {help}
            js {s.feed("\t\t\r");}
            chk {Enter puts the selected example in the line} {s.text()[s.cursor.y] === "% lsort {10 9 100}" && s.text()[0] === "% puts before"} {screen(s)}
            js {s.feed("\x1bh");}
            chk {Alt-H opens the help too} {s.text()[0].startsWith("lsort  command reference")} {screen(s)}
            js {s.feed("\x1b");}
            chk {Escape gives back the screen and the line} {s.text()[0] === "% puts before" && s.text()[s.cursor.y] === "% lsort {10 9 100}"} {screen(s)}
            js {globalThis.before = s.lastResult;}
            js {s.feed("\x15?string\r");}
            chk {?word opens the help of the word, and runs no command} {s.text()[0].startsWith("string  command reference") && s.lastResult === before} {screen(s)}
            js {s.feed("q");}
            chk {q closes the help with an empty line} {s.text()[s.cursor.y] === "%"} {screen(s)}
        }

        test "files in memory, timers, and channels" -timeout 60000 {
            js {globalThis.s = await shell({ files: { "notes.json": "[1]\n" } });}
            js {globalThis.last = (cmd) => (s.feed(cmd + "\r"), s.lastResult);}
            chk {open w writes a file in memory} {last("set f [open notes.json w]; puts $f {[2]}; close $f; set f [open notes.json]; set t [read $f]; close $f; set t") === "[2]\n"} {screen(s)}
            chk {a file opened with a appends} {last("set f [open log.txt a]; puts $f one; close $f; set f [open log.txt a]; puts -nonewline $f two; close $f; set f [open log.txt]; set t [read $f]; close $f; set t") === "one\ntwo"} {screen(s)}
            chk {glob gives a written file} {last("lsort [glob *]") === "log.txt notes.json"} {screen(s)}
            chk {a path outside the mount is an error} {last("catch {open /etc/x w} m; set m") === 'couldn\'t open "/etc/x": permission denied'} {screen(s)}
            chk {after and vwait run on the virtual clock} {last("set l {}; after 200 {lappend l b}; after 100 {lappend l a}; after 300 {set done 1}; vwait done; set l") === "a b"} {screen(s)}
            chk {vwait with no event gives an error} {last("catch {vwait nothing} m; set m").includes("would wait forever")} {screen(s)}
            chk {chan pipe gives a pair of channels} {last("lassign [chan pipe] r w; fconfigure $w -buffering line; puts $w hello; gets $r") === "hello"} {screen(s)}
            chk {a line with no end blocks} {last("puts -nonewline $w hi; flush $w; list [gets $r x] [fblocked $r]") === "-1 1"} {screen(s)}
            chk {a readable handler runs in vwait} {last("fileevent $r readable {set got [gets $r]}; puts $w { there}; vwait got; set got") === "hi there"} {screen(s)}
            chk {close of the writer gives eof} {last("fileevent $r readable {}; close $w; list [gets $r] [eof $r]") === "{} 1"} {screen(s)}
            js {s.feed("proc tick {} {after 10 tick}; tick; vwait forever\r");}
            chk {the compute limit stops an endless loop of timers} {screen(s).includes("compute limit")} {screen(s)}
            js {s.computeLimit = 1000;}
            js {s.feed("while 1 {}\r");}
            chk {a new compute limit counts for the next command} {s.lastCompute === 1000} {String(s.lastCompute)}
        }

        test "vim keys and the editor" -timeout 60000 {
            js {globalThis.s = await shell();}
            js {s.vi = true;}
            js {s.feed("puts abc");}
            js {s.feed("\x1b");}
            js {s.feed("0");}
            js {s.feed("w");}
            js {s.feed("D");}
            chk {vim keys edit the line} {s.text()[s.cursor.y].trimEnd().endsWith("puts")} {screen(s)}
            js {s.feed("v");}
            chk {v asks for the editor} {s.editorText === "puts "} {String(s.editorText)}
            js {s.setLine("puts edited");}
            chk {setLine puts the text in the line} {s.editorText === null && s.text()[s.cursor.y].includes("puts edited")} {screen(s)}
        }

        test "colors and resize" -timeout 60000 {
            js {globalThis.s = await shell();}
            js {s.feed("set");}
            js {globalThis.row = s.cells()[s.cursor.y];}
            js {globalThis.at = row.findIndex((c, i) => c.ch === "s" && row[i + 1].ch === "e");}
            chk {a command name has a color} {at >= 0 && row[at].fg !== null} {JSON.stringify(row[at])}
            js {s.resize(40, 8);}
            chk {a resize keeps the line} {s.text()[s.cursor.y].includes("set")} {screen(s)}
        }

    }
}
