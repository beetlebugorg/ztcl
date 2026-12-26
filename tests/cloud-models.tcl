# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Checks tools/gen/cloud-models.tcl (issue #1341): the table of the fixture
# equals tools/gen/cloud-models/fixture/ec2.tbl, two runs give the same bytes,
# the exit codes of a wrong command line and bad files, the root= and the
# escapes of a value, and that a folder with only service-2.json gives no
# page and no wait record.
#
#   zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tests/cloud-models.tcl [DIR]
#
# DIR is the folder of tools/fetch/fetch-cloud-models.tcl. With it, the test
# also makes the tables of src/cloud/models/aws/ again and compares the bytes.
#
# The environment variable ZTCL sets the `ztcl` program of the tool.
#
# The test is offline: it reads only the fixture and its own temporary
# files.

source [file join [file dirname [file normalize [info script]]] .. tools lib run.tcl]
set root [file dirname [file dirname [file normalize [info script]]]]
set tool $root/tools/gen/cloud-models.tcl
set ztcl [expr {[info exists ::env(ZTCL)] ? $::env(ZTCL) : "$root/zig-out/bin/ztcl"}]
set fixture $root/tools/gen/cloud-models/fixture
set tmp [run::tmpdir ztcl-cloud-models]
set fail 0

proc ok {what} {puts "ok: $what"}
proc bad {what} {puts "FAIL: $what"; set ::fail 1}
proc put {path text} {
    set f [open $path wb]
    puts -nonewline $f $text
    close $f
}
# Runs the tool and gives a dict: code, out, err.
proc tool {args} {
    global tool
    set r [run::split -cwd [pwd] $::ztcl --allow file,channels --tclsh $tool {*}$args]
    # On Windows, stderr has the line ends of the system.
    dict set r err [string map {\r\n \n} [dict get $r err]]
    return $r
}
proc showdiff {want got} {
    catch {exec diff -u $want $got} d
    puts $d
}

set r [tool $fixture ec2]
put $tmp/ec2.tbl [dict get $r out]
put $tmp/ec2.want.err "cloud-models: skip the pages of DescribeOther\ncloud-models: skip the waiter InstanceExists\n"
put $tmp/ec2.err [dict get $r err]
if {[dict get $r out] eq [run::readBinary $fixture/ec2.tbl]} {
    ok "the fixture table"
} else {
    bad "the fixture table"
    showdiff $fixture/ec2.tbl $tmp/ec2.tbl
}
if {[dict get $r err] eq [run::readBinary $tmp/ec2.want.err]} {
    ok "the warnings of the fixture"
} else {
    bad "the warnings of the fixture"
    showdiff $tmp/ec2.want.err $tmp/ec2.err
}

if {[dict get [tool $fixture ec2] out] eq [dict get $r out]} {
    ok "two runs give the same bytes"
} else {
    bad "two runs give the same bytes"
}

set r [tool]
if {[dict get $r code] == 2 && [string trimright [dict get $r err] \n] eq "usage: cloud-models.tcl FOLDER SERVICE"} {
    ok "no arguments exits 2 with the usage"
} else {
    bad "no arguments: status [dict get $r code], stderr [dict get $r err]"
}

file mkdir $tmp/missing
set r [tool $tmp/missing ec2]
if {[dict get $r code] == 1} {
    ok "a folder with no service-2.json exits 1"
} else {
    bad "a folder with no service-2.json: status [dict get $r code]"
}

file mkdir $tmp/badjson
put $tmp/badjson/service-2.json "{not json\n"
set r [tool $tmp/badjson ec2]
if {[dict get $r code] == 1} {
    ok "a service-2.json that is not JSON exits 1"
} else {
    bad "a service-2.json that is not JSON: status [dict get $r code]"
}

file mkdir $tmp/only
put $tmp/only/service-2.json {{
 "metadata":{"apiVersion":"2020-01-01","endpointPrefix":"only","protocol":"rest-xml"},
 "operations":{
  "DoThing":{"http":{"method":"POST","requestUri":"/"},"input":{"shape":"X","locationName":"Root"},"output":{"shape":"Y"}}
 },
 "shapes":{
  "X":{"type":"structure","members":{"Weird":{"shape":"Y","locationName":"a b=c%"}}},
  "Y":{"type":"structure","members":{}}
 }
}
}
set tbl [dict get [tool $tmp/only only] out]
set lines [split $tbl \n]
if {"op DoThing POST / in=X out=Y wrap=- root=Root" in $lines} {
    ok "root=Root is at the end of the op record"
} else {
    bad "root=Root is at the end of the op record"
    puts $tbl
}
if {"m Weird Y in=a%20b%3Dc%25 out=a%20b%3Dc%25" in $lines} {
    ok "a member locationName escapes space, =, and %"
} else {
    bad "a member locationName escapes space, =, and %"
    puts $tbl
}
if {[regexp -line {^(page|wait) } $tbl]} {
    bad "a folder with only service-2.json gives no page and no wait record"
    puts $tbl
} else {
    ok "a folder with only service-2.json gives no page and no wait record"
}

