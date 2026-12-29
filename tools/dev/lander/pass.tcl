# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Whoever makes the lander load, run, or believe a file that is new to
# it adds that file to the list of the door of the hub first
# (server/locked.tcl there), and then to lockGlobs below.
#
# One pass of the fast lander on a repository (ztcl#2408):
#
# 1. Take the lock of the repository, fetch, and make the worktree
#    WORK/lander-REPO at origin/main.
# 2. Take each branch land/* of origin in the order of its last commit
#    (only land/fix-* with a "Fixes main:" line that names a failure of
#    WORK/freeze-REPO while it exists: main is red).
# 3. Merge it onto main in the worktree, so the checks see the branch on
#    main. No commit of the branch changes, so it keeps the signature of
#    its author (../sign.tcl). A conflict skips the branch, and its author
#    brings their own commits onto the newest main.
# 4. Run the basic checks (checks.tcl) and, for a change of the Docs
#    build, the proof: a green Docs run on check/NAME.
# 5. Land the first branch that passes: look at the signatures,
#    fast-forward main to its tip with no commit of the lander, log LANDED,
#    write a row of the ledger (tools/dev/ledger.tcl), comment on each
#    issue that a commit names, and delete the branch. The workflow runs
#    again for the next.
#
# A skip goes to the events log once for each branch and tip, and a branch
# that needs a change of its author gets a comment with the reason on each
# issue that its commits name.

namespace eval dev::lander {}

# The proof of a branch that changes the Docs build: a green run of the
# workflow Docs on check/NAME, the branch merged into main. Gives "" when
# the proof is there, else the reason to wait.
proc dev::lander::proof {c name} {
    if {[dict get $c repo] eq "flight-manual"} { return "" }
    set re {^(\.github/|build\.zig|docs/|book/|README\.md|CHANGELOG\.md|web/|tools/docs/|examples/|src/themes/ember\.css|tests/site-|tools/(site|cli-doc|api-gen|samples|refdoc|pictures|game-shots|ref-looks|guide/))}
    if {![llength [lsearch -all -inline -regexp [files $c] $re]]} { return "" }
    # A repository with no workflow Docs has no proof to give.
    if {[catch {gitOrFail $c show q:.github/workflows/docs.yml} docs]} { return "" }
    if {[string first "if: github.ref == 'refs/heads/main'" $docs] < 0} {
        return "docs.yml of the branch deploys from a branch"
    }
    set slug [slug [dict get $c repo]]
    set tip [git $c rev-parse --short origin/$name]
    file mkdir [workFile proof]
    set st [workFile proof [string map {/ _} $name]@$tip]
    if {![file exists $st]} {
        if {[dict get $c dry]} { return "docs run needed (dry: not started)" }
        git $c push -q origin :refs/heads/check/$name
        if {[catch {gitOrFail $c push -q origin q:refs/heads/check/$name}]} { return "push of check/$name failed" }
        if {[catch {exec gh workflow run docs.yml -R $slug --ref check/$name 2>@1}]} { return "docs run did not start" }
        dev::write $st [git $c rev-parse q]\n
        return "docs run started"
    }
    set sha [string trim [dev::read $st]]
    if {[catch {exec gh run list -R $slug -w Docs -b check/$name -L 5 --json headSha,status,conclusion \
            -q ".\[\]|select(.headSha==\"$sha\")|\"\\(.status) \\(.conclusion)\"" 2>@1} r]} { return "docs run pending" }
    set r [lindex [split $r \n] 0]
    switch -glob -- $r {
        "completed success" { return "" }
        completed* {
            # A change on main can fix the failure: when main moved, the
            # merge is another commit, and it gets a new run. Two
            # failed runs of one tip of the branch stop the runs, so a
            # branch that fails in each run starts no run on each move of
            # main. A new tip of the branch starts again.
            if {[git $c rev-parse q] ne $sha} {
                set fails $st.fails
                if {[file exists $fails]} {
                    return "docs run failed twice on check/$name: no new run until a new tip of $name"
                }
                dev::write $fails 1\n
                file delete $st
                return [proof $c $name]
            }
            return "docs run failed on check/$name"
        }
        default { return "docs run pending" }
    }
}

