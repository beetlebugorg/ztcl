# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The signatures of the commits of a branch. Each commit must be signed by
# its author: an agent with its own key, or the owner with the key of the
# owner. For now the check is soft: the lander looks at each commit as it
# was pushed, before its rebase, and a commit with no good signature of
# its author gives one warning line for the branch. The branch lands all
# the same.
#
# The setting `signers` is the full fingerprint of the key of the owner
# (default "": no check). The settings of the host come from main, and a
# branch cannot change them. The keys of the agents are subkeys of that
# key, in three files: agents.asc, the list agents.tsv, and
# agents.tsv.sig, the signature of the list by the key of the owner. The
# setting `signerKeys` is a folder of the host with them; with "", they
# are in tools/dev/lander/keys/ on main. The lander never reads them from
# a branch, and accepts the list only with that signature.

# The status lines of gpg as a dict: fpr, the subkey that signed; primary,
# its key; made, the time in seconds; state good, ended, or revoked. An
# error gives the reason when there is not one valid signature.
proc dev::lander::signedBy {status} {
    set lines [split $status \n]
    if {[llength [lsearch -all -glob $lines {\[GNUPG:\] NEWSIG*}]] > 1} { error "it has more than one signature" }
    set valid [lsearch -all -inline -glob $lines {\[GNUPG:\] VALIDSIG *}]
    if {![llength $valid]} {
        foreach {kind why} {
            BADSIG "the signature does not fit the commit"
            NO_PUBKEY "it is signed by a key of no agent"
            ERRSIG "the signature is broken"
        } {
            if {[lsearch -glob $lines "\\\[GNUPG:\\\] $kind *"] >= 0} { error $why }
        }
        error "it has no signature"
    }
    if {[llength $valid] > 1} { error "it has more than one signature" }
    set w [regexp -all -inline {\S+} [lindex $valid 0]]
    if {[lsearch -glob $lines {\[GNUPG:\] REVKEYSIG *}] >= 0} {
        set state revoked
    } elseif {[lsearch -glob $lines {\[GNUPG:\] EXPKEYSIG *}] >= 0} {
        set state ended
    } elseif {[lsearch -glob $lines {\[GNUPG:\] GOODSIG *}] >= 0} {
        set state good
    } else {
        error "gpg does not call it good"
    }
    dict create fpr [lindex $w 2] made [lindex $w 4] primary [lindex $w end] state $state
}

namespace eval dev::lander { variable msysGpg "" }

# PATH in the form that gpg reads. The gpg of Git for Windows reads
# C:/x as the relative name C:/x in the current folder, and /c/x as
# the folder C:/x. It says so in the line "Home: /c/..." of --version.
proc dev::lander::gpgPath {path} {
    variable msysGpg
    if {$::tcl_platform(platform) ne "windows"} { return $path }
    if {$msysGpg eq ""} { set msysGpg [expr {![catch {exec gpg --version} v] && [regexp -line {^Home: /} $v]}] }
    if {$msysGpg && [regexp {^([A-Za-z]):[/\\](.*)$} $path -> d rest]} { return /[string tolower $d]/[string map {\\ /} $rest] }
    return $path
}

# Runs gpg with the folder HOME. Gives its status lines and messages: a
# bad signature makes gpg fail, and the caller reads the lines.
proc dev::lander::gpgIn {home args} {
    catch {exec gpg --homedir [gpgPath $home] --batch --no-tty --status-fd 1 {*}$args 2>@1} out
    return $out
}

