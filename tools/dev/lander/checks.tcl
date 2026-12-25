# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The basic checks of a branch, with no compile (ztcl#2408). The lander
# runs them on the range BASE..TIP after the merge of the branch into main;
# the hourly gate compiles and tests main.
#
# Each check is a row of a table: its name, the repositories that it
# applies to (* for each), and a body that gets the dict `c` (repo, dir,
# base, tip) and gives "" when the range passes, else the reason of the
# skip. The checks run in the order of the table, and the first reason
# stops the run. `./dev lander check` runs them alone.

namespace eval dev::lander {
    # name -> {repos body}, in order.
    variable rules {}
}

proc dev::lander::rule {name repos body} {
    variable rules
    dict set rules $name [list $repos $body]
}

# The output of git in the folder of the check, or "" on an error.
proc dev::lander::git {c args} {
    if {[catch {exec git -C [dict get $c dir] {*}$args 2>@1} out]} { return "" }
    return $out
}

# The output of git, and an error when git fails.
proc dev::lander::gitOrFail {c args} {
    exec git -C [dict get $c dir] {*}$args 2>@1
}

# The commits of the branch, with no merge of the lander: `own` is the tip of
# the branch itself, when the tip of the check is such a merge.
proc dev::lander::range {c} { return "[dict get $c base]..[dict get $c [expr {[dict exists $c own] ? "own" : "tip"}]]" }

# The files that the range changes, with a filter of git diff (AM, A).
proc dev::lander::files {c {filter ""}} {
    set f [expr {$filter eq "" ? {} : [list --diff-filter=$filter]}]
    split [git $c diff --name-only {*}$f [dict get $c base] [dict get $c tip]] \n
}

# The text of each commit message of the range.
proc dev::lander::messages {c} {
    git $c log --format=%B [range $c]
}

# True when a commit of the range has the line "KEY: REASON".
proc dev::lander::hasLine {c key} {
    regexp -line "^$key: \\S" [messages $c]
}

# The added lines of the diff of the range, with no "+" mark.
proc dev::lander::added {c args} {
    set out {}
    foreach l [split [git $c diff [dict get $c base] [dict get $c tip] -- {*}$args] \n] {
        if {[string match +* $l] && ![string match +++* $l]} { lappend out [string range $l 1 end] }
    }
    return $out
}

# True when a change of src/*.zig needs a test and docs: not white space
# only, not zig fmt commits only, and not tests only. The tests are the
# files *_test.zig and *_tests.zig, src/tests/, and the root src/tests.zig.
proc dev::lander::needsTestAndDocs {c} {
    set src [lsearch -all -inline -regexp [files $c] {^src/.*\.zig$}]
    if {![llength $src]} { return 0 }
    if {[git $c diff -w --ignore-blank-lines [dict get $c base] [dict get $c tip] -- src] eq ""} { return 0 }
    set subjects [split [git $c log --format=%s [range $c]] \n]
    if {[llength [lsearch -all -inline -not -regexp $subjects {^Format .*zig fmt}]] == 0} { return 0 }
    set notest [lsearch -all -inline -not -regexp [lsearch -all -inline -regexp [files $c] {^src/}] {_tests?\.zig$|^src/tests/|^src/tests\.zig$}]
    return [expr {[llength $notest] > 0}]
}

dev::lander::rule symlink * {
    # No symbolic link goes into git (#2375 put the link .zig-cache on main).
    foreach l [split [git $c diff --raw --diff-filter=AM [dict get $c base] [dict get $c tip]] \n] {
        if {[regexp {^:[0-7]+ 120000 } $l]} { return "adds a symbolic link" }
    }
    return ""
}

# The name of the agent when AUTHOR is "Name <NUMBER+PREFIXname[bot]@...>" of
# GitHub with the prefix of the setting `agents`, else "".
proc dev::lander::agentOf {author} {
    set prefix [setting agents]
    if {$prefix eq "" || ![regexp {^([A-Z][a-z]+) <[0-9]+\+([a-z0-9-]+)\[bot\]@users\.noreply\.github\.com>$} $author -> name app]} { return "" }
    return [expr {$app eq "$prefix[string tolower $name]" ? $name : ""}]
}

