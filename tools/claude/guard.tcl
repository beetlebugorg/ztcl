# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The hooks of Claude Code for this repo: the rules of AGENTS.md and of the
# owner that a session must follow without fail.
#
# Use: tools/claude/guard EVENT < HOOK-JSON
#   EVENT is pre-bash (PreToolUse of Bash) or start (SessionStart).
#
# The hook gives its input as JSON on stdin. A small reader below turns it
# into a dict, so the script runs in ztcl and in each tclsh 8.6 or later.
# pre-bash looks at the command of the Bash call. For a command that
# breaks a rule, it prints a JSON answer with permissionDecision "deny"
# and the reason, and Claude Code does not run the command. Each other
# command goes on with no output. The rules:
#
#   - A commit, a PR, or an issue has no attribution text: no
#     Co-Authored-By, no Claude-Session, no "Generated with".
#   - No push to main or master, and no force push without
#     --force-with-lease.
#   - `gh pr merge` only by rebase, and only for a PR whose head commit
#     has a gate stamp: `./dev check run` (all, an area, or -changed)
#     passed on that commit (tools/dev/check.tcl, dev::check::stamp).
#   - No issue or PR in a repo outside beetlebugorg.
#   - On Linux, `zig build` runs under the memory cap of systemd-run.
#
# start prints the short form of the work rules, which Claude Code adds
# to the context of the session.

proc jsonParse {text} {
    set ::J $text
    set ::P 0
    jsonValue
}
proc jsonWs {} {
    while {$::P < [string length $::J] && [string is space [string index $::J $::P]]} {incr ::P}
}
proc jsonValue {} {
    jsonWs
    set c [string index $::J $::P]
    switch -- $c {
        "\{" {
            incr ::P
            set d [dict create]
            jsonWs
            if {[string index $::J $::P] eq "\}"} {incr ::P; return $d}
            while 1 {
                jsonWs
                set k [jsonValue]
                jsonWs
                incr ::P ;# :
                dict set d $k [jsonValue]
                jsonWs
                set c [string index $::J $::P]
                incr ::P
                if {$c eq "\}"} {return $d}
            }
        }
        "\[" {
            incr ::P
            set l {}
            jsonWs
            if {[string index $::J $::P] eq "\]"} {incr ::P; return $l}
            while 1 {
                lappend l [jsonValue]
                jsonWs
                set c [string index $::J $::P]
                incr ::P
                if {$c eq "\]"} {return $l}
            }
        }
        "\"" {
            incr ::P
            set out ""
            while {$::P < [string length $::J]} {
                set c [string index $::J $::P]
                incr ::P
                if {$c eq "\""} {return $out}
                if {$c ne "\\"} {append out $c; continue}
                set e [string index $::J $::P]
                incr ::P
                switch -- $e {
                    n {append out \n} t {append out \t} r {append out \r}
                    b {append out \b} f {append out \f}
                    u {
                        scan [string range $::J $::P [expr {$::P + 3}]] %x code
                        append out [format %c $code]
                        incr ::P 4
                    }
                    default {append out $e}
                }
            }
            return $out
        }
        default {
            regexp -start $::P {\A[-+0-9.eEa-z]+} [string range $::J $::P end] tok
            incr ::P [string length $tok]
            return $tok
        }
    }
}

proc jsonStr {s} {
    return "\"[string map [list \\ \\\\ \" \\\" \n \\n \r \\r \t \\t] $s]\""
}

proc deny {why} {
    puts "\{\"hookSpecificOutput\": \{\"hookEventName\": \"PreToolUse\", \"permissionDecision\": \"deny\", \"permissionDecisionReason\": [jsonStr "guard: $why"]\}\}"
    exit 0
}