# The keys for a pass: a dict home (a folder of gpg with only the
# keys of agents.asc), top, and rows (fingerprint -> {name from until
# state}). An error gives the reason when the files of main are not good.
proc dev::lander::signatureKeys {c top} {
    # A folder of the worktree in .git, out of the tree.
    if {[catch {gitOrFail $c rev-parse --git-path lander-keys} dir]} { error "no folder for the keys" }
    set dir [file normalize [file join [dict get $c dir] $dir]]
    file delete -force $dir
    file mkdir $dir/home
    foreach f {agents.asc agents.tsv agents.tsv.sig} {
        # The bytes as they are: the signature is of the bytes.
        set from [setting signerKeys]
        if {$from ne ""} {
            if {[catch {file copy -force [file join $from $f] $dir/$f}]} { error "the folder of the keys has no file $f" }
        } elseif {[catch {exec git -C [dict get $c dir] cat-file blob origin/main:tools/dev/lander/keys/$f > $dir/$f 2>@1}]} {
            error "main has no file tools/dev/lander/keys/$f"
        }
    }
    gpgIn $dir/home --import [gpgPath $dir/agents.asc]
    if {[catch {signedBy [gpgIn $dir/home --verify [gpgPath $dir/agents.tsv.sig] [gpgPath $dir/agents.tsv]]} sig]} {
        error "the list of keys is not signed: $sig"
    }
    if {[dict get $sig fpr] ne $top || [dict get $sig primary] ne $top} {
        error "the list of keys is signed by [dict get $sig fpr], and only $top may sign it"
    }
    set rows [dict create]
    set fh [open $dir/agents.tsv]
    foreach line [split [read $fh] \n] {
        if {$line eq "" || [string index $line 0] eq "#"} continue
        lassign [split $line \t] name team fpr from until state
        dict set rows $fpr [list $name $from $until $state]
    }
    close $fh
    dict create home $dir/home top $top rows $rows
}

# What is wrong with the signature of commit SHA, or "". KEYS comes from
# signatureKeys.
proc dev::lander::signatureOf {c keys sha} {
    global env
    set home [dict get $keys home]
    set had [info exists env(GNUPGHOME)]
    if {$had} { set old $env(GNUPGHOME) }
    set env(GNUPGHOME) [gpgPath $home]
    try {
        catch {exec git -C [dict get $c dir] -c gpg.format=openpgp -c gpg.program=gpg -c gpg.openpgp.program=gpg verify-commit --raw $sha 2>@1} status
    } finally {
        if {$had} { set env(GNUPGHOME) $old } else { unset env(GNUPGHOME) }
    }
    if {[catch {signedBy $status} sig]} { return $sig }
    set top [dict get $keys top]
    set author [git $c log -1 "--format=%an <%ae>" $sha]
    set agent [agentOf $author]
    if {[dict get $sig primary] ne $top} { return "it is signed by a key of no agent ([dict get $sig fpr])" }
    set made [clock format [dict get $sig made] -format %Y-%m-%d -timezone :UTC]
    if {[dict get $sig fpr] eq $top} {
        # The key of the owner itself.
        if {$agent ne ""} { return "it is signed by the owner, and its author is $agent" }
        return ""
    }
    if {![dict exists [dict get $keys rows] [dict get $sig fpr]]} { return "it is signed by a key of no agent ([dict get $sig fpr])" }
    lassign [dict get [dict get $keys rows] [dict get $sig fpr]] name from until state
    set who [string totitle $name]
    if {[dict get $sig state] eq "revoked" || $state ne "active"} { return "it is signed by $who with a key that is revoked" }
    # Dates of ISO 8601 compare as text.
    if {[string compare $made $from] < 0 || ($until ne "" && [string compare $made $until] > 0)} {
        return "it is signed by $who on $made, and the key is for $from to $until"
    }
    if {$agent eq ""} { return "it is signed by $who, and its author is $author" }
    if {[string tolower $agent] ne $name} { return "it is signed by $who, and its author is $agent" }
    return ""
}

# The warning for the commits of the branch tip TIP that are not on main,
# as pushed: one line, or "" when each one is signed by its author. KEYS
# is the dict of signatureKeys, or {error WHY}.
proc dev::lander::signatureWarning {c keys tip} {
    if {[dict exists $keys error]} { return "signatures not checked: [dict get $keys error]" }
    set bad {}
    foreach sha [split [git $c rev-list --reverse origin/main..$tip] \n] {
        if {$sha eq ""} continue
        set why [signatureOf $c $keys $sha]
        if {$why ne ""} { lappend bad "[string range $sha 0 9]: $why" }
    }
    if {![llength $bad]} { return "" }
    set more [expr {[llength $bad] - 5}]
    set line "signature warning, the land goes on: [join [lrange $bad 0 4] {; }]"
    if {$more > 0} { append line "; and $more more" }
    return $line
}
