# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# One pass of the fast lander on a repository (ztcl#2408):
#
# 1. Take the lock of the repository, fetch, and make the worktree
#    WORK/lander-REPO at origin/main.
# 2. Take each branch land/* of origin in the order of its last commit
#    (only land/fix-* with a "Fixes main:" line that names a failure of
#    WORK/freeze-REPO while it exists: main is red).
# 3. Rebase it on the stack. The known conflicts resolve: a file of suite
#    counts takes the copy of main, and a list of test imports
#    (src/ztcl.zig, src/tests.zig) keeps both sides when each side only
#    adds lines. Any other conflict skips the branch.
# 4. Run the basic checks (checks.tcl) and, for a change of the Docs
#    build, the proof: a green Docs run on check/NAME.
# 5. Push the stack to main, log LANDED, write a row of the ledger for
#    each branch (tools/dev/ledger.tcl), delete each land/NAME and each
#    other branch that the land finished (dropFinished), and comment on
#    each issue that a commit names, with the deleted branches.
#
# A skip goes to the events log once for each branch and tip, and a branch
# that needs a change of its author gets a comment with the reason on each
# issue that its commits name.

namespace eval dev::lander {}

# The files of a conflict that resolve, and how.
proc dev::lander::resolvable {f} {
    if {[regexp {^docs/dev/(suite-counts|tksuite).*\.tsv$} $f]} { return ours }
    if {$f in {src/ztcl.zig src/tests.zig}} { return union }
    return ""
}

# Keeps both sides of each conflict block of a file, in the diff3 form
# (git checkout --conflict=diff3): ours, then theirs. Gives 0 and changes
# nothing when the base part of a block has a line: then a side changed or
# removed a line of the base, and the conflict is no pair of additions.
proc dev::lander::union {path} {
    set out {}
    set state text
    foreach l [split [dev::read $path] \n] {
        switch -glob -- $state,$l {
            text,<<<<<<<* { set state ours }
            ours,|||||||* { set state base }
            base,======= { set state theirs }
            ours,======= { return 0 }
            theirs,>>>>>>>* { set state text }
            base,* { return 0 }
            default { lappend out $l }
        }
    }
    dev::write $path [join $out \n]
    return 1
}

# Rebases the branch `b` on `onto` in the worktree, with the known
# resolutions. Gives "" when the rebase ends, "conflict", or "the rebase
# failed" for an error of git with no conflict, such as a full disk.
proc dev::lander::rebase {c b onto} {
    git $c checkout -q -B q $b
    if {![catch {gitOrFail $c rebase -q $onto}]} { return "" }
    for {set i 0} {$i < 8} {incr i} {
        set u [lsearch -all -inline -not [split [git $c diff --name-only --diff-filter=U] \n] ""]
        if {![llength $u]} { return "the rebase failed" }
        foreach f $u {
            switch -- [resolvable $f] {
                ours { gitOrFail $c checkout -q --ours -- $f }
                union {
                    gitOrFail $c checkout --conflict=diff3 -- $f
                    if {![union [file join [dict get $c dir] $f]]} { return conflict }
                }
                default { return conflict }
            }
            gitOrFail $c add $f
        }
        if {![catch {exec env GIT_EDITOR=true git -C [dict get $c dir] rebase --continue 2>@1}]} { return "" }
    }
    return conflict
}

# The proof of a branch that changes the Docs build: a green run of the
# workflow Docs on check/NAME, the branch rebased on main. Gives "" when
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
            # rebased branch is another commit, and it gets a new run. Two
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
# pass in two jobs. The MODE "check" has no rights: it rebases and checks
# each branch, and writes one verdict for each tip to the file HANDOFF,
# with no push and no comment. The mode "publish" has rights and runs no
# code of a branch: it takes the tips from its own fetch, lands a tip only
# when the file says "ok" for it, and runs the proof, the push, and the
# comments itself. "" is the lander of a host, which does both.
namespace eval dev::lander {
    variable verdicts {}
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
        if {$mode eq "publish"} { set verdicts [readVerdicts $handoff] }
        if {!$dry && $mode ne "check"} { githubFreeze $repo }
        if {[file exists [workFile freeze-$repo]]} { set pat refs/remotes/origin/land/fix-* }
        set ignore [setting ignore]
        set landed {}; set skipped {}; set tips [dict create]
        foreach b [split [git $c for-each-ref --sort=committerdate --format=%(refname:short) $pat] \n] {
            if {$b eq ""} continue
            set name [string range $b [string length origin/] end]
            if {[list $repo $name] in $ignore} continue
            set tip [git $c rev-parse origin/$name]
            if {$tip in $hold} continue
            set before [git $c rev-parse HEAD]
            dict set c base $before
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
            if {![regexp -line {^[+]} $cherry]} {
                if {$mode eq "check"} {
                    lappend out "$name $tip gone"
                } elseif {$dry} {
                    puts "dry: delete $name (each commit is on main)"
                } else {
                    git $c push -q origin :refs/heads/$name
                    event GONE $repo "$name (each commit is on main)"
                }
                continue
            }
            set why [rebase $c $b $before]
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
                set why [proof $c $name]
            }
            if {$why eq ""} {
                git $c checkout -q --detach q
                lappend landed $name
                dict set tips $name $tip
            } else {
                git $c rebase --abort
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
        set issues [issuesOf $c $base]
        if {$dry} {
            puts "dry: would land [join $landed { }] on $repo; issues [join $issues { }]"
            return $landed
        }
        git $c fetch -q origin main
        if {[git $c rev-parse origin/main] ne $base && [catch {gitOrFail $c rebase -q origin/main}]} {
            event SKIP $repo "main moved and the stack does not rebase"
            logSkips $c $repo $skipped
            return {}
        }
        gitOrFail $c push -q origin HEAD:refs/heads/main
        set sha [git $c rev-parse --short=10 HEAD]
        event LANDED $repo "$sha [join $landed { }] [join $issues { }]"
        # The row of each branch in the ledger (tools/dev/ledger.tcl). It
        # never stops the pass.
        foreach name $landed {
            catch {dev::ledger::record $wt $repo $name $base $sha}
        }
        # The branches that the land finished go: each land/NAME, and each
        # other branch whose commits are all on main now.
        set gone [dropFinished $c $base $tips]
        foreach {name tip} $gone { event DELETED $repo "$name $tip" }
        foreach name $landed {
            if {![catch {exec git -C $wt ls-remote -q --exit-code origin refs/heads/check/$name}]} {
                git $c push -q origin :refs/heads/check/$name
            }
        }
        if {[llength $issues] && ![catch {slug $repo} slug]} {
            foreach n $issues {
                set text "Landed on main in $sha; ships in [nextOf $repo]."
                set pics [shots $c $base HEAD $n $slug [git $c rev-parse HEAD]]
                if {$pics ne ""} { append text "\n\n$pics" }
                if {[llength $gone]} {
                    append text "\n\nDeleted with the land, each with its last commit: [join [lmap {name tip} $gone {string cat $name " " [string range $tip 0 9]}] {, }]."
                }
                catch {exec gh issue comment $n -R $slug -b $text 2>@1}
            }
        }
        # After the push, so that the comments do not hold up the stack.
        logSkips $c $repo $skipped
        return $landed
    } finally {
        catch {exec git -C $src worktree remove --force $wt 2>@1}
        file delete -force $lock
    }
}

