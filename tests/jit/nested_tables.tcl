# A command with a table of names (lassign, foreach, lmap) whose list
# word holds another such command (ztcl#1230).
foreach line {{a b} {c d}} { lassign [lmap v $line { string map {x y} $v }] p q; lappend o1 [list $p $q] }
puts $o1
proc t1 {} { foreach line {{a b} {c d} {e f}} { lassign [lmap v $line { string toupper $v }] p q; lappend o [list $p $q] }; return $o }
proc t2 {} { set o {}; foreach x [lassign {1 2 3} p] y [lmap w {a b} {set w}] { lappend o $x$y }; list $o $p }
proc t3 {} { lmap x [lmap v {a b c} {string repeat $v 2}] { foreach {u} [lassign [list $x 9] k] {}; list $k $u } }
for {set i 0} {$i < 3} {incr i} { puts [t1]; puts [t2]; puts [t3] }
