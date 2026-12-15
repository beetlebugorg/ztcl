# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# Differential test: `switch` with a variable subject, no "--", and one
# list of arms. A subject that starts with "-" is still the subject (#2487).
proc pick {x} {
    switch $x {
        -foo {return dash}
        -exact {return exact}
        -- {return dashes}
        a* {return glob}
        default {return other}
    }
}
proc pickGlob {x} {
    switch -glob $x {
        -f* {return dash}
        a* {return glob}
        default {return other}
    }
}
proc pickExact {x} {
    switch -exact $x {-nocase {return opt} b - c {return bc}}
    return none
}
proc count {n} {
    set hits 0
    for {set i 0} {$i < $n} {incr i} {
        set k [expr {$i % 4}]
        switch $k {
            0 {incr hits 1}
            1 {incr hits 10}
            2 {incr hits 100}
        }
    }
    return $hits
}
foreach v {-foo -exact -- abc a* x "" -nocase} {
    puts [list $v [pick $v] [pickGlob $v] [pickExact $v]]
}
puts [pickExact b]
puts [pickExact c]
puts [count 1000]
puts [catch {switch -foo x {x {}}} m]
puts $m
proc bad {x} {switch $x {a}}
puts [catch {bad a} m]
puts $m
