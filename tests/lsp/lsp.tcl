# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Starts `ztcl lsp` through a pipe and sends it the messages of a short
# editor session: initialize, didOpen, documentSymbol, definition, hover,
# completion, signature help, diagnostics, references, call hierarchy, implementation, workspace/symbol,
# shutdown, and exit. It checks each answer. It also runs the Claude Code
# wrapper tools/claude/plugins/ztcl-lsp/bin/ztcl-lsp.
#
#   zig-out/bin/ztcl --allow file,channels,exec --tclsh tests/lsp/lsp.tcl [ztcl]
#
# The default program is zig-out/bin/ztcl.

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set ztcl [expr {[llength $argv] ? [lindex $argv 0] : [file join $top zig-out bin ztcl]}]
set fail 0
set seq 0

proc check {name ok {detail ""}} {
    if {$ok} {
        puts "ok: $name"
    } else {
        puts "FAIL: $name $detail"
        set ::fail 1
    }
}

# send BODY: writes one framed message.
proc send {body} {
    set b [encoding convertto utf-8 $body]
    puts -nonewline $::ch "Content-Length: [string length $b]\r\n\r\n$b"
    flush $::ch
}

# recv: reads one framed message and returns its text.
proc recv {} {
    set len 0
    while {[gets $::ch line] >= 0} {
        set line [string trimright $line \r]
        if {$line eq ""} break
        regexp -nocase {^Content-Length:\s*(\d+)} $line -> len
    }
    if {$len == 0} {error "no message"}
    return [encoding convertfrom utf-8 [read $::ch $len]]
}