# The issues that the commit messages of the range FROM..TO name.
proc dev::lander::issuesOf {c from {to HEAD}} {
    set ns {}
    foreach {- n} [regexp -all -nocase -inline {(?:closes|fixes|refs|part of) #([0-9]+)} [git $c log --format=%B $from..$to]] {
        lappend ns $n
    }
    lsort -integer -unique $ns
}

# The issues of these that a commit of the range closes: they ship with it.
proc dev::lander::closesOf {c from {to HEAD}} {
    set ns {}
    foreach {- n} [regexp -all -nocase -inline {\m(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)\s+#([0-9]+)\M} [git $c log --format=%B $from..$to]] {
        lappend ns $n
    }
    lsort -integer -unique $ns
}

# The pictures for the comment on issue N: the Markdown of each line
# "Shot: PATH" of a commit of the range that names #N, when PATH is a
# picture in the landed tree. A picture goes in a repository for its own
# use, never only for an issue.
proc dev::lander::shots {c from to n slug sha} {
    set out {}
    foreach commit [split [git $c rev-list --reverse $from..$to] \n] {
        if {$commit eq ""} continue
        set msg [git $c log -1 --format=%B $commit]
        if {![regexp -nocase "#$n\\M" $msg]} continue
        foreach {- path} [regexp -all -inline -line {^Shot:\s*(\S+)\s*$} $msg] {
            if {![regexp -nocase {\.(png|jpe?g|gif|webp|svg)$} $path]} continue
            if {[git $c cat-file -t $to:$path] ne "blob"} continue
            set md "!\[[file tail $path]\](https://raw.githubusercontent.com/$slug/$sha/$path)"
            if {$md ni $out} { lappend out $md }
        }
    }
    join $out \n
}

# One pass. With dry, the pass lands nothing: it prints what it would do.
# Gives the list of the landed branches.
# Freezes the lands of REPO while the last run of a workflow of the gate
# on main failed on GitHub, and ends a freeze that it made when the runs
# pass again. A freeze of the gate stays until the gate is green.
# 1 when a commit of BRANCH after FROM has a line "Fixes main: TEXT",
# and TEXT (4 characters or more) is in the text FREEZE of the freeze
# file.
proc dev::lander::fixesRed {c from branch freeze} {
    set body [git $c log --format=%B $from..$branch]
    foreach {- text} [regexp -all -inline -line {^Fixes main:\s*(.+?)\s*$} $body] {
        if {[string length $text] >= 4 && [string first $text $freeze] >= 0} { return 1 }
    }
    return 0
}

proc dev::lander::githubFreeze {repo} {
    set fz [workFile freeze-$repo]
    set bad [dev::gate::lastFails $repo]
    if {$bad ne "" && ![file exists $fz]} {
        dev::write $fz "main of $repo is red on GitHub: $bad (lander, [clock format [clock seconds] -format %H:%M])\n"
        event RED $repo "GitHub: $bad"
    } elseif {$bad eq "" && [file exists $fz] && [string match "*(lander,*" [dev::read $fz]]} {
        file delete -force $fz
        event GREEN $repo "GitHub runs pass"
    }
}

# The lander as a workflow of GitHub (.github/workflows/land.yml) runs a
# pass in two jobs. The MODE "check" has no rights: it merges and checks
# each branch, and writes one verdict for each tip to the file HANDOFF,
# with no push and no comment. The mode "publish" has rights and runs no
# code of a branch: it takes the tips from its own fetch, lands a tip only
# when the file says "ok" for it, and runs the proof, the push, and the
# comments itself. "" is the lander of a host, which does both.
namespace eval dev::lander {
    variable verdicts {}
    # The guard of the lander and of CI: the files that only a land by hand
    # may change, after a read for security. The same list as in the door
    # of the hub (server/locked.tcl there), with its reasons: ./dev runs on
    # zig-out/bin/ztcl when it is there, the lander keeps what it knows in
    # .dev/, and the publish job reads the results of the checks from
    # handoff/. A pattern of `string match` lets * match a "/" too.
    variable lockGlobs {.github/* tools/land.tcl dev dev.cmd tools/dev.tcl tools/dev/* zig-out/* .dev/* handoff/*}
}

# The files of the guard that the range FROM..TO changes (lockGlobs), or
# the error LAND LOCKREAD when git cannot list them. --no-renames: a file
# of the guard that moves counts, under its old name and its new one. -z:
# git puts a name with a letter outside of ASCII or a quote in quotes,
# which no pattern matches; with -z each name comes as it is.
proc dev::lander::locked {c from to} {
    variable lockGlobs
    if {[catch {gitOrFail $c diff -z --name-only --no-renames $from $to} out]} {
        return -code error -errorcode {LAND LOCKREAD} "the files of the branch cannot be listed"
    }
    set found {}
    foreach f [split $out \0] {
        if {$f eq ""} continue
        foreach g $lockGlobs {
            if {[string match $g $f]} { lappend found $f; break }
        }
    }
    return $found
}

# The reason of a skip for a branch that changes the guard, or "".
proc dev::lander::lockWhy {c from to} {
    if {[catch {locked $c $from $to} files]} { return $files }
    if {![llength $files]} { return "" }
    return "it changes [join [lmap f [lrange $files 0 9] {string cat `$f`}] {, }][expr {[llength $files] > 10 ? ", and more" : ""}]. A change of the guard of the lander (`.github/`, `tools/land.tcl`, `dev`, `dev.cmd`, `tools/dev.tcl`, `tools/dev/`, `zig-out/`, `.dev/`, `handoff/`) lands only by hand, after a read for security"
}

# The verdicts of the file PATH of a check job: a dict NAME@TIP -> {ok},
# {gone}, or {skip WHY}. The job ran the code of the branches, so each
# line is read as data: a line of another form is dropped.
proc dev::lander::readVerdicts {path} {
    set d [dict create]
    if {![file exists $path]} { return $d }
    foreach line [split [dev::read $path] \n] {
        if {[string length $line] > 500} continue
        if {![regexp {^(land/[A-Za-z0-9._/-]+) ([0-9a-f]{40}) (ok|gone|skip)(?: ([^\t\r]+))?$} $line -> name tip kind why]} continue
        if {[string match */../* /$name/]} continue
        dict set d $name@$tip [expr {$kind eq "skip" ? [list skip $why] : $kind}]
    }
    return $d
}

# The tips that never land: the first word of each line of
# tools/land-hold.txt on main. Old branches that wait for their author.
proc dev::lander::held {c} {
    if {[catch {gitOrFail $c show origin/main:tools/land-hold.txt} text]} { return {} }
    set out {}
    foreach line [split $text \n] {
        set w [lindex [split [string trim $line]] 0]
        if {[regexp {^[0-9a-f]{40}$} $w]} { lappend out $w }
    }
    return $out
}

# The release window: tools/release-window.txt on main closes main to each
# branch but those of one release, while the release is made. Its first
# line that is no comment is "VERSION NAME SINCE ?PATTERN ...?": the
# version, who closed main, the time in UTC (2026-12-23T10:00:00Z), and the
# glob patterns of the branches that may land, land/release-* by default.
# The window ends when the release vVERSION is published on GitHub, and at
# the latest a day after SINCE; the line can stay. Gives {} when main is
# open, else a dict with version, name, since, until, and patterns.
proc dev::lander::window {c repo {now ""}} {
    if {$now eq ""} { set now [clock seconds] }
    if {[catch {gitOrFail $c show origin/main:tools/release-window.txt} text]} { return {} }
    foreach line [split $text \n] {
        set line [string trim $line]
        if {$line eq "" || [string index $line 0] eq "#"} continue
        if {[string length $line] > 500} { return {} }
        set w [split [regsub -all {\s+} $line " "] " "]
        lassign $w version name since
        if {![regexp {^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$} $version]
            || ![regexp {^[A-Za-z][A-Za-z0-9 ._-]*$} $name]
            || [catch {clock scan $since -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC} t]} {
            event SKIP $repo "tools/release-window.txt: a line of another form, main stays open: $line"
            return {}
        }
        set until [expr {$t + 86400}]
        if {$now < $t || $now >= $until} { return {} }
        if {[released $repo $version]} { return {} }
        set patterns [lrange $w 3 end]
        if {![llength $patterns]} { set patterns {land/release-*} }
        return [dict create version $version name $name since $since \
            until [clock format $until -format %Y-%m-%dT%H:%M:%SZ -timezone :UTC] patterns $patterns]
    }
    return {}
}

# True when the release vVERSION of the repository is published on GitHub:
# it exists and is no draft. A repository with no origin on GitHub, or no
# answer of gh, counts as not published.
proc dev::lander::released {repo version} {
    if {[catch {slug $repo} s]} { return 0 }
    if {[catch {exec gh release view v$version -R $s --json isDraft -q .isDraft} d]} { return 0 }
    return [expr {[string trim $d] eq "false"}]
}

# True when the branch has a merge, and the branch changes a file of main: the
# merge then has work that no other commit has. A conflict counts as work, and
# so does an error of git.
proc dev::lander::mergeBrings {c main tip} {
    if {[catch {gitOrFail $c rev-list --merges $main..$tip} merges]} { return 1 }
    if {[string trim $merges] eq ""} { return 0 }
    if {[catch {gitOrFail $c merge-tree --write-tree $main $tip} tree]} { return 1 }
    return [expr {[string trim $tree] ne [git $c rev-parse $main^{tree}]}]
}

proc dev::lander::pass {repo {dry 0} {mode ""} {handoff ""}} {
    variable verdicts
    set src [checkout $repo]
    set wt [workFile lander-$repo]
    set lock [dev::land::lock [workFile lock-$repo] "lander $repo"]
    try {
        exec git -C $src fetch -q --prune origin 2>@1
        catch {exec git -C $src worktree remove --force $wt 2>@1}
        exec git -C $src worktree add -q --detach $wt origin/main 2>@1
        set c [dict create repo $repo dir $wt base "" tip q dry $dry]
        set base [git $c rev-parse HEAD]
        set pat refs/remotes/origin/land/*
        set out {}
        set hold [held $c]
        # Only the job that lands looks at the window: the check job of
        # land.yml starts with no freeze file, so it cannot tell that the
        # repair of a red main may land.
        set win [expr {$mode eq "check" ? {} : [window $c $repo]}]
        if {$mode eq "publish"} { set verdicts [readVerdicts $handoff] }
        if {!$dry && $mode ne "check"} { githubFreeze $repo }
        # A red main takes only its repair, also while a release window is
        # closed: else no branch could repair main until the window ends.
        if {[file exists [workFile freeze-$repo]]} { set pat refs/remotes/origin/land/fix-*; set win {} }
        set ignore [setting ignore]
        set landed {}; set skipped {}; set items {}; set firstMerge ""
        foreach b [split [git $c for-each-ref --sort=committerdate --format=%(refname:short) $pat] \n] {
            if {$b eq ""} continue
            set name [string range $b [string length origin/] end]
            if {[list $repo $name] in $ignore} continue
            set tip [git $c rev-parse origin/$name]
            if {$tip in $hold} continue
            if {[dict size $win] && ![apply {{name ps} {
                    foreach p $ps { if {[string match $p $name]} { return 1 } }
                    return 0 }} $name [dict get $win patterns]]} {
                set why "main is closed for the release [dict get $win version] by [dict get $win name] since [dict get $win since], until it is published or [dict get $win until]"
                if {$mode eq "check"} { lappend out "$name $tip skip $why" } else { lappend skipped [list $name $why] }
                continue
            }
            set before [git $c rev-parse HEAD]
            dict set c base $before
            dict set c own $b
            # A branch with no commit, or whose commits are each on main
            # (git cherry marks each one "-"), has nothing to land: delete
            # it. An error of git cherry skips the branch.
            if {[catch {gitOrFail $c cherry $before $b} cherry]} {
                lappend skipped [list $name "git cherry failed"]
                continue
            }
            # In a freeze, a fix branch lands only when one of its commits
            # has a line "Fixes main: TEXT" whose TEXT is in the freeze
            # file: a branch that does not fix the red main waits, whatever
            # its name.
            if {[file exists [workFile freeze-$repo]] && ![fixesRed $c $before $b [dev::read [workFile freeze-$repo]]]} {
                lappend skipped [list $name "frozen: no \"Fixes main:\" line names a failure of the freeze"]
                continue
            }
            # It does not list a merge either, so a merge with a repair of its
            # own is no reason to delete the branch.
            if {![regexp -line {^[+]} $cherry] && ![mergeBrings $c $before $tip]} {
                if {$mode eq "check"} {
                    lappend out "$name $tip gone"
                } elseif {$dry} {
                    puts "dry: delete $name (each commit is on main)"
                } else {
                    # With a lease: a commit that comes in between stays.
                    if {[catch {gitOrFail $c push -q --force-with-lease=refs/heads/$name:$tip origin :refs/heads/$name}]} continue
                    event GONE $repo "$name (each commit is on main)"
                }
                continue
            }
            git $c checkout -q -B q $before
            set left [dev::sign::merge $wt $name $tip]
            set why [expr {$left eq "" ? "" : $left eq "?" ? "the merge failed" : "conflict"}]
            # The lander fast-forwards main to the tip, so the tip must sit on
            # the newest main. A branch that only merges is still behind, and
            # its author brings its commits onto main. This also keeps a behind
            # branch from taking the one land of the pass.
            if {$why eq "" && [catch {gitOrFail $c merge-base --is-ancestor $before $tip}]} {
                set why "`$name` is not on the newest main: bring your own commits onto it, by a rebase or a signed merge of origin/main into the branch, and push it again"
            }
            # The guard lands only by hand. This code comes from main, so a
            # branch cannot remove the lock, and the publish job looks
            # again for itself: a verdict ok of the check job does not pass it.
            if {$why eq ""} { set why [lockWhy $c $before $tip] }
            if {$why eq "" && $mode eq "publish"} {
                # The verdict of the check job on this tip. A tip with none
                # waits for the next pass with no comment.
                set v [expr {[dict exists $verdicts $name@$tip] ? [dict get $verdicts $name@$tip] : {skip {no check of this tip yet}}}]
                if {[lindex $v 0] eq "skip"} { set why [lindex $v 1] } elseif {$v ne "ok"} { set why "no check of this tip yet" }
            } elseif {$why eq ""} {
                set why [basic $c]
            }
            if {$mode eq "check"} {
                lappend out [expr {$why eq "" ? "$name $tip ok" : "$name $tip skip [string map {\n { } \t { } \r { }} [string range $why 0 299]]"}]
            } elseif {$why eq ""} {
                # Not in the check job, which has no token. Any other error
                # than the silence of GitHub stops the pass, so that it shows.
                try {
                    set odd [dev::sign::unsigned $wt $before $tip]
                    if {[llength $odd]} { set why [dev::sign::words $odd] }
                } trap {LAND ASK} text { set why $text }
                if {$why eq ""} { set why [proof $c $name] }
            }
            if {$why eq "" && ($mode eq "check" || ![llength $landed])} {
                # One branch at a time: in the publish pass only the first
                # branch that passes lands, and the workflow runs again for
                # the next. A later branch that passes waits with no comment.
                # Each branch is checked on main, not on a stack, so HEAD
                # goes back to the base. The check job writes a verdict for
                # every tip.
                git $c checkout -q --detach q
                set firstMerge [git $c rev-parse HEAD]
                lappend landed $name
                lappend items [list $name $tip]
                git $c checkout -q --detach $before
            } elseif {$why eq ""} {
                git $c checkout -q --detach $before
            } else {
                git $c checkout -q --detach $before
                lappend skipped [list $name $why]
            }
        }
        if {$mode eq "check"} {
            dev::write $handoff [join $out \n]\n
            return {}
        }
        if {$dry} {
            foreach s $skipped { puts "dry: skip [lindex $s 0] ([lindex $s 1])" }
        } elseif {![llength $landed]} {
            logSkips $c $repo $skipped
        }
        if {![llength $landed]} { return {} }
        git $c checkout -q --detach $firstMerge
        set issues [issuesOf $c $base]
        if {$dry} {
            puts "dry: would land [join $landed { }] on $repo; issues [join $issues { }]"
            return $landed
        }
        git $c fetch -q origin main
        if {[git $c rev-parse origin/main] ne $base} {
            event SKIP $repo "main moved: the next pass"
            logSkips $c $repo $skipped
            return {}
        }
        if {[catch {dev::sign::merged $wt $items $base} tip opts]} {
            # The author hears of a branch that cannot fast-forward. For a
            # silence of GitHub, the branch waits.
            switch [dict get $opts -errorcode] {
                {LAND MERGE} - {LAND ASK} { foreach name $landed { lappend skipped [list $name $tip] } }
                default { return -options $opts $tip }
            }
            logSkips $c $repo $skipped
            return {}
        }
        gitOrFail $c push -q origin $tip:refs/heads/main
        gitOrFail $c checkout -q --detach $tip
        set sha [git $c rev-parse --short=10 HEAD]
        event LANDED $repo "$sha [join $landed { }] [join $issues { }]"
        if {[llength $issues] && ![catch {slug $repo} slug]} {
            set next [nextOf $repo]
            # What a land closes goes into the milestone of the next release, so
            # the milestone shows what the release has.
            foreach n [closesOf $c $base] {
                # An issue of a release that is out stays there.
                if {![catch {exec gh issue view $n -R $slug --json milestone -q .milestone.title 2>@1} has] && [regexp {^v\d} $has] && $has ne $next} continue
                if {[catch {exec gh issue edit $n -R $slug --milestone $next 2>@1} err]} { event MILESTONE $repo "#$n does not go into $next: [lindex [split $err \n] 0]" }
            }
            foreach n $issues {
                set text "Landed on main in $sha; ships in $next."
                set pics [shots $c $base HEAD $n $slug [git $c rev-parse HEAD]]
                if {$pics ne ""} { append text "\n\n$pics" }
                catch {exec gh issue comment $n -R $slug -b $text 2>@1}
            }
        }
        # After the push, so that the comments do not hold up the stack.
        logSkips $c $repo $skipped
        # The row of each branch in the ledger (tools/dev/ledger.tcl). It
        # never stops the pass.
        foreach name $landed {
            catch {dev::ledger::record $wt $repo $name $base $sha}
        }
        foreach name $landed {
            git $c push -q origin :refs/heads/$name
            if {![catch {exec git -C $wt ls-remote -q --exit-code origin refs/heads/check/$name}]} {
                git $c push -q origin :refs/heads/check/$name
            }
        }
        return $landed
    } finally {
        catch {exec git -C $src worktree remove --force $wt 2>@1}
        file delete -force $lock
    }
}

# Logs each skip once for each branch and tip (no line at each pass), and
# writes the file waiting-REPO.txt: a line "NAME: REASON" for each branch
# of this pass that only its author can cure (a reason that publicWhy
# gives as text). The workflow Land goes red on a line there, so a branch
# with no test does not wait in silence. A tip in tools/land-hold.txt
# never gets there.
proc dev::lander::logSkips {c repo skipped} {
    set seen [workFile skipped-$repo]
    set known [expr {[file exists $seen] ? [split [dev::read $seen] \n] : {}}]
    set waiting {}
    foreach s $skipped {
        lassign $s name why
        set text [publicWhy $why]
        if {$text ne ""} { lappend waiting "$name: [string map {\n { } \r { }} $text]" }
        set key "$name@[git $c rev-parse --short origin/$name] $why"
        # The full hash: git can make the short one longer.
        set at "$name@[git $c rev-parse origin/$name]"
        if {$key in $known} continue
        dev::write $seen $key\n a
        event SKIP $repo "$name ($why)"
        if {$text eq "" || "said $at" in $known} continue
        dev::write $seen "said $at\n" a
        lappend known "said $at"
        catch {saySkip $c $repo $name $text}
    }
    dev::write [workFile waiting-$repo.txt] [join [lmap w $waiting {string cat $w \n}] ""]
}

# The text of the reason WHY for a public comment. A reason can hold the
# output of a script, with a path of this host, or the name and the email
# of a person: those give a fixed text. A reason with no pattern here gives
# a text with no detail. "" is a branch that can land at a later pass with
# no change of its author: a freeze, a Docs run that goes on, or an error
# of git, of GitHub, or of this host.
proc dev::lander::publicWhy {why} {
    foreach {p text} {
        frozen:* ""
        "main is closed for the release *" ""
        "git cherry failed" ""
        "no check of this tip yet" ""
        "the merge failed" ""
        "GitHub gives no answer" ""
        "GitHub made no merge of *" *
        "the merge * of GitHub has *" *
        "a commit has no valid signature: *" *
        "zig fmt did not run" ""
        "docs run failed twice on *" *
        "docs run failed on *" *
        "docs run *" ""
        "push of check/*" ""
        conflict "a conflict with main or with a branch before it in the queue: merge main into the branch, and sign that merge"
        "`*` is not on the newest main: *" *
        "zig fmt" "a file fails `zig fmt --check`"
        "the author of *" "the author of a commit is not the owner"
        "the committer of *" "the committer of a commit is not the owner"
        "fails tools/check-repo.tcl:*" "the check tools/check-repo.tcl fails"
        "the checks do not load:*" "the checks of tools/dev/checks do not load"
        "no test" "no test: add one, or a line `No-test: REASON` in the message of a commit"
        "no docs or changes/ entry" "no docs or changes/ entry: add a file in docs/, changes/, or book/"
        "no entry in docs/reference/ for *" *
        "no copyright line before the SPDX line: *" *
        "src/* has * lines, more than *" *
        "the row of src/* in file-size.tsv goes up from *" *
        "* is not in docs/site/fm/pages.fm" *
        "adds a symbolic link" *
        "adds a cache or zig-out" *
        "adds a local path *" "a line has the path of a home folder"
        "docs.yml of the branch deploys from a branch" *
        "it changes * lands only by hand, after a read for security" *
        "the files of the branch cannot be listed" ""
    } {
        if {[string match $p $why]} { return [expr {$text eq "*" ? $why : $text}] }
    }
    return "a basic check fails"
}

# Comments the reason WHY of a skip on each issue that the commits of the
# branch NAME name, and on the tip commit of the branch when they name
# none. The reason is on a host that its author may not see, and a
# refused branch looks like a slow lander.
proc dev::lander::saySkip {c repo name why} {
    set slug [slug $repo]
    set from [git $c merge-base origin/main origin/$name]
    set text "The lander did not land `$name` at [git $c rev-parse --short=10 origin/$name]:\n\n    [string range $why 0 999]\n\n`./dev lander check $repo origin/main origin/$name -dir .` gives the full reason of a basic check. A new commit on the branch gives it a new try."
    set issues [issuesOf $c $from origin/$name]
    foreach n $issues {
        catch {exec gh issue comment $n -R $slug -b $text 2>@1}
    }
    if {![llength $issues]} {
        set tip [git $c rev-parse origin/$name]
        catch {exec gh api repos/$slug/commits/$tip/comments -f body=$text 2>@1}
    }
}