proc preBash {in} {
    if {![dict exists $in tool_input command]} return
    set cmd [dict get $in tool_input command]
    set cwd [expr {[dict exists $in cwd] ? [dict get $in cwd] : [pwd]}]

    # No attribution text in a commit, a PR, an issue, or a comment.
    if {[regexp {git\s+(\S+\s+)*commit|gh\s+(pr|issue)\s+(create|edit|comment)|gh\s+api} $cmd]} {
        foreach bad {Co-Authored-By Claude-Session "Generated with \[Claude Code\]" "claude.ai/code/session"} {
            if {[string first $bad $cmd] >= 0} {
                deny "no attribution text (\"$bad\") in commits, PRs, or issues (AGENTS.md: Commits and merges). Remove it and run again."
            }
        }
    }
    # No issue or PR outside beetlebugorg.
    if {[regexp {gh\s+(issue|pr)\s+(create|comment)\y} $cmd] &&
            [regexp {(?:-R|--repo)[= ]+([^/\s]+)/} $cmd - owner] && $owner ne "beetlebugorg"} {
        deny "no issue, PR, or comment in a repo outside beetlebugorg (owner rule: no upstream reports)."
    }
    # No push to main or master; force push only with a lease.
    if {[regexp {git\s+(\S+\s+)*push\y(.*)} $cmd - - args]} {
        if {[regexp {(^|\s)(--force|-f)(\s|$)} $args]} {
            deny "force push only with --force-with-lease, and never to main."
        }
        if {[regexp {(^|\s|:|\+)(main|master)(\s|$)} $args] && ![regexp {\s--tags?\y|refs/tags/} $args]} {
            deny "no push to main. Push a branch, open a PR, and merge it by rebase after the gate."
        }
    }
    # gh pr merge: by rebase, and only after the gate on the head commit.
    if {[regexp {gh\s+pr\s+merge\y(.*)} $cmd - args]} {
        if {![regexp {(^|\s)(--rebase|-r)(\s|$)} $args]} {
            deny "merge by rebase only: gh pr merge N --rebase."
        }
        set words [regexp -all -inline {\S+} $args]
        set pr ""
        set repo ""
        for {set i 0} {$i < [llength $words]} {incr i} {
            set w [lindex $words $i]
            if {$w in {-R --repo}} {set repo [lindex $words [incr i]]; continue}
            if {[string match --repo=* $w]} {set repo [string range $w 7 end]; continue}
            if {![string match -* $w] && $pr eq ""} {set pr $w}
        }
        set q [list gh pr view {*}[expr {$pr ne "" ? [list $pr] : {}}] {*}[expr {$repo ne "" ? [list -R $repo] : {}}] --json headRefOid -q .headRefOid]
        if {[catch {exec {*}$q 2>@1} sha] || ![regexp {^[0-9a-f]{40}$} $sha]} {
            deny "cannot read the head commit of the PR ($sha). Check the PR number and the repo."
        }
        set dirs {}
        if {![catch {exec git -C $cwd rev-parse --git-common-dir} gd]} {
            lappend dirs [file join [file normalize [file join $cwd $gd]] ztcl-gate]
        }
        foreach d $dirs {
            if {[file exists [file join $d $sha]]} return
        }
        deny "no gate stamp for the head commit [string range $sha 0 11] of the PR. Rebase the branch on origin/main, run `./dev check run -changed origin/main` (it must pass on a clean tree, in a checkout of this repo), push, then merge."
    }
    # On Linux, zig build runs under the memory cap.
    if {$::tcl_platform(os) eq "Linux" && [regexp {(^|[;&|(]\s*)zig\s+build\y} $cmd]
            && ![regexp {systemd-run} $cmd] && [auto_execok systemd-run] ne ""} {
        deny "run zig build under the memory cap: systemd-run --user --scope -q -p MemoryMax=12G -p MemorySwapMax=0 -- zig build ..."
    }
}

proc start {in} {
    puts {Work rules (tools/claude/guard.tcl enforces some of them):
- Pipeline: one worktree for each fix. Start its build and test in the background, then begin the next fix at once. When a fix passes: rebase, ./dev check run -changed origin/main, PR, merge --rebase, remove the worktree.
- Delegate the search and the summary of long output to the agent "scout" (Haiku). Delegate the first code of a well-specified fix to "drafter" (Sonnet). Review the result yourself.
- Each new source file starts with "Copyright (c) 2026 Jeremy Collins" and the SPDX line.
- No attribution lines. Merge by rebase only, after the gate stamp.}
}

set in [jsonParse [read stdin]]
switch -- [lindex $argv 0] {
    pre-bash {preBash $in}
    start {start $in}
}
exit 0
