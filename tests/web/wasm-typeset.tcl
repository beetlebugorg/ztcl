# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests the files of the host and ztcl::typeset and ztcl::pdf in the
# WebAssembly builds, in a headless browser: the option `files` of
# Interp.create, binary reads and writes, and a PDF that the page reads
# back with readFile.
#
#   zig build wasm wasm-shell
#   zig-out/bin/ztcl --allow file,channels,exec,socket,package,clock,event --tclsh tests/web/wasm-typeset.tcl zig-out/lib/ztcl.wasm zig-out/lib/ztcl-shell.wasm

source [file join [file dirname [file normalize [info script]]] .. .. tools lib webtest.tcl]
set core [webtest::url [expr {[llength $argv] > 0 ? [lindex $argv 0] : "zig-out/lib/ztcl.wasm"}]]
set site [webtest::url [expr {[llength $argv] > 1 ? [lindex $argv 1] : "zig-out/lib/ztcl-shell.wasm"}]]
set page [webtest::start]

browser suite {
    page $page {
        js "
            const { Interp } = await import('/web/ztcl.mjs');
            const get = async (u) => (await fetch(u)).arrayBuffer();
            globalThis.Interp = Interp;
            globalThis.core = await WebAssembly.compile(await get('$core'));
            globalThis.site = await WebAssembly.compile(await get('$site'));
            globalThis.font = new Uint8Array(await get('/book/fonts/SourceSerif4-Regular.ttf'));
        "
        test "ztcl.wasm: a binary read gives a character for each byte" {
            js {
                globalThis.t = await Interp.create(core, { allow: ["file"], files: { "data/b.bin": Uint8Array.of(0, 0x41, 0x7f, 0x80, 0xc3, 0xff, 0x0a) } });
                globalThis.r = t.eval(`set f [open data/b.bin rb]; set d [read $f]; close $f
    set g [open data/b.bin]; set e [read $g]; close $g
    list [string length $d] [scan [string index $d 5] %c] [string length $e]`);
            }
            # A text read gives the bytes as UTF-8: C3 FF is no character,
            # so the text is one character shorter.
            chk "a binary read gives a character for each byte" {r.ok && r.result === "7 255 6"} {JSON.stringify(r)}
        }
        test "ztcl.wasm has no writes" {
            chk "ztcl.wasm has no writes" {t.eval("catch {open out.txt w} m; set m").result.includes("read-only file system")}
        }
        test "ztcl.wasm has no ztcl::typeset" {
            chk "ztcl.wasm has no ztcl::typeset" {!t.eval("package require ztcl::typeset").ok}
        }
        test "ztcl-shell.wasm breaks lines with a font of the host" {
            js {
                globalThis.t = await Interp.create(site, { allow: ["file"], files: { "book/fonts/SourceSerif4-Regular.ttf": font } });
                globalThis.r = t.eval(`package require ztcl::typeset; package require ztcl::pdf
    set f [open book/fonts/SourceSerif4-Regular.ttf rb]; set data [read $f]; close $f
    set font [ztcl::typeset font load $data]
    set lines [ztcl::typeset break "In olden times when wishing still helped one, there lived a king" -width 120 -font $font -size 10]
    set svg [ztcl::typeset svg "Hello" -width 200 -font $font -size 12 -family "Source Serif 4"]
    set doc [ztcl::pdf create]
    set fn [ztcl::pdf font $doc $data]
    set p [ztcl::pdf page $doc]
    ztcl::pdf text $doc $p $fn 12 72 720 "Hello"
    set o [open out/hello.pdf wb]; puts -nonewline $o [ztcl::pdf bytes $doc]; close $o
    set g [open book/fonts/SourceSerif4-Regular.ttf]; fconfigure $g -translation binary; set e [read $g]; close $g
    list [llength $lines] [string match <svg* $svg] [expr {$e eq $data}]`);
                globalThis.pdf = t.readFile("out/hello.pdf");
                globalThis.head = pdf && new TextDecoder().decode(pdf.slice(0, 5));
                globalThis.tail = pdf && new TextDecoder().decode(pdf.slice(-6));
            }
            chk "ztcl-shell.wasm breaks lines with a font of the host" {r.ok && r.result === "3 1 1"} {JSON.stringify(r)}
            chk "fileNames lists the written file" {t.fileNames().join() === "out/hello.pdf"} {t.fileNames().join()}
            chk "readFile gives the bytes of the PDF" {head === "%PDF-" && tail.includes("%%EOF")} {head + " " + tail}
            chk "the PDF has the bytes of the font" {pdf && pdf.length > 2000 && pdf.some((b) => b >= 0x80)} {String(pdf?.length)}
            chk "readFile of a missing file is null" {t.readFile("nope") === null}
        }
    }
}