# request METHOD PARAMS: sends a request and returns its response.
# A notification that comes first goes to ::notes.
proc request {method params} {
    set id [incr ::seq]
    send "\{\"jsonrpc\":\"2.0\",\"id\":$id,\"method\":\"$method\",\"params\":$params\}"
    while 1 {
        set m [recv]
        if {[regexp {^\{"jsonrpc":"2.0","id":(\d+),} $m -> got] && $got == $id} {return $m}
        lappend ::notes $m
    }
}

proc notify {method params} {
    send "\{\"jsonrpc\":\"2.0\",\"method\":\"$method\",\"params\":$params\}"
}

set ch [open |[list $ztcl lsp 2>@stderr] r+]
chan configure $ch -translation binary -buffering full
set notes {}

set r [request initialize {{"rootUri":null,"capabilities":{}}}]
check initialize [string match {*"definitionProvider":true*} $r] $r
notify initialized {{}}

# jstr TEXT: a JSON string with the escapes that the text needs.
proc jstr {t} {
    set t [string map [list \\ \\\\ \" \\\" \n \\n] $t]
    set o ""
    foreach c [split $t ""] {
        scan $c %c n
        if {$n > 65535} {
            set n [expr {$n - 0x10000}]
            append o [format {\u%04x\u%04x} [expr {0xd800 + ($n >> 10)}] [expr {0xdc00 + ($n & 0x3ff)}]]
        } elseif {$n > 126} {
            append o [format {\u%04x} $n]
        } else {
            append o $c
        }
    }
    return "\"$o\""
}

set text "# Adds two numbers.\nproc add {a b} \{\n    expr \{\$a + \$b\}\n\}\nnamespace eval util \{\n    proc run \{\} \{ add 1 2 \}\n\}\nadd 1 2\nputs \"\U1F600\" ; add 3 4\n"
notify textDocument/didOpen "\{\"textDocument\":\{\"uri\":\"file:///t/a.tcl\",\"languageId\":\"tcl\",\"version\":1,\"text\":[jstr $text]\}\}"

set r [request textDocument/documentSymbol {{"textDocument":{"uri":"file:///t/a.tcl"}}}]
check documentSymbol-add [string match {*"name":"add"*"kind":12*} $r] $r
check documentSymbol-namespace [string match {*"name":"util"*"kind":3*"children":\[\{"name":"run"*} $r] $r
check diagnostics-clean [expr {[lsearch -glob $notes {*publishDiagnostics*"diagnostics":\[\]*}] >= 0}] $notes

# `add` at line 7 (0-based), column 1.
set r [request textDocument/definition {{"textDocument":{"uri":"file:///t/a.tcl"},"position":{"line":7,"character":1}}}]
check definition [string match {*"uri":"file:///t/a.tcl"*"start":{"line":1,"character":5}*} $r] $r
# After an emoji (2 UTF-16 units, 4 bytes) the column counts UTF-16 units.
set r [request textDocument/definition {{"textDocument":{"uri":"file:///t/a.tcl"},"position":{"line":8,"character":14}}}]
check definition-utf16 [string match {*"line":1,"character":5*} $r] $r

set r [request textDocument/hover {{"textDocument":{"uri":"file:///t/a.tcl"},"position":{"line":7,"character":1}}}]
check hover-proc [expr {[string match {*proc add {a b}*} $r] && [string match {*Adds two numbers.*} $r]}] $r
set r [request textDocument/hover {{"textDocument":{"uri":"file:///t/a.tcl"},"position":{"line":8,"character":1}}}]
check hover-builtin [string match {*puts*} $r] $r

# Line 5 is `    proc run {} { add 1 2 }`.
set r [request textDocument/completion {{"textDocument":{"uri":"file:///t/a.tcl"},"position":{"line":5,"character":20}}}]
check completion [string match {*"label":"add","kind":3,"detail":"proc add {a b}"*} $r] $r
set r [request textDocument/signatureHelp {{"textDocument":{"uri":"file:///t/a.tcl"},"position":{"line":5,"character":24}}}]
check signature-help [string match {*"label":"add a b"*"activeParameter":1*} $r] $r

set r [request workspace/symbol {{"query":"ru"}}]
check workspace-symbol [string match {*"name":"util::run"*} $r] $r

# References, call hierarchy, and implementation on the document of the session.
set text2 "proc helper \{\} \{\}\nproc run \{\} \{ helper; if \{\[helper\] > 0\} \{ helper \} \}\noo::class create C \{\n  method a \{\} \{ my b \}\n  method b \{\} \{\}\n\}\nhelper\n"
notify textDocument/didOpen "\{\"textDocument\":\{\"uri\":\"file:///t/b.tcl\",\"languageId\":\"tcl\",\"version\":1,\"text\":[jstr $text2]\}\}"
set r [request textDocument/references {{"textDocument":{"uri":"file:///t/b.tcl"},"position":{"line":0,"character":6},"context":{"includeDeclaration":false}}}]
check references [expr {[regexp -all {"range"} $r] == 4}] $r
set r [request textDocument/references {{"textDocument":{"uri":"file:///t/b.tcl"},"position":{"line":0,"character":6},"context":{"includeDeclaration":true}}}]
check references-decl [expr {[regexp -all {"range"} $r] == 5}] $r
set r [request textDocument/prepareCallHierarchy {{"textDocument":{"uri":"file:///t/b.tcl"},"position":{"line":1,"character":6}}}]
check prepare-call [string match {*"name":"run"*"kind":12*} $r] $r
set r [request callHierarchy/incomingCalls {{"item":{"uri":"file:///t/b.tcl","selectionRange":{"start":{"line":0,"character":5},"end":{"line":0,"character":11}}}}}]
check incoming [expr {[regexp -all {"from"} $r] == 1 && [string match {*"name":"run"*} $r]}] $r
set r [request callHierarchy/outgoingCalls {{"item":{"uri":"file:///t/b.tcl","selectionRange":{"start":{"line":1,"character":5},"end":{"line":1,"character":8}}}}}]
check outgoing [expr {[regexp -all {"to"} $r] == 1 && [string match {*"name":"helper"*} $r]}] $r
set r [request textDocument/implementation {{"textDocument":{"uri":"file:///t/b.tcl"},"position":{"line":3,"character":19}}}]
check implementation [string match {*"start":{"line":4,"character":9}*} $r] $r
notify textDocument/didClose {{"textDocument":{"uri":"file:///t/b.tcl"}}}
set m [recv]

notify textDocument/didChange "\{\"textDocument\":\{\"uri\":\"file:///t/a.tcl\",\"version\":2\},\"contentChanges\":\[\{\"text\":[jstr "proc broken \{\} \{\n puts hi\n"]\}\]\}"
set m [recv]
check diagnostics-error [expr {[string match {*publishDiagnostics*} $m] && [string match {*"severity":1*} $m]}] $m

# A message with a bad header and a broken body must not stop the server.
puts -nonewline $ch "Content-Length: x\r\n\r\n"
send "not json"
set m [recv]
check bad-body [string match {*-32700*} $m] $m
set r [request textDocument/hover {{"textDocument":{"uri":"file:///t/a.tcl"},"position":{"line":0,"character":1}}}]
check alive-after-bad-input [string match {*"result"*} $r] $r

set r [request shutdown null]
check shutdown [string match {*"result":null*} $r] $r
notify exit {}
close $ch

# The wrapper of the Claude Code plugin starts the program of the project.
set wrapper [file join $top tools claude plugins ztcl-lsp bin ztcl-lsp]
set env(CLAUDE_PROJECT_DIR) $top
set ch [open |[list $wrapper 2>@stderr] r+]
chan configure $ch -translation binary -buffering full
set r [request initialize {{"rootUri":null,"capabilities":{}}}]
check wrapper-initialize [string match {*"callHierarchyProvider":true*} $r] $r
set r [request shutdown null]
check wrapper-shutdown [string match {*"result":null*} $r] $r
notify exit {}
close $ch
puts [expr {$fail ? "FAILED" : "all ok"}]
exit $fail
