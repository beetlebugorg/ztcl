# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests of the fast lander, ./dev lander (tools/dev/lander.tcl, ztcl#2408).
# Each case pushes branches land/* to a bare origin in a temp folder, runs
# a pass, and checks main, the branches that stay, and the events log:
#
# - a change of src/ with a test and a changes/ entry lands, and its
#   branch goes away;
# - a change of src/ with no test, and a branch that adds a symbolic
#   link, stay with one SKIP line each, also after a second pass, and the
#   issue of the first one gets one comment with the reason;
# - a branch that waits for a freeze to end gets no comment;
# - the file waiting-REPO.txt names each branch that only its author can
#   cure (no test, behind main), and no held tip or new tip;
# - a new line of code in a test block that is there is a test;
# - a branch whose commits are on main goes away with a GONE line;
# - of two branches that each add a line to src/tests.zig at the same place,
#   the first one lands, and the second one stays until its author rebases;
# - a commit lands as its author made it, by a fast-forward; one with no
#   valid signature gets a comment, and a silence of GitHub gives none and
#   the branch lands later;
# - with a freeze file, only a land/fix-* branch with a line "Fixes main:"
#   that names a failure of the freeze lands;
# - a failed run of GitHub on main makes the freeze, and a pass ends it;
# - ./dev lander check gives exit code 1 and the reason;
# - with tools/release-window.txt on main, only the branches of the
#   release land, the others wait with the reason, a repair of a red
#   main still lands, also with the two jobs of land.yml, and main opens
#   a day after the window began or with a line of another form;
# - a file of src/ that grows past its limit of file-size.tsv does not land;
# - a landed branch writes a row of the ledger with the numbers of its
#   ref refs/ledger/NAME: a good ref gives them, and a bad or an absent
#   ref gives empty fields and still lands; the pass deletes the ref of
#   a branch that it lands, and keeps the ref of a branch that stays;
# - the check job of the workflow Land (-check) lands nothing and writes
#   a verdict for each tip; the publish job (-publish) lands a tip only
#   with the verdict ok, drops forged lines, and skips a held tip;
# - a branch that changes the guard of the lander and of CI (.github/,
#   tools/land.tcl, dev, dev.cmd, tools/dev.tcl, tools/dev/, zig-out/,
#   .dev/, handoff/) does not land, with the pass of a host, with the two
#   jobs, and with a forged verdict ok, and the reason names the file.
#
# Use: ztcl --allow file,channels,exec,env,clock --tclsh tests/dev/lander.tcl
# It needs git and zig on the PATH.

set top [file dirname [file dirname [file dirname [file normalize [info script]]]]]
set tmp [file join [expr {[info exists env(TMPDIR)] ? $env(TMPDIR) : "/tmp"}] lander-test-[pid]]
file delete -force $tmp
file mkdir $tmp
set fails 0
# A monotonic commit date, so `for-each-ref --sort=committerdate` gives the
# order the branches are made: the lander takes them in that order, one at a
# time, and a test that lands several of them knows which one lands first.
set seq 1700000000

# The null device of the host: Windows has NUL, not /dev/null (ztcl#2436).
set null [expr {$tcl_platform(platform) eq "windows" ? "NUL" : "/dev/null"}]

proc check {name got want} {
    if {$got ne $want} {
        puts "FAIL $name: got {$got}, want {$want}"
        incr ::fails
    } else {
        puts "ok   $name"
    }
}

proc wfile {path text} {
    file mkdir [file dirname $path]
    set f [open $path w]
    puts -nonewline $f $text
    close $f
}

proc g {dir args} { exec git -C $dir {*}$args 2>@1 }

# The work tree of the test: a clone of the bare origin.
# Its path has the form of an address of GitHub, so the pass finds the
# name OWNER/REPO and comments with the stand-in for gh below. Windows has
# no stand-in, and its path has no such name.
set origin [file join $tmp {*}[expr {$tcl_platform(platform) eq "windows" ? {origin.git} : {github.com OWNER REPO.git}}]]
file mkdir [file dirname $origin]
set wc [file join $tmp wc]
exec git init -q --bare -b main $origin
exec git clone -q $origin $wc 2>@1
g $wc config user.name Test
g $wc config user.email test@example.org
wfile $wc/src/a.zig "pub fn a() u8 {\n    return 1;\n}\n"
wfile $wc/src/tests.zig "test \"a\" {}\n"
wfile $wc/README.md "test repo\n"
g $wc add -A
g $wc commit -q -m "Start"
g $wc push -q origin main

# A branch land/NAME from main with the files `files` (path text ...).
proc branch {name msg files {link ""}} {
    global wc seq
    g $wc checkout -q -B work origin/main
    foreach {p t} $files { wfile $wc/$p $t }
    if {$link ne ""} { file link -symbolic $wc/$link README.md }
    g $wc add -A
    set d [clock format [incr seq 60] -format %Y-%m-%dT%H:%M:%SZ -gmt 1]
    exec env GIT_AUTHOR_DATE=$d GIT_COMMITTER_DATE=$d git -C $wc commit -q -m $msg 2>@1
    g $wc push -q -f origin work:refs/heads/$name
}

set settings [file join $tmp settings.tcl]
wfile $settings "work [list $tmp/work]\nrepos [list [list t $wc]]\nnext beta\nidentity {Test <test@example.org>}\nagents my-\n"
set env(DEV_LANDER) $settings
# The stand-in for the signatures and the merges of GitHub (tools/dev/sign.tcl).
set env(DEV_LAND_FAKE) 1

