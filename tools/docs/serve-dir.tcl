# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Serves the files of a folder on 127.0.0.1 until the process ends, for a
# check of the built site in a browser (.github/workflows/docs.yml).
#
#   zig-out/bin/ztcl --allow file,channels,socket,event --tclsh tools/docs/serve-dir.tcl DIR PORT
#
# PORT 0 gives a free port. The first line of the output is the URL. The
# server is that of tools/lib/serve.tcl.

source [file join [file dirname [file normalize [info script]]] .. lib serve.tcl]
if {[llength $argv] != 2 || ![file isdirectory [lindex $argv 0]] || ![string is digit -strict [lindex $argv 1]]} {
    puts stderr "usage: serve-dir.tcl DIR PORT"
    exit 2
}
lassign $argv dir port
puts [serve::start $dir -port $port]/
flush stdout
vwait forever
