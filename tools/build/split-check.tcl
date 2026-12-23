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
#   - a line `_ = @import("x.zig");` in a block, the list of the files.
#     A line that is gone is an error, since the tests of that file then
#     do not run.
# So a change of the order is no difference. The path of an `@import` is
# compared as the file that it names, so a move to another folder can
# change its text.
#
# The compiler finds a name that is missing in the new file, but not a name
# that now means another declaration of the same type. So the check also
# takes each file that got a declaration of an old file, and each top name
# of both files that the moved code has. The name must lead to the same file or to the same
# text, through each import and each short name on the way.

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

# The file that `file` names in an `@import` of the file `path`. A module
# such as "std" keeps its name.
proc target {path file} {
    if {[file extension $file] ne ".zig"} {return $file}
    set parts {}
    foreach p [file split [file join [file dirname $path] $file]] {
        if {$p eq ".." && [llength $parts]} {
            set parts [lrange $parts 0 end-1]
        } elseif {$p ne "."} {
            lappend parts $p
        }
    }
    return [join $parts /]
}

# `body`, a part of the file `path`, with the full path in each `@import`.
proc full {path body} {
    set out {}
    set at 0
    foreach {all file} [regexp -all -inline -indices {@import\("([^"]+)"\)} $body] {
        append out [string range $body $at [lindex $file 0]-1] [target $path [string range $body {*}$file]]
        set at [expr {[lindex $file 1] + 1}]
    }
    return $out[string range $body $at end]
}

# The source of `path` in the version `when`: "old" is the commit BASE,
# "new" the work tree. It is empty when there is no such file.
proc source_of {when path} {
    if {$when eq "old"} {
        if {[catch {exec -ignorestderr -keepnewline git show $::base:$path 2>@1} text]} {return {}}
        return $text
    }
    if {![file isfile $path]} {return {}}
    set f [open $path]
    set text [read $f]
    close $f
    return $text
}

# The top names of a file: a dict of name -> text of the declaration.
proc top {when path} {
    global tops
    if {![info exists tops($when,$path)]} {
        set tops($when,$path) {}
        foreach d [decls [source_of $when $path]] {
            if {[regexp {^(?:fn|const|var) (@"[^"]*"|\w+)} [lindex $d 0] -> name]} {
                dict set tops($when,$path) $name [full $path [lindex $d 1]]
            }
        }
    }
    return $tops($when,$path)
}

# What `name` means at the top of the file `path`: a file, or the text of a
# declaration. `depth` ends a ring of short names.
proc meaning {when path name {depth 0}} {
    set names [top $when $path]
    if {![dict exists $names $name]} {return "$path $name"}
    set body [dict get $names $name]
    if {$depth > 20} {return $body}
    if {[regexp {^const (?:@"[^"]*"|\w+) = @import\("([^"]+)"\)((?:\.\w+)*);$} $body -> at rest]} {
        set file $at
    } elseif {[regexp {^const (?:@"[^"]*"|\w+) = (\w+)((?:\.\w+)+);$} $body -> first rest]} {
        set file [meaning $when $path $first [expr {$depth + 1}]]
        if {![regexp {^file (\S+)$} $file -> file]} {return $body}
    } else {
        return $body
    }
    set words [lrange [split $rest .] 1 end]
    if {![llength $words]} {return "file $file"}
    if {[llength $words] > 1 || [file extension $file] ne ".zig"} {return "file $file [join $words .]"}
    return [meaning $when $file [lindex $words 0] [expr {$depth + 1}]]
}

# Adds the declarations of `text`, the source of the file `path`, to `bag`
# (text -> count) and the imports of its blocks to `runs`. `n` is 1 for the
# new source and -1 for the old one. `where` keeps the files of each text.
proc add {path text n} {
    global bag names runs aliases where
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
        set body [full $path $body]
        dict lappend where [list $n $body] $path
        dict incr bag $body $n
        dict set names $body $name
    }
}

set bag {}
set names {}
set runs {}
set where {}
set aliases 0
set files {}
foreach row [split [exec -ignorestderr git diff --no-renames --name-status $base -- src] \n] {
    lassign $row state path
    if {[file extension $path] ne ".zig"} continue
    lappend files $path
    if {$state ne "A"} {add $path [source_of old $path] -1}
    if {$state ne "D"} {
        add $path [source_of new $path] 1
    }
}
foreach path [split [exec -ignorestderr git ls-files --others --exclude-standard -- src] \n] {
    if {[file extension $path] ne ".zig"} continue
    lappend files $path
    add $path [source_of new $path] 1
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
# The files that code went from and to.
set moves {}
dict for {key froms} $where {
    lassign $key n body
    if {$n != -1 || ![dict exists $where [list 1 $body]]} continue
    foreach from $froms {
        foreach to [dict get $where [list 1 $body]] {
            if {$from ne $to} {dict append moves [list $from $to] $body\n}
        }
    }
}
dict for {move code} $moves {
    lassign $move from to
    # The words of the code that moved, with no member (`x.name`).
    set words {}
    foreach word [regexp -all -inline {\.?\y[A-Za-z_]\w*} $code] {dict set words $word 1}
    foreach name [dict keys [top new $to]] {
        if {![dict exists [top old $from] $name] || ![dict exists $words $name]} continue
        if {[meaning old $from $name] ne [meaning new $to $name]} {
            incr bad
            puts "another meaning  $name of $from in $to"
        }
    }
}
puts "split-check: [llength $files] files, [dict size $bag] declarations, $bad differences, $aliases more imports and names"
exit [expr {$bad > 0}]
