# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Runs tests/llm/agent.tcl against a real local model, for example
# llama-server with its OpenAI-compatible API:
#
#   ZTCL_TEST_LLM=http://127.0.0.1:8090/v1 [ZTCL_TEST_MODEL=name] \
#     zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/test/agent-llm.tcl
#
# With no ZTCL_TEST_LLM it prints "skip" and exits with 0. The endpoint
# must be a loopback address. CI does not run it.

if {![info exists ::env(ZTCL_TEST_LLM)] || $::env(ZTCL_TEST_LLM) eq ""} {
    puts "skip: no ZTCL_TEST_LLM"
    exit 0
}
set url $::env(ZTCL_TEST_LLM)
if {![string match {http://127.0.0.1:*} $url] && ![string match {http://localhost:*} $url]} {
    puts stderr "ZTCL_TEST_LLM must be a loopback URL"
    exit 2
}
set model [expr {[info exists ::env(ZTCL_TEST_MODEL)] && $::env(ZTCL_TEST_MODEL) ne "" ? $::env(ZTCL_TEST_MODEL) : "local"}]
set here [file dirname [file dirname [file normalize [info script]]]]
set tmp [expr {[info exists ::env(TMPDIR)] ? $::env(TMPDIR) : "/tmp"}]
set root [file join $tmp ztcl-llm.[pid]]
file mkdir $root
file copy -force [file join $here .. tests llm agent.tcl] $root
set rc [catch {
    cd $root
    exec [file normalize [file join $here .. zig-out bin ztcl]] --allow thread,event,socket,channels,meter --root $root --tclsh agent.tcl $url $model >@stdout 2>@stderr
} err opts]
cd /
file delete -force $root
if {$rc} {
    set ec [dict get $opts -errorcode]
    exit [expr {[lindex $ec 0] eq "CHILDSTATUS" ? [lindex $ec 2] : 1}]
}
exit 0
