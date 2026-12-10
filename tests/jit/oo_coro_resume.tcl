# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# jit-diff-flags: --allow event
# Differential test (ztcl#2119, oo-22.3 of Tcl): a method that a coroutine
# runs, resumed from a timer of the event loop or from the top level after
# the method that made the coroutine returned. Each coroutine has its own
# calls of methods, so the return of the maker does not remove the call
# of the method of the coroutine.
oo::class create W {
    variable log
    method schedule {name} { coroutine [namespace current]::$name my Work $name }
    method Work {name} {
        after 0 [info coroutine]
        yield
        lappend log "$name: [self] [self method]"
        my Inner $name
    }
    method Inner {name} { lappend log "$name inner: [self method] [self caller]" }
    method log {} { return $log }
}
set w [W new]
$w schedule a
$w schedule b
after 10 {set done 1}
vwait done
foreach line [$w log] { puts [regsub {::oo::Obj\d+} $line OBJ] }
# A resume from the top level, after the maker returned.
oo::class create V {
    method make {} { coroutine ::vc my Run }
    method Run {} { yield; return [self method] }
}
[V new] make
puts [vc]
