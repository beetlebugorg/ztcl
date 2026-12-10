# The prelude of tools/suite/thread-tests.tcl -p prelude/process.tcl: each thread::create
# with no -isolation option runs its thread in a process
# (-isolation process). The pools of tpool keep their threads.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
rename thread::create ::thread::create_interp
proc thread::create {args} {
    if {"-isolation" ni $args} {set args [linsert $args 0 -isolation process]}
    tailcall ::thread::create_interp {*}$args
}