# True when commit SHA of change C names WHO in a line Co-authored-by.
proc dev::lander::coAuthored {c sha who} {
    foreach l [split [git $c log -1 --format=%B $sha] \n] {
        if {[regexp -nocase {^co-authored-by:\s*(.*\S)} $l -> got] && $got eq $who} { return 1 }
    }
    return 0
}

dev::lander::rule identity * {
    # The author and the committer of each commit are the identity of the
    # settings. A session with its own committer in the environment put two
    # commits under another name on main on 2026-12-21.
    # An agent is the author of its own commits: the address of its GitHub App,
    # with the prefix of the setting `agents`. The owner is the co-author then.
    set want [setting identity]
    if {$want eq ""} { return "" }
    foreach l [split [git $c log "--format=%h%x09%an <%ae>%x09%cn <%ce>" [range $c]] \n] {
        lassign [split $l \t] sha author committer
        if {$sha eq ""} continue
        set agent [agentOf $author]
        if {$author ne $want && $agent eq ""} { return "the author of $sha is $author, not $want" }
        if {$agent ne "" && ![coAuthored $c $sha $want]} { return "$sha of $agent has no line Co-authored-by: $want" }
        # An agent keeps the address of the owner as the committer.
        regexp {<.*>$} $want mail
        if {$committer ne $want && ($agent eq "" || $committer ne "$agent $mail")} {
            return "the committer of $sha is $committer, not $want"
        }
    }
    return ""
}

# A title in which code speaks (Jeremy, 2026-12-25: "AI speak in commits.
# Let's make sure this never happens. Code doesn't speak."). The same list
# is in keys/commit-title of beetlebugorg-agent, the commit-msg hook of each
# agent: a change here goes there too.
namespace eval dev::lander {
    variable titleFirst {say tell speak ask answer give let know want promise}
    variable titleVerbs {says tells speaks knows wants thinks decides}
    # A commit written before this day passes: it is signed, and nobody
    # writes it anew, so the branches that waited on the day of the rule land.
    variable titleSince 2026-12-26
}

# Why TITLE makes the code speak, or "" when it does not. A merge passes.
proc dev::lander::titleFault {title} {
    variable titleFirst
    variable titleVerbs
    if {[regexp {^Merge( |$)} $title]} { return "" }
    set first [lindex [split [string trim $title]] 0]
    if {[string tolower $first] in $titleFirst} { return "it begins with \"$first\"" }
    set words [regexp -all -inline {[a-z]+} [string tolower $title]]
    foreach w $titleVerbs {
        if {$w in $words} { return "a program \"$w\" in it" }
    }
    return ""
}

dev::lander::rule title * {
    variable titleSince
    set since [clock scan $titleSince -format %Y-%m-%d -timezone :UTC]
    foreach l [split [git $c log --no-merges "--format=%h%x09%at%x09%s" [range $c]] \n] {
        lassign [split $l \t] sha at title
        if {$sha eq "" || $at < $since} continue
        set why [titleFault $title]
        if {$why ne ""} {
            return "the title of $sha makes the code speak: $why. Begin with Fix, Add, Remove, Show, Mark, Speed up, Move, Test, or Document, and write what a person meets"
        }
    }
    return ""
}

dev::lander::rule cache * {
    foreach f [files $c AM] {
        if {[regexp {(^|/)(\.zig-cache|zig-cache|zig-out|\.zig-global-cache)(/|$)} $f]} { return "adds a cache or zig-out" }
    }
    return ""
}

dev::lander::rule localpath ztk {
    # The repo check of the CI of ztk fails on a local path in a tracked file.
    foreach l [added $c] {
        if {[regexp {/(home|Users)/[A-Za-z0-9_.-]+} $l]} { return "adds a local path (/home/NAME or /Users/NAME)" }
    }
    return ""
}