# The forms of the model of S3: the flag of a flat list is on the list, and
# the namespace is on a member. A namespace with a prefix is no candidate.
file mkdir $tmp/s3
set ns {"xmlNamespace":{"uri":"http://x/"}}
set model {{
 "metadata":{"endpointPrefix":"s3","protocol":"rest-xml"},
 "operations":{"Op":{"http":{"method":"PUT","requestUri":"/"},"input":{"shape":"X"}}},
 "shapes":{
  "X":{"type":"structure","members":{"L":{"shape":"L",@NS@},"P":{"shape":"L","xmlNamespace":{"prefix":"xsi","uri":"http://y/"}},"N":{"shape":"N",@NS2@}}},
  "L":{"type":"list","member":{"shape":"S"},"flattened":true},
  "N":{"type":"list","member":{"shape":"S"}},
  "S":{"type":"string"}
 }
}}
foreach {ns2 want} [list $ns http://x/ {"xmlNamespace":{"uri":"http://z/"}} -] {
    put $tmp/s3/service-2.json [string map [list @NS@ $ns @NS2@ $ns2] $model]
    set lines [split [dict get [tool $tmp/s3 s3] out] \n]
    if {[lindex $lines 2 end] eq "xmlns=$want" && "shape L list S flat" in $lines && "shape N list S" in $lines} {
        ok "a flat list, and xmlns=$want"
    } else {
        bad "a flat list, and xmlns=$want"
        puts [join $lines \n]
    }
}

# An operation with a host prefix or another signature is left out, with its
# pages and waiters. A deprecated member with the name of another one is left
# out. A paginator can have two results, and no expression as a token.
file mkdir $tmp/skip
put $tmp/skip/service-2.json {{
 "metadata":{"endpointPrefix":"s","protocol":"rest-xml"},
 "operations":{
  "Host":{"http":{"method":"POST","requestUri":"/"},"input":{"shape":"X"},"endpoint":{"hostPrefix":"{A}."}},
  "Bearer":{"http":{"method":"POST","requestUri":"/"},"authtype":"bearer"},
  "Open":{"http":{"method":"POST","requestUri":"/"},"authtype":"none"},
  "Open2":{"http":{"method":"POST","requestUri":"/"},"auth":["smithy.api#noAuth"]},
  "Raw":{"http":{"method":"POST","requestUri":"/"},"input":{"shape":"Y"},"authtype":"v4-unsigned-body"}
 },
 "shapes":{
  "X":{"type":"structure","members":{}},
  "Y":{"type":"structure","members":{"Old":{"shape":"S","locationName":"N","deprecated":true},"New":{"shape":"S","locationName":"N"},"Alone":{"shape":"S","deprecated":true}}},
  "S":{"type":"string"}
 }
}}
put $tmp/skip/paginators-1.json {{"pagination":{
 "Host":{"input_token":"A","output_token":"B","result_key":"C"},
 "Open":{"input_token":"A","output_token":"B || C[-1].D","result_key":"C"},
 "Raw":{"input_token":"A","output_token":"B","result_key":["C","D"]}
}}}
put $tmp/skip/waiters-2.json {{"waiters":{"W":{"operation":"Host","delay":1,"maxAttempts":1,"acceptors":[]}}}}
set r [tool $tmp/skip s]
set want {
    "op Open POST / in=- out=- wrap=- auth=none"
    "op Open2 POST / in=- out=- wrap=- auth=none"
    "op Raw POST / in=Y out=- wrap=-"
    "shape S string"
    "shape Y structure"
    "m New S in=N out=N"
    "m Alone S"
    "page Raw in=A out=B limit=- result=C,D"
}
if {[lrange [split [string trim [dict get $r out]] \n] 3 end] eq [list {*}$want] && [dict get $r err] eq "cloud-models: skip the operation Bearer: its signature is not v4
cloud-models: skip the operation Host: it has a host prefix
cloud-models: skip the member Y.Old: another member has its name
cloud-models: skip the pages of Host
cloud-models: skip the pages of Open
cloud-models: skip the waiter W
"} {
    ok "the operations, members, and pages that are left out"
} else {
    bad "the operations, members, and pages that are left out"
    puts [dict get $r out][dict get $r err]
}

if {[llength $argv] == 1} {
    foreach service {ec2 s3 sts} {
        set r [tool [file join [lindex $argv 0] $service] $service]
        if {[dict get $r code] == 0 && [dict get $r out] eq [run::readBinary $root/src/cloud/models/aws/$service.tbl]} {
            ok "the table of $service"
        } else {
            bad "the table of $service"
        }
    }
}

file delete -force $tmp
run::cleanup
exit $fail
