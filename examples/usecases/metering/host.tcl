# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#! A host that runs the jobs of several tenants and bills them in compute
#! units.
#!
#! Each tenant has a budget of compute units for the period. Each job asks
#! for a cap: the most units that it can use. The host reserves the cap
#! before the start. When the units left to the tenant are below the cap,
#! the host refuses the job and does not start it. Otherwise the job runs in a
#! thread with its own meter of ztcl::meter. The meter has the cap as its
#! budget, so the thread stops at the cap with the compute-limit error.
#! After the job, the host charges the units of the meter to the tenant,
#! and the units that the job did not use go back.
#!
#! The output is a usage report in JSON: one entry for each job, and the
#! totals of each tenant. The report has only counts that depend on the
#! script: the compute units and the peak memory of each job, with the
#! collector off. The wall time and the CPU time go to a second file, so
#! the report of a second run of the same jobs is the same, byte for byte.
#!
#! Arguments: QUEUE REPORT.json TIMES.json ?-isolation LEVEL?
#! QUEUE is a file with one job on each line: TENANT CAP FILE.

package require ztcl::json

lassign $argv queue_file report_file times_file
set level interp
if {[set i [lsearch $argv -isolation]] >= 0} { set level [lindex $argv $i+1] }

# The tenants and their budgets for the period, in compute units.
set budgets {acme 3000000 globex 2000000 initech 1000000}
dict for {t b} $budgets { set used($t) 0 }

proc readfile {path} {
    set f [open $path]
    set s [read $f]
    close $f
    return $s
}

set jobs {}
set times {}
set records {}
# The seed of the Ed25519 key of the host. A real host keeps its key out
# of the script and uses -sign (Interp.meter_key). This seed is for the
# demo.
set host_seed [string repeat 5a 32]
set seq 0
set f [open $queue_file]
while {[gets $f line] >= 0} {
    if {[string trim $line] eq "" || [string index $line 0] eq "#"} continue
    lassign $line tenant cap file
    incr seq
    set left [expr {[dict get $budgets $tenant] - $used($tenant)}]
    set entry [dict create seq $seq tenant $tenant job [file tail $file] cap $cap left_before $left]
    if {$left < $cap} {
        dict set entry status refused
        dict set entry units 0
        dict set entry mem_peak 0
        dict set entry result "cap $cap is above the $left units left"
        lappend jobs $entry
        puts [format "%-8s %-20s refused   cap %9d, left %9d" $tenant [file tail $file] $cap $left]
        continue
    }
    set m job$seq
    ztcl::meter create $m -tenant $tenant -budget $cap
    set src [readfile $file]
    # A thread with no script waits for sends. The job is one send, so the
    # result or the error comes back to the host. The job gets no
    # capability: no files, no clock, and no threads.
    set t [thread::create -joinable -isolation $level -caps {} -meter $m]
    set code [catch {thread::send $t $src result} err]
    if {$code == 0} { set code $err } else { set result $err }
    catch {thread::release $t}
    catch {thread::join $t}
    set c [ztcl::meter get $m]
    set units [dict get $c units]
    if {$code == 0} {
        set status ok
    } elseif {[string match "*compute limit*" $result]} {
        set status compute-limit
    } elseif {[string match "*too much memory*" $result]} {
        set status memory-limit
    } else {
        set status error
    }
    incr used($tenant) $units
    dict set entry status $status
    dict set entry units $units
    dict set entry mem_peak [dict get $c mem_peak]
    dict set entry result $result
    lappend jobs $entry
    lappend times [dict create seq $seq wall_us [dict get $c wall_us] cpu_us [dict get $c cpu_us]]
    puts [format "%-8s %-20s %-13s %9d units %10d bytes peak  %s" $tenant [file tail $file] $status $units [dict get $c mem_peak] [string range $result 0 40]]
    # A signed usage record of the job: the SHA-256 of the script, the
    # counts, and an Ed25519 signature with the key of the host.
    lappend records [ztcl::meter record $m -tenant $tenant -script $src -key $host_seed]
    ztcl::meter delete $m
}
close $f

# The totals of each tenant.
set tenants {}
dict for {t b} $budgets {
    set n 0
    set refused 0
    foreach j $jobs {
        if {[dict get $j tenant] ne $t} continue
        incr n
        if {[dict get $j status] eq "refused"} { incr refused }
    }
    lappend tenants [dict create tenant $t budget $b used $used($t) left [expr {$b - $used($t)}] jobs $n refused $refused]
}

set job_schema {object {seq int tenant string job string cap int left_before int status string units int mem_peak int result string}}
set tenant_schema {object {tenant string budget int used int left int jobs int refused int}}
set report [ztcl::json encode -schema [list object [list isolation string jobs [list list $job_schema] tenants [list list $tenant_schema]]] \
    [dict create isolation $level jobs $jobs tenants $tenants]]
set out [open $report_file w]
puts $out [ztcl::json pretty $report]
close $out
set out [open $times_file w]
puts $out [ztcl::json encode -schema {list {object {seq int wall_us int cpu_us int}}} $times]
close $out
# The records go to a file of their own: they have times, so they change
# from run to run. Each one must verify with the public key of the host.
set pub [ztcl::meter pubkey $host_seed]
set out [open [file rootname $times_file].records.jsonl w]
set good 0
foreach r $records {
    puts $out $r
    incr good [ztcl::meter verify $r $pub]
}
close $out
puts "records: [llength $records], verified with the public key: $good"
foreach t $tenants {
    puts [format "tenant %-8s budget %9d used %9d left %9d jobs %d refused %d" {*}[concat {*}[lmap k {tenant budget used left jobs refused} {dict get $t $k}]]]
}