dev::lander::rule copyright * {
    # Each SPDX line of a new or changed file has the copyright line just
    # before it, the rule of the check copyright of both repos
    # (tools/copyright.tcl). The check ran only in the CI of ztk, so a new
    # file with no copyright line turned main red on 2026-12-19.
    set bad {}
    foreach f [files $c AM] {
        if {$f eq "" || [regexp {\.(md|json|tsv|txt|svg|png|jpg|ttf|otf|woff2?|wasm|pdf|gz|zip)$} $f]} continue
        if {[string match licenses/* $f]} continue
        set prev ""
        foreach l [lrange [split [git $c show [dict get $c tip]:$f] \n] 0 299] {
            if {[regexp {^\s*(#|//!?|/?\*|--|;+|<!--)\s*SPDX-License-Identifier:} $l] && ![regexp {Copyright \(c\)} $prev]} { lappend bad $f; break }
            set prev $l
        }
    }
    if {[llength $bad]} { return "no copyright line before the SPDX line: [join $bad { }]" }
    return ""
}

dev::lander::rule repocheck * {
    # A repository with tools/check-repo.tcl (the repo check of its CI: the
    # names of AI models, local paths, the version) runs it on the tip in a
    # worktree, with no compile. A branch that fails it does not land and
    # turn main red, as the emoji data of ztk did on 2026-12-15.
    if {[catch {gitOrFail $c cat-file -e [dict get $c tip]:tools/check-repo.tcl}]} { return "" }
    set wt [workFile repocheck-[pid]]
    catch {gitOrFail $c worktree remove --force $wt}
    gitOrFail $c worktree add -q --detach $wt [dict get $c tip]
    try {
        set rc [catch {exec sh -c {cd "$1" && exec "$2" tools/check-repo.tcl} sh $wt [info nameofexecutable] 2>@1} out]
    } finally {
        catch {gitOrFail $c worktree remove --force $wt}
    }
    if {!$rc} { return "" }
    set lines [lsearch -all -inline -glob [split $out \n] error:*]
    return "fails tools/check-repo.tcl: [string range [lindex [concat $lines [list [lindex [split $out \n] end]]] 0] 0 149]"
}

dev::lander::rule checktable * {
    # A change of the checks of the dev tool (tools/dev/checks/,
    # tools/dev/check*.tcl) loads the table of checks of the tip with
    # `check list` in a worktree, with no compile. The lander runs its own
    # copy of the tools, so a check that does not load passed the land and
    # stopped the gate on 2026-12-19 (#2540).
    set hit 0
    foreach f [files $c] { if {[regexp {^tools/dev/(checks/|check)} $f]} { set hit 1 } }
    if {!$hit} { return "" }
    if {[catch {gitOrFail $c cat-file -e [dict get $c tip]:tools/dev.tcl}]} { return "" }
    set wt [workFile checktable-[pid]]
    catch {gitOrFail $c worktree remove --force $wt}
    gitOrFail $c worktree add -q --detach $wt [dict get $c tip]
    try {
        set rc [catch {exec sh -c {cd "$1" && exec "$2" tools/dev.tcl check list} sh $wt [info nameofexecutable] 2>@1} out]
    } finally {
        catch {gitOrFail $c worktree remove --force $wt}
    }
    if {!$rc} { return "" }
    return "the checks do not load: [string range [lindex [split $out \n] 0] 0 149]"
}

dev::lander::rule reference ztcl {
    # Each command that the range adds has an entry in docs/reference/: the
    # new register("NAME") of src/ (not in a test block, a test file, or a
    # Windows file that the Linux run of ref-coverage does not see) and the
    # new procs of src/library.tcl. The skip list of
    # tools/docs/ref-coverage.tcl applies, a name that ends in :: is a
    # prefix made at run time, and a line "No-ref: REASON" skips the check.
    if {[hasLine $c No-ref]} { return "" }
    set skip ""
    regexp -line {^\s*variable SKIP \{(.*)\}$} [git $c show [dict get $c tip]:tools/docs/ref-coverage.tcl] -> skip
    set names {}
    set diff [git $c diff -U0 [dict get $c base] [dict get $c tip] -- {src/*.zig} {src/**/*.zig} \
        {:!src/tests/**} {:!src/*tests.zig} {:!src/**/*_test.zig} {:!src/*_test.zig} {:!src/win*.zig} {:!src/dde.zig}]
    set intest 0
    foreach l [split $diff \n] {
        if {[string match @@* $l]} { set intest [string match {*@@ test "*} $l]; continue }
        if {[string match {+test "*} $l]} { set intest 1 }
        if {[string match +* $l] && ![string match ++* $l] && !$intest} {
            foreach {- n} [regexp -all -inline {register\("([^"]+)"} $l] { lappend names $n }
        }
        if {[string match "+\}*" $l]} { set intest 0 }
    }
    foreach l [added $c src/library.tcl] {
        if {[regexp {^proc (\S+)} $l -> n]} { lappend names $n }
    }
    set missing {}
    foreach n [lsort -unique [lmap n $names {string trimleft $n :}]] {
        if {[string match *:: $n]} continue
        if {$skip ne "" && [regexp -- $skip $n]} continue
        set re [format {^\s*(command\s+(::)?\Q%1$s\E(\s|$)|names\s.*(^|[\s{])(::)?\Q%1$s\E([\s}]|$))} $n]
        # git grep -q: exit code 0 when a line matches.
        if {[catch {exec git -C [dict get $c dir] grep -qP $re [dict get $c tip] -- docs/reference}]} {
            lappend missing $n
        }
    }
    if {[llength $missing]} { return "no entry in docs/reference/ for [join $missing { }]" }
    return ""
}

dev::lander::rule sitemenu * {
    # A new page of a module (ztcl) or of a command (ztk) is in the site
    # menu, or the site build fails on the link to it.
    set menu [git $c show [dict get $c tip]:docs/site/fm/pages.fm]
    foreach f [files $c A] {
        if {![regexp {^docs/(modules|commands)/[^/]+\.md$} $f] || [string match */README.md $f]} continue
        if {![regexp -line "^[string map {. \\.} $f] " $menu]} { return "$f is not in docs/site/fm/pages.fm" }
    }
    return ""
}

