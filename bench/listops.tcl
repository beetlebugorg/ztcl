# List commands on a list of 200 items (#1654): 20,000 calls of each.
# The script prints only the results, never a time, so its output is the
# same in each run and in each mode of jit-diff.
set l {}
for {set i 0} {$i < 200} {incr i} {lappend l item$i}
proc rev {l} {lreverse $l}
proc rng {l} {lrange $l 1 end-1}
proc rep {l} {lreplace $l 100 100 y}
proc ins {l} {linsert $l 100 y}
proc nop {l} {set l}
foreach p {nop rev rng rep ins} {
    for {set i 0} {$i < 20000} {incr i} {set r [$p $l]}
    puts "$p [llength $r]"
}
foreach p {rev rng rep ins} { puts "$p [string length [$p $l]]" }
