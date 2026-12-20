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
#   - No push to main or master, except in a repo of the list nolander
#     (no lander there), and no force push without
#     --force-with-lease.
#   - No pull requests: no `gh pr create` and no `gh pr merge`. The only
#     way to main is `./dev land REF`, or a push of a branch land/NAME
#     that the lander of the host lands.
#   - No issue or PR in a repo outside beetlebugorg.
#
# start prints the short form of the work rules, which Claude Code adds
# to the context of the session.

# The repos of beetlebugorg with no lander: a push to main is the only way
# to main there.
set nolander {tile57 lamplighter}

# The name of the repo that a push of `cmd` goes to: the folder of
# `git -C DIR`, else of the last `cd DIR` before the push, else `cwd`; then
# the URL of the remote origin of that folder. An empty name when the
# folder or its remote is not known.
proc pushRepo {cmd cwd} {
    set dir $cwd
    set head [string range $cmd 0 [string first push $cmd]]
    foreach {- d} [regexp -all -inline {(?:^|[;&|]\s*)cd\s+(\S+)} $head] {set dir $d}
    if {[regexp {git\s+-C\s+(\S+)} $head - d]} {set dir $d}
    set dir [string trim $dir {"'}]
    if {[string index $dir 0] eq "~" && [info exists ::env(HOME)]} {set dir $::env(HOME)[string range $dir 1 end]}
    if {[file pathtype $dir] ne "absolute"} {set dir [file join $cwd $dir]}
    if {[catch {exec git -C $dir remote get-url origin} url]} {return ""}
    if {![regexp {beetlebugorg/([^/\s]+?)(?:\.git)?/?$} $url - name]} {return ""}
    return $name
}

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
            # A number, true, false, or null. The range starts at P, so
            # the match starts at 0 of it.
            if {![regexp {\A[-+0-9.eEa-z]+} [string range $::J $::P end] tok]} {
                error "guard: bad JSON at $::P"
            }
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
    # A repo of the list nolander has no lander: a push to main is allowed
    # there (the owner approved it on 2026-12-19).
    # No push to main or master by hand: only the lander pushes main, from
    # its own process, after its checks. Force push only with a lease. The words
    # after the match come from `string range`: a capture of a long tail
    # took minutes in a ztcl build.
    if {[regexp -indices {git\s+(?:\S+\s+)*push\y} $cmd at]} {
        set args [string range $cmd [expr {[lindex $at 1] + 1}] end]
        if {[regexp {(^|\s)(--force|-f)(\s|$)} $args]} {
            deny "force push only with --force-with-lease, and never to main."
        }
        if {[regexp {(^|\s|:|\+)(main|master)(\s|$)} $args] && ![regexp {\s--tags?\y|refs/tags/} $args]
                && [pushRepo $cmd $cwd] ni $::nolander} {
            deny "no push to main by hand. Push land/NAME, or run the lander (./dev land REF): it tests and fast-forwards main."
        }
    }
    # No pull requests: ./dev land REF checks a branch on main and pushes
    # it, and a branch land/NAME goes to the lander of the host.
    if {[regexp {(^|[;&|(]|\n)\s*gh\s+pr\s+(merge|create)\y} $cmd]} {
        deny "no pull requests (AGENTS.md): run ./dev land BRANCH, or push the branch as land/NAME for the lander."
    }
}

proc start {in} {
    puts {Work rules (tools/claude/guard.tcl enforces some of them):
- Start each issue with ./dev start N: continue parked work (park/N-*), never redo it.
- No PRs. One worktree for each fix; build and test in the background, then begin the next fix. When a fix passes, push land/NAME with Closes #N; the lander tests it and fast-forwards main. Park unfinished work as park/N-NAME with a note on the issue.
- Delegate the search and the summary of long output to the agent "scout" (Haiku). Delegate the first code of a well-specified fix to "drafter" (Sonnet). Review the result yourself.
- Each new source file starts with "Copyright (c) 2026 Jeremy Collins" and the SPDX line.
- No attribution lines. Do not start or wait for CI.}
}

set in [jsonParse [read stdin]]
switch -- [lindex $argv 0] {
    pre-bash {preBash $in}
    start {start $in}
}
exit 0