dev::lander::rule zigfmt * {
    # The Zig files of a change of src/ that needs a test pass zig fmt.
    if {![needsTestAndDocs $c]} { return "" }
    set zf [lsearch -all -inline -glob [files $c AM] *.zig]
    if {![llength $zf]} { return "" }
    set tmp [file join [setting work] fmt-[pid]]
    file delete -force $tmp
    foreach f $zf {
        file mkdir [file join $tmp [file dirname $f]]
        dev::write [file join $tmp $f] [gitOrFail $c show [dict get $c tip]:$f]\n
    }
    set bad [catch {exec zig fmt --check {*}[lmap f $zf {file join $tmp $f}] 2>@1} out]
    file delete -force $tmp
    # The output names each bad file. With none, zig itself failed.
    if {$bad && [string first fmt-[pid] $out] < 0} { return "zig fmt did not run" }
    return [expr {$bad ? "zig fmt" : ""}]
}

# True when the range adds a line of code inside a test block of a Zig
# file of src/: a new check in a test that is already there. A blank
# line and a comment do not count.
proc dev::lander::changesTestBlock {c} {
    foreach f [files $c AM] {
        if {![regexp {^src/.*\.zig$} $f]} continue
        # The numbers of the added lines in the file of the tip.
        set rows [dict create]
        foreach l [split [git $c diff -U0 [dict get $c base] [dict get $c tip] -- $f] \n] {
            if {![regexp {^@@ -\S+ \+(\d+)(?:,(\d+))? @@} $l -> start n]} continue
            if {$n eq ""} { set n 1 }
            for {set i $start} {$i < $start + $n} {incr i} { dict set rows $i 1 }
        }
        if {![dict size $rows]} continue
        # A block `test ... {` ends at the line "}" with its indent.
        set end ""
        set i 0
        foreach l [split [git $c show [dict get $c tip]:$f] \n] {
            incr i
            if {$end eq ""} {
                if {[regexp {^(\s*)test\M[^\{]*\{\s*$} $l -> indent]} { set end "$indent\}" }
                continue
            }
            if {[string trimright $l] eq $end} { set end ""; continue }
            set t [string trim $l]
            if {[dict exists $rows $i] && $t ne "" && ![string match //* $t]} { return 1 }
        }
    }
    return 0
}

dev::lander::rule test * {
    # A change of src/ comes with a test: a test file, a new test block,
    # a new line of code in a test block, or a line "No-test: REASON".
    if {![needsTestAndDocs $c]} { return "" }
    if {[hasLine $c No-test]} { return "" }
    foreach f [files $c] {
        if {[regexp {(^|/)tests/|(^|/|_)tests?\.zig$|\.test$} $f]} { return "" }
    }
    foreach l [added $c {src/*.zig} {src/**/*.zig}] {
        if {[regexp {^\s*test "} $l]} { return "" }
    }
    if {[changesTestBlock $c]} { return "" }
    return "no test"
}

dev::lander::rule docs * {
    # A change of src/ comes with docs: docs/, changes/, or book/.
    if {![needsTestAndDocs $c]} { return "" }
    foreach f [files $c] {
        if {[regexp {^(docs|changes|book)/} $f]} { return "" }
    }
    return "no docs or changes/ entry"
}

proc dev::lander::sizeRows {c rev} {
    # The rows of tools/build/file-size.tsv at REV: path, most lines.
    set rows {}
    foreach line [split [git $c show $rev:tools/build/file-size.tsv] \n] {
        if {[regexp {^([^#\t]\S*)\t(\d+)$} $line -> path n]} { dict set rows $path $n }
    }
    return $rows
}

dev::lander::rule filesize * {
    # A change makes no file of src/ longer than its limit: 2,000 lines, or
    # its row in tools/build/file-size.tsv (the check file-size, ztcl#537).
    # The limit is the row of the base, so a change cannot raise its own
    # limit, and a lower row counts at once. A file that is past its limit
    # on main can get shorter.
    set old [sizeRows $c [dict get $c base]]
    if {![dict size $old]} { return "" }
    set new [sizeRows $c [dict get $c tip]]
    dict for {path n} $new {
        set most [expr {[dict exists $old $path] ? [dict get $old $path] : 2000}]
        if {$n > $most} { return "the row of $path in file-size.tsv goes up from $most to $n: a row only goes down" }
    }
    foreach f [files $c AMR] {
        if {![string match src/*.zig $f]} continue
        set most 2000
        if {[dict exists $old $f]} { set most [dict get $old $f] }
        if {[dict exists $new $f]} { set most [expr {min($most, [dict get $new $f])}] }
        set now [llength [split [gitOrFail $c show [dict get $c tip]:$f] \n]]
        if {$now <= $most} continue
        if {![catch {gitOrFail $c show [dict get $c base]:$f} was] && $now <= [llength [split $was \n]]} continue
        return "$f has $now lines, more than $most: split it by concern (docs/dev/architecture.md)"
    }
    return ""
}

dev::lander::rule links * {
    # A change adds no link that leaves the tree: a link to an absolute
    # path, or one that goes up out of the repository. A tool that links
    # a cache folder (.zig-cache) into a checkout made main red once.
    foreach line [split [git $c diff --raw --no-abbrev [dict get $c base] [dict get $c tip]] \n] {
        if {![regexp {^:\S+ 120000 \S+ (\S+) A\t(.+)$} $line -> sha path]} continue
        set to [git $c cat-file blob $sha]
        if {[string match /* $to]} { return "a link to an absolute path: $path" }
        set level [expr {[file dirname $path] eq "." ? 0 : [llength [file split [file dirname $path]]]}]
        foreach part [file split $to] {
            if {$part eq ".."} {
                if {[incr level -1] < 0} { return "a link out of the tree: $path" }
            } elseif {$part ne "."} {
                incr level
            }
        }
    }
    return ""
}

# Runs the checks of the table on a range. Gives "" or the first reason.
proc dev::lander::basic {c} {
    variable rules
    dict for {name row} $rules {
        lassign $row repos body
        if {$repos ne "*" && [dict get $c repo] ni $repos} continue
        set why [apply [list c $body ::dev::lander] $c]
        if {$why ne ""} { return $why }
    }
    return ""
}