proc dev {args} {
    global top
    set rc [catch {exec sh $top/dev {*}$args 2>@1} out]
    return [list $rc $out]
}
# The authors bring their commits onto the newest main: a clean rebase of
# each pending branch, as the fast-forward lander asks for. A branch that
# conflicts on the rebase stays behind. Gives 1 when a rebase moved a branch.
proc rebasePending {{repo t}} {
    global wc
    g $wc fetch -q origin
    set did 0
    foreach b [heads] {
        g $wc checkout -q -B reb origin/land/$b
        if {[catch {exec git -C $wc -c rerere.enabled=false rebase origin/main 2>@1}]} {
            catch {exec git -C $wc rebase --abort 2>@1}
            continue
        }
        if {[g $wc rev-parse reb] ne [g $wc rev-parse origin/land/$b]} {
            g $wc push -q -f origin reb:refs/heads/land/$b
            set did 1
        }
    }
    g $wc checkout -q --detach origin/main
    return $did
}
# The lander lands one branch for each pass, so a test that expects several
# branches to land runs passes: land one, let the authors rebase the rest onto
# the new main, and go again until nothing lands and no rebase helps. The
# workflow does the same, a pass that lands a branch starting the next.
proc passes {{repo t} {n 20}} {
    for {set i 0} {$i < $n} {incr i} {
        set before [llength [events LANDED]]
        lassign [dev lander once $repo] rc out
        if {[llength [events LANDED]] > $before} continue
        if {![rebasePending $repo]} { return [list $rc $out] }
    }
    return [list 0 ""]
}
proc events {kind} {
    global tmp
    set f [file join $tmp work lander-events.log]
    if {![file exists $f]} { return {} }
    set fh [open $f]; set lines [split [string trim [read $fh]] \n]; close $fh
    lsearch -all -inline -glob $lines "* $kind *"
}
proc heads {} {
    global wc
    lsort [lmap l [split [g $wc ls-remote --heads origin land/*] \n] {lindex [split [lindex $l 1] /] end}]
}
proc onMain {path} {
    global wc
    g $wc fetch -q origin
    expr {![catch {g $wc cat-file -e origin/main:$path}]}
}

# 1. Good, no test, link, and a second import of src/tests.zig.
branch land/good "Add b" [list src/b.zig "pub fn b() u8 {\n    return 2;\n}\n\ntest \"b\" {}\n" changes/b.md "Add b.\n"]
branch land/notest "Add c\n\nPart of #77" [list src/c.zig "pub fn c() u8 {\n    return 3;\n}\n" changes/c.md "Add c.\n"]
branch land/link "Add a link" {} link
branch land/imp1 "Import one" [list src/tests.zig "test \"a\" {}\ntest \"one\" {}\n" src/one.zig "test \"one\" {}\n" changes/one.md "One.\n"]
branch land/imp2 "Import two" [list src/tests.zig "test \"a\" {}\ntest \"two\" {}\n" src/two.zig "test \"two\" {}\n" changes/two.md "Two.\n"]

set imp1 [g $wc rev-parse origin/land/imp1]
lassign [dev lander check t origin/main origin/land/notest] rc out
check "check: exit code of a range with no test" $rc 1
check "check: the reason" [string match "*no test*" $out] 1
check "check: the reason says what helps" [string match "*a line `No-test: REASON`*" $out] 1
# A change of the root test file only is a change of tests: no docs.
branch hold/roottests "Test more" [list src/tests.zig "test \"a\" {}\ntest \"more\" {}\n"]
lassign [dev lander check t origin/main origin/hold/roottests] rc out
check "check: src/tests.zig only needs no docs" $rc 0

# 0. A commit with another committer or another author does not land.
set env(GIT_COMMITTER_NAME) Robot
branch hold/committer "Add g" [list changes/g.md "G.\n"]
unset env(GIT_COMMITTER_NAME)
set env(GIT_AUTHOR_NAME) Robot
branch hold/author "Add h" [list changes/h.md "H.\n"]
unset env(GIT_AUTHOR_NAME)
branch hold/clean "Add j" [list changes/j.md "J.\n"]
# An agent is the author by the address of its GitHub App, with a co-author.
set co "\n\nCo-authored-by: Test <test@example.org>"
foreach {b name mail text committer} {
    agent Ann 12+my-ann[bot]@users.noreply.github.com co Ann
    agentalone Ann 12+my-ann[bot]@users.noreply.github.com {} Test
    agentother Ann 12+my-bob[bot]@users.noreply.github.com co Test
    agentforeign Ann 12+your-ann[bot]@users.noreply.github.com co Test
    agentmail Ann 12+my-ann[bot]@example.com co Test
    agentcommit Ann 12+my-ann[bot]@users.noreply.github.com co Bob
} {
    set env(GIT_AUTHOR_NAME) $name; set env(GIT_AUTHOR_EMAIL) $mail; set env(GIT_COMMITTER_NAME) $committer
    branch hold/$b "Add $b[expr {$text eq "co" ? $co : ""}]" [list changes/$b.md "K.\n"]
    unset env(GIT_AUTHOR_NAME) env(GIT_AUTHOR_EMAIL) env(GIT_COMMITTER_NAME)
}
foreach {b rc0 why} {
    committer 1 "*the committer of * is Robot <test@example.org>, not Test*"
    author 1 "*the author of * is Robot <test@example.org>, not Test*"
    clean 0 *
    agent 0 *
    agentalone 1 "* of Ann has no line Co-authored-by: Test <test@example.org>*"
    agentother 1 "*the author of * is Ann *my-bob*"
    agentforeign 1 "*the author of * is Ann *your-ann*"
    agentmail 1 "*the author of * is Ann *example.com*"
    agentcommit 1 "*the committer of * is Bob *"
} {
    lassign [dev lander check t origin/main origin/hold/$b] rc out
    check "identity: $b" [list $rc [string match $why $out]] [list $rc0 1]
}

# 0a. A title in which code speaks does not land, also with an old date; a
# good title, a merge, and a revert do.
proc titled {name msg date {merge 0}} {
    global wc
    g $wc checkout -q -B work origin/main
    wfile $wc/changes/$name.md "T.\n"
    g $wc add -A
    exec env GIT_AUTHOR_DATE=$date GIT_COMMITTER_DATE=$date git -C $wc commit -q -m $msg 2>@1
    if {$merge} {
        g $wc checkout -q -B side origin/main
        wfile $wc/changes/$name-side.md "S.\n"
        g $wc add -A
        exec env GIT_AUTHOR_DATE=$date GIT_COMMITTER_DATE=$date git -C $wc commit -q -m "Add the side of $name" 2>@1
        g $wc checkout -q work
        exec env GIT_AUTHOR_DATE=$date GIT_COMMITTER_DATE=$date git -C $wc merge -q --no-ff -m "Merge branch 'say-it' into work" side 2>@1
    }
    g $wc push -q -f origin work:refs/heads/$name
}
titled hold/titlesay "Say the focus that moved" 2027-01-02T00:00:00Z
titled hold/titlelet "let two threads open the first chart" 2027-01-02T00:00:00Z
titled hold/titleknows "Fix the parser so it knows the end" 2027-01-02T00:00:00Z
titled hold/titlerevert "Revert \"Say the focus that moved\"" 2027-01-02T00:00:00Z
titled hold/titlecolon "Say: the focus moved" 2027-01-02T00:00:00Z
titled hold/titleold "Say the focus that moved" 2026-12-25T12:00:00Z
titled hold/titlefix "Fix a crash when two threads open the first chart" 2027-01-02T00:00:00Z
titled hold/titlemerge "Fix a crash in the merge test" 2027-01-02T00:00:00Z 1
foreach {b rc0 why} {
    titlesay 1 "*the title of * makes the code speak: it begins with \"Say\". Begin with Fix*"
    titlelet 1 "*it begins with \"let\"*"
    titleknows 0 *
    titlerevert 0 *
    titlecolon 1 "*it begins with \"Say:\"*"
    titleold 1 "*it begins with \"Say\"*"
    titlefix 0 *
    titlemerge 0 *
} {
    lassign [dev lander check t origin/main origin/hold/$b] rc out
    check "title: $b" [list $rc [string match $why $out]] [list $rc0 1]
}

# 0b. A file of src/ stays within its limit: its row of file-size.tsv, or
# 2,000 lines. A file past its limit on main can get shorter. A branch
# cannot raise a row, with its file or alone, and it can lower one.
proc lines {n} { return "test \"n\" {}\n[string repeat "// line\n" [expr {$n - 1}]]" }
branch hold/size0 "Start of the sizes" [list tools/build/file-size.tsv "# rows\nsrc/row.zig\t2100\n" src/row.zig [lines 2100] src/over.zig [lines 2050] src/small.zig [lines 1999] changes/s.md "S.\n"]
foreach {name file n row rc0 why} {
    row src/row.zig 2101 2100 1 "*src/row.zig has 2101 lines, more than 2100*"
    rowless src/row.zig 2099 2100 0 *
    limit src/small.zig 2000 2100 0 *
    past src/small.zig 2001 2100 1 "*src/small.zig has 2001 lines, more than 2000*"
    new src/new.zig 2001 2100 1 "*src/new.zig has 2001 lines, more than 2000*"
    shorter src/over.zig 2049 2100 0 *
    longer src/over.zig 2051 2100 1 "*src/over.zig has 2051 lines, more than 2000*"
    raised src/row.zig 2101 2101 1 "*the row of src/row.zig in file-size.tsv goes up from 2100 to 2101*"
    "raised alone" src/row.zig 2100 2101 1 "*goes up from 2100 to 2101*"
    lowered src/row.zig 2050 2050 0 *
} {
    g $wc checkout -q -B work origin/hold/size0
    wfile $wc/$file [lines $n]
    wfile $wc/tools/build/file-size.tsv "# rows\nsrc/row.zig\t$row\n"
    wfile $wc/changes/t.md "T.\n"
    g $wc add -A
    g $wc commit -q -m "Change a size\n\nNo-test: only the length"
    lassign [dev lander check t origin/hold/size0 work] rc out
    check "size: $name" [list $rc [string match $why $out]] [list $rc0 1]
}

g $wc checkout -q -B work origin/hold/size0
wfile $wc/src/new.zig [lines 2001]
wfile $wc/tools/build/file-size.tsv "# rows\nsrc/new.zig\t2001\nsrc/row.zig\t2100\n"
wfile $wc/changes/t.md "T.\n"
g $wc add -A
g $wc commit -q -m "Add a row\n\nNo-test: only the length"
lassign [dev lander check t origin/hold/size0 work] rc out
check "size: new row" [list $rc [string match "*the row of src/new.zig in file-size.tsv goes up from 2000 to 2001*" $out]] {1 1}

# 0c. A new line of code in a test block that is already there is a test:
# a new check. A comment there, or a line after the block, is none.
g $wc checkout -q -B work origin/main
wfile $wc/src/q.zig "const std = @import(\"std\");\n\npub fn q() u8 {\n    return 1;\n}\n\ntest \"q\" {\n    try std.testing.expect(q() == 1);\n}\n"
g $wc add -A
g $wc commit -q -m "Add q\n\nNo-test: the base of a test"
g $wc push -q -f origin work:refs/heads/hold/tb0
foreach {name inTest after rc0} {
    check "    try std.testing.expect(q() != 0);\n" "" 0
    comment "    // q is small\n" "" 1
    after "" "\nconst r = 2;\n" 1
} {
    g $wc checkout -q -B work origin/hold/tb0
    wfile $wc/src/q.zig "const std = @import(\"std\");\n\npub fn q() u8 {\n    return 2;\n}\n\ntest \"q\" {\n    try std.testing.expect(q() == 1);\n$inTest}\n$after"
    wfile $wc/changes/q.md "Q.\n"
    g $wc add -A
    g $wc commit -q -m "Change q"
    lassign [dev lander check t origin/hold/tb0 work] rc out
    check "test block: $name" [list $rc [expr {$rc0 ? [string match "*no test*" $out] : 1}]] [list $rc0 1]
}

# A stand-in for gh writes the arguments of each call into a file. For
# `gh run list` it prints the file ghrun: the state of a run of Docs.
set ghlog [file join $tmp gh.log]
set ghrun [file join $tmp gh-run.txt]
wfile $ghlog ""
wfile $ghrun ""
if {$tcl_platform(platform) ne "windows"} {
    wfile $tmp/bin/gh [string map [list LOG $ghlog RUN $ghrun] {#!/bin/sh
echo "$@" >> 'LOG'
if [ "$1 $2" = "run list" ]; then cat 'RUN'; fi
if [ "$1 $2 $3" = "issue view 83" ]; then echo v1.0.0-beta.8; fi
}]
    file attributes $tmp/bin/gh -permissions 0755
    set env(PATH) $tmp/bin:$env(PATH)
}
proc said {n} {
    set f [open $::ghlog]
    set t [read $f]
    close $f
    regexp -all "issue comment $n " $t
}

# A pass lands one branch, the first that passes, and fast-forwards main to
# its tip with no merge. The rest are then behind the new main.
set good [g $wc rev-parse origin/land/good]
lassign [dev lander once t] rc out
check "pass 1: exit code" $rc 0
check "pass 1: good is on main" [onMain src/b.zig] 1
check "pass 1: main is the tip of good, with no merge" [list [g $wc rev-parse origin/main] [catch {g $wc rev-parse origin/main^2}]] [list $good 1]
check "pass 1: only good lands, the imports wait" [list [onMain src/one.zig] [onMain src/two.zig]] {0 0}
check "pass 1: the branches that stay" [heads] {imp1 imp2 link notest}
check "pass 1: one LANDED line" [llength [events LANDED]] 1
check "pass 1: two SKIP lines" [llength [events SKIP]] 2
# The branches that only their authors can cure: the workflow Land goes red
# on them.
proc waiting {} {
    global tmp
    set f [file join $tmp work waiting-t.txt]
    if {![file exists $f]} { return - }
    set fh [open $f]; set t [string trim [read $fh]]; close $fh
    lsort [lmap l [split $t \n] {lindex [split $l :] 0}]
}
check "pass 1: the branches that wait for their authors" [waiting] {land/link land/notest}
check "pass 1: the pass names them" [string match "*waits for its author: land/notest: no test*" $out] 1

# The imports are now behind the new main: they do not land, and the lander
# asks their authors to bring them onto main.
lassign [dev lander once t] rc out
check "pass 2: the imports stay behind main" [list [onMain src/one.zig] [heads]] {0 {imp1 imp2 link notest}}
check "pass 2: a skip says to bring it onto the newest main" [expr {[llength [lsearch -all [events SKIP] *newest\ main*]] >= 1}] 1
check "pass 2: a branch behind main waits for its author" [waiting] {land/imp1 land/imp2 land/link land/notest}
if {$tcl_platform(platform) ne "windows"} {
    # A branch that cannot land gets one comment, on the issue its commit names.
    check "skip: one comment on the issue" [said 77] 1
    set f [open $ghlog]; set t [read $f]; close $f
    check "skip: the comment has the branch and the reason" [string match "*did not land `land/notest` at *no test*" $t] 1
}

# The author of the first import brings it onto the new main: it lands.
g $wc fetch -q origin
g $wc checkout -q -B r origin/land/imp1
g $wc rebase -q origin/main
g $wc push -q -f origin r:refs/heads/land/imp1
lassign [dev lander once t] rc out
check "rebased: the first import lands" [list [onMain src/one.zig] [heads]] {1 {imp2 link notest}}

# The second import is still behind the new main, so it does not land on its
# own: its author brings it onto main, or it stays.
lassign [dev lander once t] rc out
check "pass 3: the second import stays behind main" [list [onMain src/two.zig] [expr {"imp2" in [heads]}]] {0 1}
g $wc push -q origin :refs/heads/land/imp2

# 2. A branch with each commit on main already goes away.
g $wc fetch -q origin
g $wc checkout -q -B old origin/main~1
g $wc cherry-pick origin/main >$null
g $wc push -q -f origin old:refs/heads/land/old
lassign [dev lander once t] rc out
check "gone: the branch goes away" [heads] {link notest}
check "gone: one GONE line" [llength [events GONE]] 1

# 2b. A branch with nothing but a merge, and the merge has a file of its own:
# git cherry lists no merge, and the lander must not delete the only place of
# that file.
g $wc checkout -q -B old origin/main~1
g $wc merge -q --no-commit --no-ff origin/main
wfile $wc/changes/mended.md "Mended.\n"
g $wc add -A
g $wc commit -q -m "Merge main, with a repair"
g $wc push -q -f origin old:refs/heads/land/mended
lassign [dev lander once t] rc out
check "a merge with work of its own: no GONE line" [llength [events GONE]] 1
check "a merge with work of its own: the file is on main or in the branch" [expr {[onMain changes/mended.md] || "mended" in [heads]}] 1
if {"mended" in [heads]} { g $wc push -q origin :refs/heads/land/mended }

# 2a. The signatures. The branch stays while a commit has none, and also
# while GitHub is silent, and then only the first one gets a comment.
branch land/sign "Sign me\n\nPart of #79" [list changes/sign.md "S.\n"]
set tip [g $wc rev-parse origin/land/sign]
set env(DEV_LAND_FAKE_UNSIGNED) silent
dev lander once t
check "silence: no land" [list [onMain changes/sign.md] [said 79]] {0 0}
set env(DEV_LAND_FAKE_UNSIGNED) [list "Sign me"]
dev lander once t
check "no signature: no land, and a comment" [list [onMain changes/sign.md] [expr {$tcl_platform(platform) eq "windows" ? 1 : [said 79]}]] {0 1}
unset env(DEV_LAND_FAKE_UNSIGNED)
dev lander once t
check "signed: it lands as it is, by a fast-forward" [list [onMain changes/sign.md] [g $wc rev-parse origin/main]] [list 1 $tip]

# A branch that is not on the newest main does not land: its author brings
# its commits onto main. land/behind starts from a commit below the tip.
g $wc fetch -q origin
g $wc checkout -q -B behind origin/main~1
wfile $wc/changes/behind.md "B.\n"
g $wc add -A
g $wc commit -q -m "Behind the tip\n\nPart of #84"
g $wc push -q -f origin behind:refs/heads/land/behind
dev lander once t
check "behind: it does not land" [onMain changes/behind.md] 0
check "behind: a SKIP line says to bring it onto main" [expr {[llength [lsearch -all [events SKIP] *newest\ main*]] >= 1}] 1
g $wc push -q origin :refs/heads/land/behind
# A branch that took main in with a merge of its author lands too.
branch land/later2 "Add more" [list changes/m1.md "M.\n"]
branch land/before "Add before" [list changes/m2.md "M.\n"]
g $wc push -q origin origin/land/later2:refs/heads/hold/later2 :refs/heads/land/later2
dev lander once t
g $wc fetch -q origin
g $wc checkout -q -B work origin/hold/later2
g $wc merge -q --no-edit origin/main
g $wc push -q origin work:refs/heads/land/later2
dev lander once t
check "a branch with a merge of main lands" [list [onMain changes/m1.md] [g $wc rev-parse origin/main]] [list 1 [g $wc rev-parse work]]
source [file join $top tools dev sign.tcl]
set far [file join $tmp far]
exec git init -q $far
g $far remote add origin https://github.com/OWNER/REPO.git
if {$tcl_platform(platform) ne "windows"} {
    # What an error of gh means: no right stops the lander, silence waits.
    g $far config user.name Test
    g $far config user.email test@example.org
    g $far commit -q --allow-empty -m One
    set one [g $far rev-parse HEAD]
    g $far commit -q --allow-empty -m Two
    set was $env(PATH)
    foreach {text code} {
        "gh: Resource not accessible by integration (HTTP 403)" {LAND RIGHTS}
        "gh: Not Found (HTTP 404)" {LAND RIGHTS}
        "gh: API rate limit exceeded (HTTP 403)" {LAND ASK}
        "gh: Bad Gateway (HTTP 502)" {LAND ASK}
        "error connecting to api.github.com" {LAND ASK}
        "gh: Merge conflict (HTTP 409)" {LAND MERGE}
    } {
        wfile $tmp/bad/gh "#!/bin/sh\necho '$text' >&2\nexit 1\n"
        file attributes $tmp/bad/gh -permissions 0755
        set env(PATH) $tmp/bad:$was
        catch {dev::sign::unsigned $far $one HEAD} - o1
        check "gh says $text" [dict get $o1 -errorcode] $code
    }
    set env(PATH) $was
}
check "the stand-in works only with a folder as origin" [list [dev::sign::standIn $wc] [dev::sign::standIn $far]] {1 0}

# What a land closes goes into the milestone, and what it only names does not.
if {$tcl_platform(platform) ne "windows"} {
    branch land/ms "Close one\n\nCloses #81\nPart of #82\nFixes #83" [list changes/ms.md "M.\n"]
    passes
    set f [open $ghlog]; set t [read $f]; close $f
    check "milestone: the closed issue only" [list [regexp -all {issue edit 81 -R OWNER/REPO --milestone beta} $t] [regexp -all {issue edit 82 } $t]] {1 0}
    check "milestone: an issue of an old release stays there" [regexp -all {issue edit 83 } $t] 0
}

# 2b. Two branches that change the same lines: the second one stays.
branch hold/imp4 "Import four" [list src/tests.zig "test \"a\" {}\ntest \"one\" {}\ntest \"two\" {}\ntest \"four\" {}\n" src/four.zig "test \"four\" {}\n" changes/four.md "Four.\n"]
branch land/rename "Rename two" [list src/tests.zig "test \"a\" {}\ntest \"one\" {}\ntest \"2\" {}\n" changes/r.md "R.\n"]
passes
g $wc fetch -q origin
g $wc push -q origin origin/hold/imp4:refs/heads/land/imp4
g $wc push -q origin :refs/heads/hold/imp4
passes
check "removal: the first branch lands" [g $wc show origin/main:src/tests.zig] "test \"a\" {}\ntest \"one\" {}\ntest \"2\" {}"
check "removal: the second branch stays" [heads] {imp4 link notest}
g $wc push -q origin :refs/heads/land/imp4

# 3. With a freeze file, only land/fix-* lands.
wfile [file join $tmp work freeze-t] "main is red\n"
branch land/later "Add d\n\nPart of #78" [list changes/d.md "Add d.\n"]
branch land/fix-red "Fix the red main\n\nFixes main: main is red" [list changes/e.md "Fix.\n"]
branch land/fix-other "Add f" [list changes/f.md "F.\n"]
passes
check "freeze: the fix lands" [onMain changes/e.md] 1
check "freeze: the other branch waits" [onMain changes/d.md] 0
check "freeze: a fix branch that names no failure waits" [onMain changes/f.md] 0
check "freeze: the branches that stay" [heads] {fix-other later link notest}
check "freeze: no comment on the issue of a branch that waits" [said 78] 0
g $wc push -q origin :refs/heads/land/fix-other

# 3b. A failed run of GitHub on main freezes the lands at the next pass,
# and the freeze goes when the runs pass again.
file delete [file join $tmp work freeze-t]
set env(DEV_LAST_FAILS) "Main check"
lassign [dev lander once t] rc out
set fz [file join $tmp work freeze-t]
check "github red: a freeze file" [expr {[file exists $fz] && [string match "*(lander,*" [read [set fh [open $fz]]][close $fh]]}] 1
check "github red: the branch waits" [onMain changes/d.md] 0
# On Windows an empty value removes the variable: then the lander asks
# GitHub, and a repository of this test has no name there, so the answer
# is the same empty one.
set env(DEV_LAST_FAILS) ""
passes
check "github green: the freeze goes" [file exists $fz] 0
check "github green: the branch lands" [onMain changes/d.md] 1
unset -nocomplain env(DEV_LAST_FAILS)

# 4. A repository with no workflow Docs needs no Docs proof: a change of
# README.md lands.
branch land/readme "Add more to the README" [list README.md "test repo, more\n" changes/readme-note.md "More.\n"]
passes
check "no docs.yml: the change lands" [onMain changes/readme-note.md] 1

# 5. The pictures of a closing comment: only the lines "Shot: PATH" of the
# commits that name the issue, and only a picture in the tree.
g $wc checkout -q -B shots origin/main
wfile $wc/docs/a.png "png"
g $wc add -A
g $wc commit -q -m "Show a\n\nShot: docs/a.png\nShot: docs/missing.png\nShot: README.md\n\nCloses #12"
wfile $wc/docs/b.png "png"
g $wc add -A
g $wc commit -q -m "Show b\n\nShot: docs/b.png\n\nCloses #123"
lassign [dev lander shots t origin/main shots 12] rc out
set sha [g $wc rev-parse shots]
check "shots: the picture in the tree" $out "!\[a.png\](https://raw.githubusercontent.com/OWNER/REPO/$sha/docs/a.png)"
lassign [dev lander shots t origin/main shots 7] rc out
check "shots: none for another issue" $out ""

# 6. The next release of a comment is never a release that went out: a
# name that is already a tag goes up to one past the highest tag.
wfile $settings "work [list $tmp/work]\nrepos [list [list t $wc]]\nnext v1.0.0-beta.1\n"
check "next: no tag" [lindex [dev lander next t] 1] v1.0.0-beta.1
g $wc tag v1.0.0-beta.1
g $wc tag v1.0.0-beta.2
g $wc push -q origin v1.0.0-beta.1 v1.0.0-beta.2
# The tags are on origin only, as after a release from another clone: a
# fetch of main does not bring them to the checkout.
g $wc tag -d v1.0.0-beta.1 v1.0.0-beta.2
check "next: past the tags of origin" [lindex [dev lander next t] 1] v1.0.0-beta.3
# A skipped release (no tag v1.0.0-beta.3 or 4) does not stop the count
# below the highest tag.
g $wc tag v1.0.0-beta.5
g $wc push -q origin v1.0.0-beta.5
g $wc tag -d v1.0.0-beta.5
check "next: past a skipped release" [lindex [dev lander next t] 1] v1.0.0-beta.6
wfile $settings "work [list $tmp/work]\nrepos [list [list t $wc]]\nnext beta\n"

namespace eval dev::lander {}
set f [open $top/tools/dev/lander/pass.tcl]
set src [read $f]
close $f
regexp {\nproc dev::lander::publicWhy .*?\n\}\n} $src proc
eval $proc
# What a public comment says: the output of a script, a path of the host,
# and an email never get into it, and a branch that waits gives no comment.
foreach {why want} {
    "no test" "no test: add one, or a line `No-test: REASON` in the message of a commit"
    "no docs or changes/ entry" "no docs or changes/ entry: add a file in docs/, changes/, or book/"
    "fails tools/check-repo.tcl: error: /home/me/x" "the check tools/check-repo.tcl fails"
    "the checks do not load: couldn't read file \"/home/me/x\"" "the checks of tools/dev/checks do not load"
    "the author of 12ab is Me <me@example.org>, not You <you@example.org>" "the author of a commit is not the owner"
    "a new rule: /home/me" "a basic check fails"
    "src/heap.zig has 2162 lines, more than 2136: split it by concern (docs/dev/architecture.md)" "src/heap.zig has 2162 lines, more than 2136: split it by concern (docs/dev/architecture.md)"
    "frozen: no" ""
    "docs run pending" ""
    "docs run failed twice on check/x: no new run until a new tip of x" "docs run failed twice on check/x: no new run until a new tip of x"
    "the merge failed" ""
    "GitHub gives no answer" ""
    "the merge 0123456789 of GitHub has other parents" "the merge 0123456789 of GitHub has other parents"
    "conflict" "a conflict with main or with a branch before it in the queue: merge main into the branch, and sign that merge"
    "`land/x` is not on the newest main: bring it on" "`land/x` is not on the newest main: bring it on"
} {
    check "public: $why" [dev::lander::publicWhy $why] $want
}

# The repo check of a repository (tools/check-repo.tcl) runs on the tip.
set repocheck "set w FORB; append w IDDEN\nif {!\[catch {exec git grep -q \$w}\]} { puts stderr \"error: a file has the word\"; exit 1 }\n"
branch land/badword "Add a word" [list tools/check-repo.tcl $repocheck notes.txt "FORBIDDEN here\n"]
lassign [dev lander check t origin/main origin/land/badword] rc out
check "repocheck: exit code" $rc 1
check "repocheck: the reason" [string match "*fails tools/check-repo.tcl: error: a file has the word*" $out] 1
branch land/goodword "Add notes" [list tools/check-repo.tcl $repocheck notes.txt "plain\n"]
lassign [dev lander check t origin/main origin/land/goodword] rc out
check "repocheck: a clean tip passes" [list $rc [string match *check-repo* $out]] {0 0}

# Each SPDX line of a new or changed file has the copyright line before it.
branch land/nocopy "Add a tool" [list tools/x.tcl "# A tool.\n# SPDX-License-Identifier: BSD-2-Clause\nputs x\n"]
lassign [dev lander check t origin/main origin/land/nocopy] rc out
check "copyright: exit code" $rc 1
check "copyright: the reason" [string match "*no copyright line before the SPDX line: tools/x.tcl*" $out] 1
branch land/copy "Add a tool" [list tools/y.tcl "# A tool.\n# Copyright (c) 2026 Jeremy Collins\n# SPDX-License-Identifier: BSD-2-Clause\nputs y\n"]
lassign [dev lander check t origin/main origin/land/copy] rc out
check "copyright: a header with the line passes" [list $rc [string match *copyright* $out]] {0 0}

# A change of the checks loads the table of checks of the tip with
# `tools/dev.tcl check list` (#2540): a table that does not load stops
# the land.
branch land/badchecks "Break the checks" [list tools/dev.tcl "puts stderr {invalid command name \"check\"}; exit 1\n" tools/dev/checks/docs.tcl "check x docs {}\n"]
lassign [dev lander check t origin/main origin/land/badchecks] rc out
check "checktable: exit code" $rc 1
check "checktable: the reason" [string match "*the checks do not load: invalid command name*" $out] 1
branch land/goodchecks "Add a check" [list tools/dev.tcl "puts ok\n" tools/dev/checks/docs.tcl "check y docs {}\n"]
lassign [dev lander check t origin/main origin/land/goodchecks] rc out
check "checktable: a table that loads passes" [list $rc [string match *checks* $out]] {0 0}

# 7. The ledger (ztcl#2520). A ref with a message of 4 fields.
proc ledgerRef {branch text} {
    global wc
    set tree [g $wc hash-object -w -t tree --stdin << ""]
    set commit [g $wc commit-tree $tree -m $text]
    g $wc push -q -f origin $commit:refs/ledger/$branch
}
proc ledgerRefs {} {
    global wc
    lsort [lmap l [split [g $wc ls-remote origin refs/ledger/*] \n] {
        if {$l eq ""} continue
        string range [lindex $l 1] [string length refs/ledger/] end
    }]
}
set start [expr {[clock seconds] - 3600}]
branch land/led-good "Ledger good\n\nCloses #31" [list changes/led-good.md "G.\n"]
ledgerRef land/led-good "$start claude-x-1 12 3400"
branch land/led-bad "Ledger bad\n\nPart of #32" [list changes/led-bad.md "B.\n"]
ledgerRef land/led-bad "$start a b"
branch land/led-none "Ledger none" [list changes/led-none.md "N.\n"]
ledgerRef land/notest "$start m 1 1"
passes
check "ledger: the three branches land" [list [onMain changes/led-good.md] [onMain changes/led-bad.md] [onMain changes/led-none.md]] {1 1 1}
set fh [open [file join $tmp work ledger.tsv]]; set rows [split [string trim [read $fh]] \n]; close $fh
set byName [dict create]
foreach r $rows { set v [split $r \t]; dict set byName [lindex $v 3] $v }
set good [dict get $byName land/led-good]
check "ledger: good ref, issue and numbers" [lrange $good 4 5] {31 claude-x-1}
check "ledger: good ref, calls and tokens" [lrange $good 7 8] {12 3400}
# The time from the start to the land: an hour and the time of the
# passes: about 140 s on Windows.
check "ledger: good ref, the wall time" [expr {[lindex $good 6] >= 3600 && [lindex $good 6] < 4200}] 1
check "ledger: bad ref, empty fields" [lrange [dict get $byName land/led-bad] 4 8] {32 {} {} {} {}}
check "ledger: absent ref, empty fields" [lrange [dict get $byName land/led-none] 5 8] {{} {} {} {}}
check "ledger: no host or user name" [string match *[info hostname]* [join $rows]] 0
check "ledger: only the ref of a branch that stays" [ledgerRefs] land/notest
lassign [dev ledger -json] rc out
check "ledger: json" [list $rc [regexp {"branch":"land/led-good".*"rework":0} $out]] {0 1}
lassign [dev ledger] rc out
check "ledger: the summary" [list $rc [regexp -line {^\d{4}-\d\d-\d\d +\d+ } $out]] {0 1}

# ./dev ledger mark pushes the ref of the worker; a missing number is "-".
proc devIn {dir args} {
    global top
    set rc [catch {exec sh -c "cd [list $dir] && sh [list $top/dev] [join $args { }]" 2>@1} out]
    list $rc $out
}
g $wc fetch -q origin
g $wc checkout -q -B mk origin/main
lassign [devIn $wc ledger mark land/mk -model m-2 -calls 5] rc out
check "mark: exit code" $rc 0
check "mark: the text of the ref" [lindex [split [g $wc ls-remote origin refs/ledger/land/mk] \t] 1] refs/ledger/land/mk
g $wc fetch -q origin refs/ledger/land/mk
check "mark: the fields" [string trim [g $wc log -1 --format=%B FETCH_HEAD]] "- m-2 5 -"
g $wc push -q origin :refs/ledger/land/mk
# A later commit of main with "Fixes main:" that names a land is rework.
set goodSha [lindex [dict get $byName land/led-good] 2]
branch land/fix-led "Fix the ledger land\n\nFixes main: the test of [string range $goodSha 0 9]" [list changes/fix-led.md "F.\n"]
passes
lassign [dev ledger -json] rc out
check "rework: one for the land that the fix names" [regexp {"sha":"[0-9a-f]+","branch":"land/led-good"[^\}]*"rework":1} $out] 1

# The two jobs of the workflow Land. -check writes a verdict for each
# tip and lands nothing; -publish lands only a tip with "ok", runs no
# check of its own, and skips a held tip.
file delete -force [file join $tmp work freeze-t]
foreach b [heads] { g $wc push -q origin :refs/heads/land/$b }
branch land/job-good "Add k" [list changes/k.md "K.\n"]
branch land/job-notest "Add m" [list src/m.zig "pub fn m() u8 {\n    return 4;\n}\n" changes/m.md "M.\n"]
branch land/job-held "Add n" [list changes/n.md "N.\n"]
branch land/job-late "Add p" [list changes/p.md "P.\n"]
g $wc fetch -q origin
set heldTip [g $wc rev-parse origin/land/job-held]
g $wc checkout -q -B hold origin/main
wfile $wc/tools/land-hold.txt "# old branches\n$heldTip land/job-held\n"
g $wc add -A
g $wc commit -q -m "Hold a branch"
g $wc push -q origin hold:main
# The hold commit moved main, so the job branches that are not held come onto
# the new main, as their authors would. The held branch keeps its tip.
g $wc fetch -q origin
foreach b {job-good job-notest job-late} {
    g $wc checkout -q -B rb origin/land/$b
    g $wc rebase -q origin/main
    g $wc push -q -f origin rb:refs/heads/land/$b
}
g $wc checkout -q --detach origin/main
g $wc fetch -q origin
set before [g $wc rev-parse origin/main]
set v [file join $tmp verdicts.txt]
lassign [dev lander once t -check $v] rc out
g $wc fetch -q origin
check "check job: lands nothing" [list $rc [g $wc rev-parse origin/main]] [list 0 $before]
set f [open $v]; set lines [split [string trim [read $f]] \n]; close $f
check "check job: the verdicts" [lsort [lmap l $lines {lreplace [split $l] 1 1}]] [lsort {{land/job-good ok} {land/job-late ok} {land/job-notest skip no test}}]
# A new tip after the check, and lines that the check job could forge.
branch land/job-late "Add p again" [list changes/p.md "P2.\n"]
set f [open $v a]
puts $f "land/job-notest [string repeat 0 40] ok"
puts $f "land/job-notest ok"
puts $f "../main [g $wc rev-parse origin/land/job-notest] ok"
close $f
lassign [dev lander once t -publish $v] rc out
check "publish job: exit code" $rc 0
check "publish job: the good tip lands" [onMain changes/k.md] 1
check "publish job: the branches that stay" [heads] {job-held job-late job-notest}
check "publish job: a new tip waits" [onMain changes/p.md] 0
check "publish job: only the branch with no test waits for its author" [waiting] land/job-notest
lassign [dev lander once t -check $v -publish $v] rc out
check "check and publish: refused" $rc 1

# 7. A branch with a change of the docs waits for the run of Docs on
# check/land/NAME, and lands when the run is done. The lander starts that
# run with its token, and GitHub starts no workflow_run from a run of the
# token: the job wake-lander of docs.yml starts Land at the end of the
# run, also when it failed.
set f [open $top/.github/workflows/docs.yml]; set dy [read $f]; close $f
check "docs.yml: the end of a run on check/land starts Land" [regexp {\n  wake-lander:\n.*?\n    if: always\(\) && startsWith\(github\.ref, 'refs/heads/check/land/'\)\n.*?\n      actions: write\n.*?gh workflow run land\.yml} $dy] 1
if {$tcl_platform(platform) ne "windows"} {
    foreach b [heads] { g $wc push -q origin :refs/heads/land/$b }
    g $wc checkout -q -B docsyml origin/main
    wfile $wc/.github/workflows/docs.yml "jobs:\n  deploy:\n    if: github.ref == 'refs/heads/main'\n"
    g $wc add -A
    g $wc commit -q -m "Add Docs"
    g $wc push -q origin docsyml:main
    branch land/docs-page "Add more to the docs" [list docs/page.md "A page.\n" changes/page.md "Page.\n"]
    wfile $ghlog ""
    wfile $ghrun ""
    lassign [dev lander once t] rc out
    set f [open $ghlog]; set t [read $f]; close $f
    check "docs: the pass starts the run on check/land/docs-page" [string match "*workflow run docs.yml -R OWNER/REPO --ref check/land/docs-page*" $t] 1
    check "docs: the branch waits for the run" [onMain docs/page.md] 0
    wfile $ghrun "in_progress \n"
    lassign [dev lander once t] rc out
    check "docs: the run is pending, the branch waits" [onMain docs/page.md] 0
    wfile $ghrun "completed success\n"
    lassign [dev lander once t] rc out
    check "docs: the run is done, the branch lands" [onMain docs/page.md] 1
}

# The release window: tools/release-window.txt on main lets only the
# branches of the release land, for a day at most, and says why the others
# wait. A line of another form leaves main open.
foreach b [heads] { g $wc push -q origin :refs/heads/land/$b }
proc window {text} {
    global wc
    g $wc fetch -q origin
    g $wc checkout -q -B win origin/main
    wfile $wc/tools/release-window.txt $text
    g $wc add -A
    g $wc commit -q -m "Set the release window"
    g $wc push -q origin win:main
}
set iso {clock format [expr {[clock seconds] + $d}] -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC}
set d -3600; set since [eval $iso]
window "# The release window\n1.0.0-beta.29 Chase $since\n"
branch land/win-other "Add w1" [list changes/w1.md "W1.\n"]
branch land/release-29-fix "Add w2" [list changes/w2.md "W2.\n"]
lassign [dev lander once t] rc out
check "window: exit code" $rc 0
check "window: the branch of the release lands" [onMain changes/w2.md] 1
check "window: another branch waits" [list [onMain changes/w1.md] [heads]] {0 win-other}
check "window: the reason names the release, who, and since when" [llength [lsearch -all -inline -glob [split $out \n] "*land/win-other*closed for the release 1.0.0-beta.29 by Chase since $since*"]] 1
set v [file join $tmp verdicts-win.txt]
lassign [dev lander once t -check $v] rc out
set f [open $v]; set vt [string trim [read $f]]; close $f
# The check job looks at no window: it cannot know of a red main, so the
# job that lands decides.
check "window: the check job gives no reason of the window" [string match "*closed for the release*" $vt] 0
lassign [dev lander once t -publish $v] rc out
check "window: the publish job keeps the branch waiting" [list [onMain changes/w1.md] [heads]] {0 win-other}
# A red main during the window: its repair lands, a land/fix-* with no
# line "Fixes main:" and the branch of the release wait.
wfile [file join $tmp work freeze-t] "main is red\n"
branch land/fix-win-red "Fix the red main\n\nFixes main: main is red" [list changes/w5.md "W5.\n"]
branch land/fix-win-other "Fix something" [list changes/w6.md "W6.\n"]
branch land/release-29-two "Add w7" [list changes/w7.md "W7.\n"]
dev lander once t
check "window and freeze: the repair of main lands" [onMain changes/w5.md] 1
check "window and freeze: the others wait" [list [onMain changes/w6.md] [onMain changes/w7.md] [onMain changes/w1.md]] {0 0 0}
# The same with the two jobs of land.yml: the check job starts with no
# freeze file, and the publish job has it.
file delete [file join $tmp work freeze-t]
branch land/fix-win-red2 "Fix the red main again\n\nFixes main: main is red" [list changes/w8.md "W8.\n"]
set v2 [file join $tmp verdicts-win2.txt]
dev lander once t -check $v2
wfile [file join $tmp work freeze-t] "main is red\n"
dev lander once t -publish $v2
check "window and freeze, two jobs: the repair of main lands" [onMain changes/w8.md] 1
check "window and freeze, two jobs: the others wait" [list [onMain changes/w6.md] [onMain changes/w7.md] [onMain changes/w1.md]] {0 0 0}
file delete [file join $tmp work freeze-t]
foreach b {fix-win-other release-29-two} { g $wc push -q origin :refs/heads/land/$b }
# The lander takes only a branch on the newest main, and each change of
# the window is a commit on main: so each branch comes after it.
window "1.0.0-beta.29 Chase $since land/win-pat*\n"
branch land/win-pattern "Add w3" [list changes/w3.md "W3.\n"]
branch land/win-other "Add w1" [list changes/w1.md "W1.\n"]
dev lander once t
check "window: a pattern of the line lets a branch in" [list [onMain changes/w3.md] [onMain changes/w1.md]] {1 0}
set d -90000; window "1.0.0-beta.29 Chase [eval $iso]\n"
branch land/win-other "Add w1" [list changes/w1.md "W1.\n"]
dev lander once t
check "window: a day after it was closed, main is open" [onMain changes/w1.md] 1
window "beta29 Chase yesterday\n"
branch land/win-bad "Add w4" [list changes/w4.md "W4.\n"]
dev lander once t
check "window: a line of another form leaves main open" [onMain changes/w4.md] 1

# The guard of the lander and of CI lands only by hand. Each branch passes
# each other check: a file and a changes/ entry.
foreach b [heads] { g $wc push -q origin :refs/heads/land/$b }
set guard {
    guard-workflow .github/workflows/new.yml
    guard-action .github/actions/x/action.yml
    guard-dev dev
    guard-dev-cmd dev.cmd
    guard-dev-tcl tools/dev.tcl
    guard-lander tools/dev/lander/pass.tcl
    guard-land-tcl tools/land.tcl
    guard-program zig-out/bin/ztcl
    guard-state .dev/lander/x.txt
    guard-handoff handoff/verdicts.txt
}
set i 0
foreach {b path} $guard {
    branch land/$b "Change $path" [list $path "# changed\n" changes/guard[incr i].md "Guard.\n"]
}
branch land/guard-near "Add a file beside the guard" [list tools/devtools.txt "near\n" changes/near.md "Near.\n"]
passes
foreach {b path} $guard {
    check "guard: $b does not land" [onMain $path] 0
    check "guard: the reason names $path" [expr {[llength [lsearch -all -glob [events SKIP] "*land/$b*`$path`*lands only by hand*"]] >= 1}] 1
}
check "guard: a file whose name only begins like the guard lands" [onMain tools/devtools.txt] 1
# The two jobs of land.yml: the check job says skip, and the publish job
# refuses also a forged verdict ok.
set v [file join $tmp verdicts-guard.txt]
lassign [dev lander once t -check $v] rc out
set f [open $v]; set vt [read $f]; close $f
check "guard, check job: a skip with the reason" [regexp {land/guard-dev [0-9a-f]{40} skip it changes `dev`\.} $vt] 1
g $wc fetch -q origin
set forged ""
foreach {b path} $guard { append forged "land/$b [g $wc rev-parse origin/land/$b] ok\n" }
wfile $v $forged
lassign [dev lander once t -publish $v] rc out
check "guard, publish job: a verdict ok does not land it" [lmap {b path} $guard {onMain $path}] [lrepeat [expr {[llength $guard] / 2}] 0]
check "guard: the branches stay" [heads] [lsort [lmap {b path} $guard {set b}]]

if {!$fails && ![info exists env(KEEP)]} { file delete -force $tmp }
puts [expr {$fails ? "lander: $fails failed" : "lander: all passed"}]
exit [expr {$fails > 0}]