# The kinds of branches that a land can finish. Never main, board,
# agent/, firefly/, archive/, or a tag; never a branch of keepBranches.
namespace eval dev::lander {
    variable dropKinds {fix feature speed docs tool park land wip}
    variable keepBranches {feature/ztk}
}

# The branches of origin that the land from BASE to HEAD finished, as a
# list NAME TIP ...: each commit of the branch is on main now (the same
# change counts, as git cherry says), and one of them was not on main at
# BASE. An error of git keeps the branch.
proc dev::lander::finished {c base} {
    variable dropKinds
    variable keepBranches
    set out {}
    foreach line [split [git $c for-each-ref "--format=%(refname:short)\t%(objectname)" refs/remotes/origin] \n] {
        lassign [split $line \t] ref tip
        if {![string match origin/*/* $ref]} continue
        set name [string range $ref [string length origin/] end]
        if {$name in $keepBranches || [lindex [split $name /] 0] ni $dropKinds} continue
        if {[catch {gitOrFail $c cherry HEAD $tip} now] || [catch {gitOrFail $c cherry $base $tip} before]} continue
        if {[regexp -line {^\+} $now] || ![regexp -line {^\+} $before]} continue
        lappend out $name $tip
    }
    return $out
}

# Deletes the branch NAME of origin only while it is still at TIP, so that
# a push in between wins. Gives 1 when it is deleted.
proc dev::lander::dropBranch {dir name tip} {
    expr {![catch {exec git -C $dir push -q --force-with-lease=refs/heads/$name:$tip origin :refs/heads/$name 2>@1}]}
}

# Deletes each land/NAME of TIPS (NAME -> its tip at the land) and each
# branch that the land finished. Gives the deleted ones: NAME TIP ...
proc dev::lander::dropFinished {c base tips} {
    set dir [dict get $c dir]
    set gone {}
    dict for {name tip} $tips {
        if {[dropBranch $dir $name $tip]} { lappend gone $name $tip }
    }
    if {[catch {gitOrFail $c fetch -q --prune origin}] || [catch {finished $c $base} more]} { return $gone }
    foreach {name tip} $more {
        if {[dict exists $tips $name]} continue
        if {[dropBranch $dir $name $tip]} { lappend gone $name $tip }
    }
    return $gone
}

# Logs each skip once for each branch and tip, not at each pass.
proc dev::lander::logSkips {c repo skipped} {
    set seen [workFile skipped-$repo]
    set known [expr {[file exists $seen] ? [split [dev::read $seen] \n] : {}}]
    foreach s $skipped {
        lassign $s name why
        set key "$name@[git $c rev-parse --short origin/$name] $why"
        # The full hash: git can make the short one longer.
        set at "$name@[git $c rev-parse origin/$name]"
        if {$key in $known} continue
        dev::write $seen $key\n a
        event SKIP $repo "$name ($why)"
        set text [publicWhy $why]
        if {$text eq "" || "said $at" in $known} continue
        dev::write $seen "said $at\n" a
        lappend known "said $at"
        catch {saySkip $c $repo $name $text}
    }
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
        "git cherry failed" ""
        "no check of this tip yet" ""
        "the rebase failed" ""
        "zig fmt did not run" ""
        "docs run failed on *" *
        "docs run *" ""
        "push of check/*" ""
        conflict "a conflict with main or with a branch before it in the queue"
        "zig fmt" "a file fails `zig fmt --check`"
        "the author of *" "the author of a commit is not the owner"
        "the committer of *" "the committer of a commit is not the owner"
        "fails tools/check-repo.tcl:*" "the check tools/check-repo.tcl fails"
        "the checks do not load:*" "the checks of tools/dev/checks do not load"
        "no test" *
        "no docs or changes/ entry" *
        "no entry in docs/reference/ for *" *
        "no copyright line before the SPDX line: *" *
        "* is not in docs/site/fm/pages.fm" *
        "adds a symbolic link" *
        "adds a cache or zig-out" *
        "adds a local path *" "a line has the path of a home folder"
        "docs.yml of the branch deploys from a branch" *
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
