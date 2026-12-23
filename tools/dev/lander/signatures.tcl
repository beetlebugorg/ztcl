# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The signatures of the commits of a branch. Each commit must be signed by
# its author, an agent with its own key. For now the check is soft: the
# lander looks at each commit as it was pushed, before its rebase, and a
# commit that fails gives one warning line for the branch. The branch
# lands all the same.
#
# The setting `signatures` is "soft" to check (default "": no check). The
# check asks GitHub about each commit: GitHub must call its signature
# verified, its author must be the GitHub App of an agent (the prefix of
# the setting `agents`, such as beetlebug-NAME[bot]), and its committer
# must be the account in the setting `committer`, the owner. The keys of
# the agents are keys of the account of the owner, so GitHub checks them
# with no list of ours. GitHub calls a signature verified when the key is
# a key of the account of the committer, and the author is free text: so
# a person with an account and a key of their own could write the name of
# an agent as the author, and only the committer shows it.
#
# What this check does not see: a commit of one agent signed with the key
# of another agent. GitHub says only that a key of the account signed.
# That part comes with the hard check, which reads the list of the keys
# of the agents.

# What is wrong with commit SHA of the repository SLUG on GitHub, or "".
# The answer of gh is data: only its four fields are read.
proc dev::lander::signatureOf {slug sha} {
    set q {[.commit.verification.verified, (.commit.verification.reason // ""), (.author.login // ""), (.committer.login // "")] | @tsv}
    if {[catch {exec gh api repos/$slug/commits/$sha --jq $q 2>@1} out]} {
        error "GitHub did not answer for [string range $sha 0 9]"
    }
    lassign [split [string trim $out] \t] verified reason login committer
    set why {}
    if {$verified ne "true"} {
        lappend why "GitHub does not call its signature verified ([string range $reason 0 40])"
    }
    set prefix [setting agents]
    if {$login eq ""} {
        lappend why "its author has no account on GitHub"
    } elseif {$prefix eq "" || [string first $prefix $login] != 0 || ![regexp {^[a-z0-9-]+\[bot\]$} $login]} {
        lappend why "its author is [string range $login 0 40], who is no app of an agent"
    }
    set owner [setting committer]
    if {$owner ne "" && $committer ne $owner} {
        lappend why "its committer is [expr {$committer eq "" ? "no account on GitHub" : [string range $committer 0 40]}], and only $owner commits for the agents"
    }
    join $why ", and "
}

# The warning for the commits of TIP that are not on main, as pushed: one
# line, or "" when each one passes.
proc dev::lander::signatureWarning {c repo tip} {
    if {[catch {slug $repo} slug]} { return "signatures not checked: the repository is not on GitHub" }
    set bad {}
    foreach sha [split [git $c rev-list --reverse origin/main..$tip] \n] {
        if {$sha eq ""} continue
        if {[catch {signatureOf $slug $sha} why]} { return "signatures not checked: $why" }
        if {$why ne ""} { lappend bad "[string range $sha 0 9]: $why" }
    }
    if {![llength $bad]} { return "" }
    set more [expr {[llength $bad] - 5}]
    set line "signature warning, the land goes on: [join [lrange $bad 0 4] {; }]"
    if {$more > 0} { append line "; and $more more" }
    return $line
}
