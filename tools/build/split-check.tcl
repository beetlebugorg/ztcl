# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Proves that a split of Zig files moves code and changes nothing. It
# compares each file of src/ that differs between the commit BASE and the
# work tree, as two bags of top declarations (a function, a constant, a
# test, a `comptime` block) with the comments before each one.
#
#   ztcl --allow file,channels,exec,env --tclsh tools/build/split-check.tcl ?BASE?
#
# BASE is origin/main by default. The check is ok when each declaration of
# the old files is in the new files the same number of times, with the
# same text, and nothing is new. It leaves out, and counts:
#   - a word `pub` at the start of a line, which a moved declaration or a
#     member of it can need,
#   - the header of a file (`//!`),
#   - an import (`const x = @import("x.zig");`), and a name for a
#     declaration of another file (`const f = kit.f;`),
#   - the folder of a path in `@import`, which a move to another folder
#     changes,
#   - a line `_ = @import("x.zig");` in a block, the list of the files.
#     A line that is gone is an error, since the tests of that file then
#     do not run.
# So a change of the order is no difference. The compiler finds a name
# that is missing or that means something else in the new file only when
# the two have other types: read the names that the check prints.

set base [expr {[llength $argv] ? [lindex $argv 0] : "origin/main"}]

# The top declarations of the source `text`: a list of {name text}.
proc decls {text} {
    set out {}
    set lead {}
    set cur {}
    set name {}
    foreach line [split $text \n] {
        if {[string match {//!*} $line]} continue
        if {[regexp {^(?:pub )?(?:export |inline |noinline |extern |threadlocal )*(test|fn|const|var|comptime)\y(.*)} $line -> kind rest]} {
            if {$cur ne ""} {lappend out [list $name [string trimright [join $cur \n]]]}
            set cur [concat $lead]
            lappend cur [regsub {^pub } $line {}]
            set lead {}
            set name [string range "$kind[regsub {\s*[=(:\{].*$} $rest {}]" 0 90]
            if {$kind eq "test"} {set name [string range $line 0 90]}
        } elseif {[string match {//*} $line]} {
            lappend lead $line
        } else {
            if {[llength $lead]} {lappend cur {*}$lead; set lead {}}
            lappend cur [regsub {^(\s+)pub } $line {\1}]
        }
    }
    if {[llength $lead]} {lappend cur {*}$lead}
    if {$cur ne ""} {lappend out [list $name [string trimright [join $cur \n]]]}
    return $out
}

# Adds the declarations of `text`, the source of the file `path`, to `bag`
# (text -> count) and the imports of its blocks to `runs`. `n` is 1 or -1.
proc add {path text n} {
    global bag names runs aliases
    foreach d [decls $text] {
        lassign $d name body
        if {$body eq ""} continue
        if {[regexp {^const \w+ = @import\("[^"]+"\)(\.\w+)*;$} $body]
            || [regexp {^const (\w+) = (?:\w+\.)+(\w+);$} $body -> a b] && $a eq $b} {
            incr aliases $n
            continue
        }
        if {[regexp {^(test|comptime) \{} $body]} {
            foreach {- cond file} [regexp -all -inline -line {^\s*(.*)_ = @import\("([^"]+)"\);$} $body] {
                dict incr runs [string trim "$cond[file normalize [file join [file dirname $path] $file]]"] $n
            }
            set body [regsub -all -line {^\s*.*_ = @import\("[^"]+"\);\n?} $body {}]
            if {[regexp {^(test|comptime) \{\s*\}$} $body]} continue
        }
        set body [regsub -all {@import\("(?:[^"]*/)?([^"/]+\.zig)"\)} $body {@import("\1")}]
        dict incr bag $body $n
        dict set names $body $name
    }
}

set bag {}
set names {}
set runs {}
set aliases 0
set files {}
foreach row [split [exec git diff --no-renames --name-status $base -- src] \n] {
    lassign $row state path
    if {[file extension $path] ne ".zig"} continue
    lappend files $path
    if {$state ne "A"} {add $path [exec -keepnewline git show $base:$path] -1}
    if {$state ne "D"} {
        set f [open $path]
        add $path [read $f] 1
        close $f
    }
}
foreach path [split [exec git ls-files --others --exclude-standard -- src] \n] {
    if {[file extension $path] ne ".zig"} continue
    lappend files $path
    set f [open $path]
    add $path [read $f] 1
    close $f
}
set bad 0
dict for {body n} $bag {
    if {$n == 0} continue
    incr bad
    puts "[expr {$n < 0 ? "gone or changed" : "new or changed "}]  [dict get $names $body]"
}
dict for {file n} $runs {
    if {$n < 0} {incr bad; puts "gone from the list  $file"}
}
puts "split-check: [llength $files] files, [dict size $bag] declarations, $bad differences, $aliases more imports and names"
exit [expr {$bad > 0}]
