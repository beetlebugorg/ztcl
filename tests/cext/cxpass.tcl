# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# interp share and interp transfer of a channel of a C package, to a safe
# child (ztcl#2569).
load $dir/cxpass.so
proc T s {if {[catch {uplevel #0 $s} m]} {return "E{$m}"}; return "ok{$m}"}
foreach op {share transfer} {
  interp create -safe c
  set m [cxchan open]; fconfigure $m -translation lf; puts $m "one\ntwo\nthree\nfour"; seek $m 0; puts [gets $m]
  interp $op {} $m c; puts [T {c eval "gets $m"}]
  if {$op eq "share"} {puts [gets $m]; seek $m 0 end; c eval "puts -nonewline $m five"; seek $m 0; puts [read $m]; close $m} else {interp transfer c $m {}; puts [gets $m]; interp transfer {} $m c}
  puts [T {c eval "seek $m 4; gets $m"}] ; puts [T {c eval "close $m"}]; puts [T {c eval "gets $m"}]; interp delete c
  interp create -safe c; set m [cxchan open]; puts $m abc; interp $op {} $m c; interp delete c; puts [T {seek $m 0; gets $m}]; puts [T {close $m}]
}
