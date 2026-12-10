# The module ztcl::code::claude: a harness that runs Claude Code in an
# isolated thread and shows what it does.
#
# The harness has two parts:
#
# - The thread. It has the capability `exec` and no `thread`, so it
#   cannot send a script to its creator. It starts `claude` on a
#   `ztcl::pty` and keeps the new output bytes. It reads the transcript
#   of the session (`~/.claude/projects/*/SESSION.jsonl`) and turns each
#   new line into small event dicts. `H::take` gives the bytes, the
#   events, and the status since the last call, and waits up to 30 ms
#   when it has nothing.
# - The UI. It calls `take` with `thread::send -async`, so the results
#   come back as data. It keeps the state of the terminal in a
#   `ztcl::vt` and draws it. `tui` draws Claude Code on the left and a
#   panel of the events on the right. ztk gives the bytes to a
#   `ztk::terminal` widget instead.
#
# The level `process` puts the thread in a child process in the sandbox
# of the system (docs/isolation.md): new namespaces and a cgroup on
# Linux, and on Linux and macOS a write list, so Claude Code and its
# programs change only the project, its state folders, and the
# temporary folder. The level `interp` runs the thread in this process,
# and Claude Code then has the full power of the user.
#
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

package require ztcl::vt

namespace eval ::ztcl::code::claude {
    # The width of the panel, and the smallest width of the window with
    # the panel.
    variable panel_width 40
    variable min_with_panel 100
    # The events that the panel keeps.
    variable max_tools 200
}

# ------------------------------------------------------------ the thread

# The script of the thread. It runs before `thread::wait`, so it only
# defines the procs.
set ::ztcl::code::claude::thread_script {
namespace eval H {
    variable pty ""
    variable out ""
    variable eof 0
    variable drain 0
    variable events {}
    variable tick 0
    variable transcript ""
    variable offset 0
    variable partial ""
    variable seen {}
    variable config ""
    variable projects ""
    variable cwd ""
    variable sid ""
    variable ns ""
    variable started 0
}

# Starts the program on a PTY.
proc H::start {spawn argv env cwd cols rows sid config projects} {
    variable pty
    variable started [clock milliseconds]
    set ::H::sid $sid
    set ::H::transcript [expr {$sid eq "" ? "" : "$projects/$sid.jsonl"}]
    set ::H::config $config
    set ::H::projects $projects
    set ::H::cwd $cwd
    # The PID namespace of the thread, as Claude Code names it in its
    # file of the session.
    if {![catch {file readlink /proc/self/ns/pid} l]} {set ::H::ns $l}
    set pty [ztcl::pty spawn {*}$spawn -size [list $cols $rows] -env $env -- {*}$argv]
    fconfigure $pty -blocking 0 -translation binary
    fileevent $pty readable H::readable
    after 300 H::poll
    return ""
}

proc H::readable {} {
    variable pty
    if {[catch {read $pty} data]} {set data ""}
    append ::H::out $data
    if {[eof $pty]} {
        fileevent $pty readable {}
        set ::H::eof 1
    }
    set ::H::tick 1
}

proc H::input {bytes} {
    variable pty
    if {$pty eq ""} return
    catch {puts -nonewline $pty $bytes; flush $pty}
}

proc H::resize {cols rows} {
    variable pty
    if {$pty ne ""} {catch {ztcl::pty resize $pty $cols $rows}}
}

proc H::status {} {
    variable pty
    if {$pty eq ""} {return starting}
    return [ztcl::pty status $pty]
}

# Gives a dict: `out` (the bytes), `events` (a list of dicts), and
# `status` (`running`, `{exit N}`, or `{signal NAME}`).
proc H::take {} {
    set st [H::status]
    set wait [expr {$st eq "running" || ($st ne "starting" && !$::H::eof && $::H::drain < 20)}]
    if {$::H::out eq "" && [llength $::H::events] == 0 && $wait} {
        set id [after 30 {set ::H::tick 1}]
        vwait ::H::tick
        after cancel $id
    }
    # The program can exit before its last bytes come out of the PTY.
    # Give the status after the end of the output, or after 20 calls
    # (about 600 ms) when a child of the program keeps the PTY open.
    set st [H::status]
    if {$st ni {running starting} && !$::H::eof && [incr ::H::drain] < 20} {
        set st running
    }
    set r [dict create out $::H::out events $::H::events status $st]
    set ::H::out ""
    set ::H::events {}
    return $r
}

proc H::stop {} {
    variable pty
    if {$pty ne ""} {catch {close $pty}}
    set pty ""
}

# The session of the program: Claude Code keeps its id in
# `sessions/PID.json` of its folder of state, and changes it at
# `/clear`, `--continue`, and `--resume`. The PIDs of two PID namespaces
# can be equal, so the file must name the folder and the namespace of
# this thread, and the time of the start must be after the start of
# this program, as the kernel gives the numbers of PIDs and namespaces
# again.
proc H::session {} {
    variable pty
    if {$pty eq "" || [catch {ztcl::pty pid $pty} pid] || $pid <= 0} return
    set f $::H::config/sessions/$pid.json
    if {[catch {open $f r} ch]} return
    set text [read $ch]
    close $ch
    if {[catch {ztcl::json parse -null "" $text} d]} return
    if {![dict exists $d sessionId] || ([dict exists $d cwd] && [dict get $d cwd] ne $::H::cwd)} return
    if {$::H::ns ne "" && [dict exists $d pidDomain] && [string first $::H::ns [dict get $d pidDomain]] < 0} return
    # A file of an earlier program with the same id is older.
    if {[dict exists $d startedAt] && [string is wide -strict [dict get $d startedAt]] && [dict get $d startedAt] < $::H::started - 2000} return
    set sid [dict get $d sessionId]
    if {$sid eq $::H::sid} return
    set ::H::sid $sid
    set ::H::transcript $::H::projects/$sid.jsonl
    set ::H::offset 0
    set ::H::partial ""
    H::event kind session id $sid
}

# Reads the new lines of the transcript every 300 ms.
proc H::poll {} {
    after 300 H::poll
    H::session
    variable transcript
    if {$transcript eq ""} return
    if {[catch {file size $transcript} size] || $size <= $::H::offset} return
    if {[catch {open $transcript rb} f]} return
    seek $f $::H::offset
    set data [read $f]
    close $f
    incr ::H::offset [string length $data]
    set data [encoding convertfrom utf-8 $::H::partial$data]
    set cut [string last \n $data]
    set ::H::partial [encoding convertto utf-8 [string range $data $cut+1 end]]
    foreach line [split [string range $data 0 $cut] \n] {
        if {$line eq ""} continue
        if {[catch {H::parse $line}]} continue
    }
    set ::H::tick 1
}

proc H::event {args} {
    lappend ::H::events $args
}

# A short text of the input of a tool.
proc H::arg {input} {
    foreach k {file_path command pattern path url query description prompt skill} {
        if {[dict exists $input $k]} {
            set v [string map [list \n " "] [dict get $input $k]]
            if {[string length $v] > 120} {set v [string range $v 0 116]...}
            return $v
        }
    }
    return ""
}

# Turns one line of the transcript into events.
proc H::parse {line} {
    set d [ztcl::json parse -null "" $line]
    if {![dict exists $d type]} return
    set type [dict get $d type]
    if {$type ni {user assistant}} return
    if {![dict exists $d message]} return
    set m [dict get $d message]
    set content [expr {[dict exists $m content] ? [dict get $m content] : ""}]
    if {$type eq "user"} {
        if {[dict exists $d isMeta] && [dict get $d isMeta] in {true 1}} return
        # A string is a prompt. A list has the results of the tools.
        if {![H::isList $content]} {
            H::event kind prompt text [string range $content 0 200]
            return
        }
        foreach c $content {
            if {[catch {dict get $c type} ct]} continue
            if {$ct eq "tool_result"} {
                set err [expr {[dict exists $c is_error] && [dict get $c is_error] in {true 1}}]
                H::event kind result id [dict get $c tool_use_id] error $err
            } elseif {$ct eq "text"} {
                H::event kind prompt text [string range [dict get $c text] 0 200]
            }
        }
        return
    }
    foreach c $content {
        if {[catch {dict get $c type} ct]} continue
        switch -- $ct {
            tool_use {
                set name [dict get $c name]
                set input [expr {[dict exists $c input] ? [dict get $c input] : {}}]
                if {$name eq "TodoWrite" && [dict exists $input todos]} {
                    set todos {}
                    foreach t [dict get $input todos] {
                        lappend todos [list [dict get $t status] [dict get $t content]]
                    }
                    H::event kind todos list $todos
                }
                H::event kind tool id [dict get $c id] name $name arg [H::arg $input]
            }
            text {
                set t [string trim [dict get $c text]]
                if {$t ne ""} {H::event kind text text [string range $t 0 200]}
            }
            thinking {H::event kind thinking}
        }
    }
    # One reply of the model can be several lines with the same id and
    # the same usage.
    if {[dict exists $m usage] && [dict exists $m id]} {
        set id [dict get $m id]
        if {[dict exists $::H::seen $id]} return
        dict set ::H::seen $id 1
        set u [dict get $m usage]
        set get {apply {{u k} {expr {[dict exists $u $k] && [string is integer -strict [dict get $u $k]] ? [dict get $u $k] : 0}}}}
        H::event kind usage model [expr {[dict exists $m model] ? [dict get $m model] : ""}] \
            in [{*}$get $u input_tokens] out [{*}$get $u output_tokens] \
            cache_read [{*}$get $u cache_read_input_tokens] cache_write [{*}$get $u cache_creation_input_tokens]
    }
}

proc H::isList {v} {
    if {[catch {llength $v} n] || $n == 0} {return 0}
    return [expr {![catch {dict get [lindex $v 0] type}]}]
}
}

# ------------------------------------------------------------ the kit

# The text that the harness adds to the system prompt of Claude Code.
set ::ztcl::code::claude::prompt {You run inside `ztcl code claude`, a harness of ztcl. A panel beside you shows each tool call to the person. On Linux and macOS you can change only the project, the state of Claude Code, the caches, and the temporary folders: a write to another path gets "Permission denied", so do not try to get past it, and ask the person instead. The skills ztcl-dev and ztcl-apps have the rules for work on ztcl and ztk and for apps in them. The MCP server `ztcl` runs Tcl scripts with probes and explains errors.}

# The skills of the plugin of the harness: a dict of name and text.
set ::ztcl::code::claude::skills {
ztcl-dev {---
name: ztcl-dev
description: Build, test, and change ztcl (a sandboxed Tcl interpreter in Zig) or ztk (Tk 8.6 in Zig on ztcl). Use when the work is in the source tree of ztcl or ztk.
---

# Work on ztcl and ztk

1. Read AGENTS.md and WRITING.md of the repository first, and follow them. They have the commands, the rules, and the style of each comment and commit.
2. Use Zig 0.17.0. Run each build and test under a memory cap:
   `systemd-run --user --scope -q -p MemoryMax=4G -p MemorySwapMax=0 -- zig build test`
3. Use `ztcl code` for search, outlines, edits, and long runs, because its output is short:
   - `ztcl code 'grep NAME src -glob *.zig'`, `ztcl code 'def NAME'`, `ztcl code 'outline FILE'`, `ztcl code 'show FILE NAME'`
   - `ztcl code replace FILE OLD NEW`, `ztcl code 'edit FILE {OLD NEW ...}'`
   - `ztcl code 'run -ask "Which tests failed?" {zig build test}'` for a long output
4. Before you add or move a file of `src/`, read docs/dev/architecture.md, and run `zig run tools/build/modmap.zig` to check the layers.
5. In ztcl, a change to the interpreter must keep the pass count of the suite: `./dev suite run`.
6. A new command or subcommand goes in with its entry in `docs/reference/` and its page.
7. Each capability that reaches the host (files, sockets, `exec`, the clock) stays off by default. Do not turn one on in a default path.
}
ztcl-apps {---
name: ztcl-apps
description: Write and run a program in Tcl on ztcl, or a GUI app on ztk. Use when the task is a script, a tool, a TUI, or a desktop or web app in Tcl with ztcl or ztk.
---

# Apps on ztcl and ztk

- ztcl runs Tcl 8.6 and 9.1 scripts: `ztcl script.tcl`. A script has no host access until you turn on a capability: `ztcl --allow file,channels script.tcl`. Turn on only the capabilities that the app needs, and ask the person before you add `exec` or `socket`.
- The modules are in `package require ztcl::NAME`: json, text, vt, pty, code, agent, and more. The docs are at https://beetlebug.org/ztcl/ and the page list for agents is https://beetlebug.org/ztcl/llms.txt.
- Check a script with the MCP server `ztcl`: `ztcl_run` gives the status, the error with the locals, and the probes; `ztcl_explain` explains an error.
- ztk runs Tk 8.6 scripts: `ztk app.tcl`. Check a window with no display: `ztk --headless --exit-after-frames 2 --screenshot shot.png app.tcl`, then look at `shot.png`. Drive it with `ztk::tree` and `ztk::inject` in a check script that ends with `exit`. The docs are at https://beetlebug.org/ztk/ and https://beetlebug.org/ztk/llms.txt; the commands and options are in https://beetlebug.org/ztk/api.json.
- `ztk bundle -o App main.tcl` makes one program file of an app.
- Keep an app as one short script, with the state in variables that a check can read.
}
}

# Writes the plugin of the harness into the folder ROOT, and gives the
# words for Claude Code: the plugin with the skills, the MCP servers,
# and the text of the prompt. GROOT is the path of ROOT as Claude Code
# sees it, and EXE is the path of the `ztcl` program for the MCP server.
proc ::ztcl::code::claude::Kit {exe mcp skills {root ""} {groot ""} {servers {}}} {
    variable prompt
    set words {}
    if {$root eq ""} {set root [file join $::env(HOME) .cache ztcl claude-plugin]}
    if {$groot eq ""} {set groot $root}
    file mkdir $root
    if {$skills} {
        file mkdir [file join $root .claude-plugin]
        Put [file join $root .claude-plugin plugin.json] \
            {{"name": "ztcl", "version": "0.1.0", "description": "The skills of ztcl code claude: work on ztcl and ztk, and apps with them."}}
        foreach {name text} $::ztcl::code::claude::skills {
            file mkdir [file join $root skills $name]
            Put [file join $root skills $name SKILL.md] [string trimleft $text]
        }
        lappend words --plugin-dir $groot
    }
    if {[llength $servers]} {
        # The servers of -mcp-server are of this session, so their file is
        # too: only for the user (0600), and `stop` removes it.
        set items {}
        if {$mcp && $exe ne ""} {lappend items "\"ztcl\": {\"command\": [Quote $exe], \"args\": \[\"debug\", \"--mcp\"\]}"}
        foreach {name command sargs} $servers {
            lappend items "[Quote $name]: {\"command\": [Quote $command], \"args\": \[[join [lmap w $sargs {Quote $w}] {, }]\]}"
        }
        # The file of a session that ended with no `stop` (a crash or a
        # kill) goes after a day.
        foreach old [glob -nocomplain -directory $root mcp-*.json] {
            catch {if {[file mtime $old] < [clock seconds] - 86400} {file delete $old}}
        }
        set f [file join $root mcp-[Uuid].json]
        set ch [open $f {WRONLY CREAT EXCL} 0o600]
        fconfigure $ch -encoding utf-8
        puts -nonewline $ch "{\"mcpServers\": {[join $items {, }]}}"
        close $ch
        variable mcp_file $f
        lappend words --mcp-config $f
    } elseif {$mcp && $exe ne ""} {
        set json "{\"mcpServers\": {\"ztcl\": {\"command\": [Quote $exe], \"args\": \[\"debug\", \"--mcp\"\]}}}"
        Put [file join $root mcp.json] $json
        lappend words --mcp-config $groot/mcp.json
    }
    if {$skills} {lappend words --append-system-prompt $prompt}
    return $words
}

proc ::ztcl::code::claude::Put {path text} {
    set ch [open $path w]
    fconfigure $ch -encoding utf-8
    puts -nonewline $ch $text
    close $ch
}

# A JSON string.
proc ::ztcl::code::claude::Quote {s} {
    return "\"[string map {\\ \\\\ \" \\\" \n \\n \t \\t} $s]\""
}

# ------------------------------------------------------------ the session

# A random UUID of version 4, from /dev/urandom.
proc ::ztcl::code::claude::Uuid {} {
    set f [open /dev/urandom rb]
    set b [read $f 16]
    close $f
    binary scan $b c* bytes
    set bytes [lmap x $bytes {expr {$x & 0xff}}]
    lset bytes 6 [expr {([lindex $bytes 6] & 0x0f) | 0x40}]
    lset bytes 8 [expr {([lindex $bytes 8] & 0x3f) | 0x80}]
    set h [join [lmap x $bytes {format %02x $x}] ""]
    return [string range $h 0 7]-[string range $h 8 11]-[string range $h 12 15]-[string range $h 16 19]-[string range $h 20 end]
}

# The full path of a program on PATH.
proc ::ztcl::code::claude::Which {prog} {
    if {[string first / $prog] >= 0} {return [file normalize $prog]}
    foreach d [split [expr {[info exists ::env(PATH)] ? $::env(PATH) : "/usr/bin:/bin"}] :] {
        set p [file join $d $prog]
        if {$d ne "" && [file isfile $p] && [file executable $p]} {return $p}
    }
    error "can not find \"$prog\" on PATH"
}

# The folder of the project: the top of the git work tree, or the
# current folder.
proc ::ztcl::code::claude::Project {} {
    set here [pwd]
    set d $here
    while 1 {
        if {[file exists [file join $d .git]]} {return $d}
        set up [file dirname $d]
        if {$up eq $d} {return $here}
        set d $up
    }
}

# The paths that Claude Code changes: the project, its state, the
# caches, and the temporary folders.
proc ::ztcl::code::claude::WriteList {project extra} {
    set h $::env(HOME)
    set config [expr {[info exists ::env(CLAUDE_CONFIG_DIR)] ? $::env(CLAUDE_CONFIG_DIR) : "$h/.claude"}]
    set l [list $project $config $h/.claude.json $h/.cache $h/.local/state $h/.local/share/claude /tmp /var/tmp]
    if {[info exists ::env(TMPDIR)]} {lappend l $::env(TMPDIR)}
    if {[info exists ::env(XDG_RUNTIME_DIR)]} {lappend l $::env(XDG_RUNTIME_DIR)}
    foreach p $extra {lappend l [file normalize $p]}
    set out {}
    foreach p $l {
        if {[file exists $p] && $p ni $out} {lappend out $p}
    }
    return $out
}

# A new copy of the login and the settings of the state folder CONFIG
# for a guest of the level vm, in ~/.cache/ztcl/claude-vm (0700): the
# files .credentials.json, settings.json, and CLAUDE.md, the folders
# agents, commands, and skills, and ~/.claude.json as .claude.json. It
# gives the path of the copy. A copy of a session that ended with no
# `stop` goes after a day.
proc ::ztcl::code::claude::ConfigCopy {config} {
    set root [file join $::env(HOME) .cache ztcl claude-vm]
    file mkdir $root
    catch {file attributes $root -permissions 00700}
    foreach old [glob -nocomplain -directory $root -type d *] {
        catch {if {[file mtime $old] < [clock seconds] - 86400} {file delete -force $old}}
    }
    set dir [file join $root [Uuid]]
    file mkdir $dir
    catch {file attributes $dir -permissions 00700}
    foreach name {.credentials.json settings.json CLAUDE.md agents commands skills} {
        set p [file join $config $name]
        if {[file exists $p]} {file copy $p [file join $dir $name]}
    }
    set host [file join $::env(HOME) .claude.json]
    if {[file exists $host]} {file copy $host [file join $dir .claude.json]}
    return $dir
}

# True when PATH is one of the folders DIRS or below one.
proc ::ztcl::code::claude::Within {path dirs} {
    foreach d $dirs {
        if {$path eq $d || [string first $d/ $path] == 0} {return 1}
    }
    return 0
}

# The real file of a program: each link resolved. A program of mise is
# a link to `mise`, so `mise which` gives the program.
proc ::ztcl::code::claude::RealProgram {path} {
    set p $path
    for {set i 0} {$i < 16 && [file type $p] eq "link"} {incr i} {
        set p [file normalize [file join [file dirname $p] [file readlink $p]]]
    }
    if {[file tail $p] eq "mise"} {
        set p [file normalize [string trim [exec $p which [file tail $path]]]]
        return [RealProgram $p]
    }
    return $p
}

# The shell script of BusyBox that makes the root of the guest of the
# level vm at /mnt/root: the /usr of the host, links, /proc, /dev, /tmp,
# and a few files of /etc. Then it runs the program in the folder ZCWD
# of that root. docs/dev/vm-claude.md has the design.
set ::ztcl::code::claude::vm_setup {
set -e
b=/bin/busybox
R=/mnt/root
for d in proc dev tmp etc root run var/tmp; do $b mkdir -p $R/$d; done
$b mkdir -p "$R$ZHOME"
for l in lib lib64; do [ -e $R/$l ] || $b ln -s usr/lib $R/$l; done
for l in bin sbin; do [ -e $R/$l ] || $b ln -s usr/bin $R/$l; done
$b mount -t proc proc $R/proc
$b mount -o rbind /dev $R/dev
# A share below /tmp is there already, and a tmpfs would hide it.
[ -n "$($b ls -A $R/tmp)" ] || $b mount -t tmpfs tmp $R/tmp
[ -f /run/resolv.conf ] && $b cp /run/resolv.conf $R/etc/resolv.conf
echo "root:x:0:0:root:$ZHOME:/usr/bin/bash" > $R/etc/passwd
echo 'root:x:0:' > $R/etc/group
echo 'hosts: files dns' > $R/etc/nsswitch.conf
echo '127.0.0.1 localhost' > $R/etc/hosts
cd /
exec $b chroot $R /usr/bin/env -C "$ZCWD" "$@"
}

# The hosts that the guest of the level vm reaches.
set ::ztcl::code::claude::vm_allow {api.anthropic.com:443 *.anthropic.com:443 claude.ai:443 *.claude.ai:443 claude.com:443 *.claude.com:443}

# Starts a session and gives its handle, a dict for `take`, `input`,
# `resize`, and `stop`. The options:
#   -isolation process|interp|vm  the level of the thread (process)
#   -write LIST                 more paths that Claude Code can change
#   -size {COLS ROWS}           the first size of the terminal
#   -program PATH               the program (claude on PATH)
#   -mcp 0|1                    the MCP server of ztcl (1)
#   -skills 0|1                 the skills and the prompt of the harness (1)
#   -kernel F, -initrd F        the guest of the level vm (the image
#                               ztcl-guest, or ZTCL_CODE_VM_KERNEL and
#                               ZTCL_CODE_VM_INITRD)
#   -memory MB                  the memory of the guest (2048)
#   -share LIST                 more folders of the host in the guest, at
#                               the same paths: PATH or {PATH rw}
#   -record DIR                 the folder of the records of sessions
#                               (~/.local/share/ztcl/sessions), or "" for
#                               no record
#   -issue N                    the issue of the record (the first number
#                               of the git branch)
#   -upload 0|1                 attach the record to the issue (0)
#   -key FILE                   the hex Ed25519 seed that signs the record
#                               (~/.config/ztcl/meter.key, made when absent)
#   -mcp-server {NAME COMMAND ARGS ...}
#                               more MCP servers for Claude Code: programs
#                               that it starts and talks to on stdin and
#                               stdout (COMMAND an absolute path, ARGS a
#                               list), such as the window of
#                               `ztk code claude` (ztk --mcp-window)
# The words after the options go to the program.
proc ::ztcl::code::claude::start {args} {
    set level process
    set extra {}
    set size {80 24}
    set prog claude
    set mcp 1
    set skills 1
    set kernel [expr {[info exists ::env(ZTCL_CODE_VM_KERNEL)] ? $::env(ZTCL_CODE_VM_KERNEL) : ""}]
    set initrd [expr {[info exists ::env(ZTCL_CODE_VM_INITRD)] ? $::env(ZTCL_CODE_VM_INITRD) : ""}]
    set memory 2048
    set vmshare {}
    set servers {}
    set record [file join $::env(HOME) .local share ztcl sessions]
    set issue ""
    set upload 0
    set keyfile [file join $::env(HOME) .config ztcl meter.key]
    while {[llength $args] && [string match -* [lindex $args 0]]} {
        set o [lindex $args 0]
        if {$o eq "--"} {set args [lrange $args 1 end]; break}
        if {[llength $args] < 2} {error "value for \"$o\" missing"}
        set v [lindex $args 1]
        switch -- $o {
            -isolation {
                if {$v ni {process interp vm}} {error "bad isolation \"$v\": must be interp, process, or vm"}
                set level $v
            }
            -write {set extra $v}
            -size {set size $v}
            -program {set prog $v}
            -mcp {set mcp [expr {!!$v}]}
            -skills {set skills [expr {!!$v}]}
            -kernel {set kernel $v}
            -initrd {set initrd $v}
            -memory {set memory $v}
            -share {set vmshare $v}
            -record {set record $v}
            -issue {
                if {$v ne "" && ![string is digit -strict $v]} {error "bad issue \"$v\": must be a number"}
                set issue $v
            }
            -upload {set upload [expr {!!$v}]}
            -key {set keyfile $v}
            -mcp-server {
                if {[llength $v] % 3 != 0} {error "-mcp-server needs a list of NAME COMMAND ARGS"}
                foreach {name command words} $v {
                    if {![regexp {^[A-Za-z0-9_-]{1,64}$} $name]} {error "bad MCP server name \"$name\""}
                    if {[file pathtype $command] ne "absolute" || ![file executable $command]} {error "the command of the MCP server \"$name\" must be the absolute path of a program"}
                }
                set servers $v
            }
            default {error "bad option \"$o\": must be -initrd, -isolation, -issue, -kernel, -key, -mcp, -mcp-server, -memory, -program, -record, -share, -size, -skills, -upload, or -write"}
        }
        set args [lrange $args 2 end]
    }
    if {$level eq "vm" && [llength $servers]} {error "-mcp-server does not work with the level vm yet"}
    set path [Which $prog]
    set project [Project]
    set cwd [pwd]
    set config [expr {[info exists ::env(CLAUDE_CONFIG_DIR)] ? $::env(CLAUDE_CONFIG_DIR) : "$::env(HOME)/.claude"}]
    set exe [expr {[info exists ::ztcl_code_exe] ? $::ztcl_code_exe : ""}]
    if {$exe eq ""} {catch {set exe [Which ztcl]}}
    set is_claude [string match claude* [file tail $path]]
    # A new session gets its id from the harness. `--resume` and
    # `--continue` pick a session, and the thread then reads its id from
    # the file of the session (`H::session`). Only Claude Code takes the
    # id of a session.
    set sid ""
    set resume [expr {!$is_claude}]
    foreach w $args {
        if {$w in {-r --resume -c --continue --session-id}} {set resume 1}
    }
    if {!$resume} {set sid [Uuid]}
    set write {}
    set spawn {}
    set vminfo {}
    set copy ""
    set hconfig $config
    variable mcp_file ""
    if {$level eq "vm"} {
        # The guest sees each shared folder at its path of the host, and
        # HOME and the state folder keep their paths, so a hook or an MCP
        # server of the settings that names a shared path works. The
        # state folder of the guest is a new copy of the login and the
        # settings of the host (ConfigCopy), at the path of the state
        # folder: the guest needs no /login, and it changes no file of
        # the host state. `stop` deletes the copy.
        set R /mnt/root
        set real [RealProgram $path]
        set copy [ConfigCopy $config]
        set hconfig $copy
        set shares {}
        foreach sh [list [list /usr ro] [list $project rw] [list $copy rw $config] [list [file dirname $real] ro] {*}$vmshare] {
            lassign $sh dir mode gdir
            set dir [file normalize $dir]
            set gdir [expr {$gdir eq "" ? $dir : [file normalize $gdir]}]
            if {[Within $gdir [lmap x $shares {lindex $x 2}]]} continue
            lappend shares [list $dir [expr {$mode eq "rw" ? "rw" : "ro"}] $gdir]
        }
        # A guest with the network has room for 5 shares and disks, and
        # an image is one disk.
        set room [expr {($kernel ne "" ? 5 : 4) - [llength $shares]}]
        if {$room < 0} {
            error "the guest has room for [expr {[llength $shares] + $room}] shares, and -share asks for [llength $shares]"
        }
        # The `ztcl` program of the MCP server, when a share has it or a
        # share is free.
        set gexe ""
        if {$exe ne ""} {
            if {[Within $exe [lmap x $shares {lindex $x 2}]]} {
                set gexe $exe
            } elseif {$room > 0} {
                lappend shares [list [file dirname $exe] ro [file dirname $exe]]
                set gexe $exe
            }
        }
        set argv [list $real]
        if {$sid ne ""} {lappend argv --session-id $sid}
        if {$is_claude && ($mcp || $skills)} {
            lappend argv {*}[Kit $gexe $mcp $skills $copy/ztcl-code-kit $config/ztcl-code-kit]
        }
        lappend argv {*}$args
        set env [list HOME $::env(HOME) PATH /usr/local/bin:/usr/bin USER root SHELL /usr/bin/bash \
            CLAUDE_CONFIG_DIR $config LANG C.UTF-8 TERM xterm-256color \
            DISABLE_AUTOUPDATER 1 ZTCL_CODE_HARNESS 1 ZCWD $cwd ZHOME $::env(HOME)]
        set spawn [list -isolation vm -memory $memory -cpus 2 -net nat -allow $::ztcl::code::claude::vm_allow]
        if {$kernel ne ""} {
            lappend spawn -kernel $kernel -initrd $initrd -cmdline "rdinit=/sbin/agent quiet"
        } else {
            lappend spawn -image ztcl-guest
        }
        foreach sh $shares {
            lassign $sh dir mode gdir
            lappend spawn -share [concat [list $dir $R$gdir] [expr {$mode eq "rw" ? "rw" : ""}]]
        }
        set argv [list /bin/busybox sh -c $::ztcl::code::claude::vm_setup sh {*}$argv]
        set slug [regsub -all {[^A-Za-z0-9]} $cwd -]
        set vminfo [dict create shares [lmap x $shares {lindex $x 2}] mcp [expr {$gexe ne ""}]]
        set t [thread::create]
    } else {
        set argv [list $path]
        if {$sid ne ""} {lappend argv --session-id $sid}
        if {$is_claude && ($mcp || $skills || [llength $servers])} {lappend argv {*}[Kit $exe $mcp $skills "" "" $servers]}
        lappend argv {*}$args
        set env {}
        foreach {k v} [array get ::env] {lappend env $k $v}
        lappend env DISABLE_AUTOUPDATER 1 ZTCL_CODE_HARNESS 1
        set spawn [list -cwd $cwd]
        set slug [regsub -all {[^A-Za-z0-9]} $cwd -]
        set caps {exec channels file event socket env clock}
        if {$level eq "process"} {
            set write [WriteList $project $extra]
            set opts [list -isolation process -files host -caps $caps]
            if {$::tcl_platform(platform) ne "windows"} {lappend opts -write $write}
            set t [thread::create {*}$opts]
        } else {
            set t [thread::create]
        }
    }
    thread::send $t $::ztcl::code::claude::thread_script
    thread::send $t {package require ztcl::json}
    set rec {}
    if {$record ne ""} {
        set rec [dict create root $record issue $issue upload $upload key $keyfile project $project isolation $level]
        RecordOpen $t $size
    }
    thread::send $t [list H::start $spawn $argv $env $cwd {*}$size $sid $hconfig $hconfig/projects/$slug]
    return [dict create thread $t session $sid isolation $level write $write project $project argv $argv vm $vminfo mcp_file $::ztcl::code::claude::mcp_file copy $copy record $rec]
}

# Asks the thread for its new output. CMD gets the dict of `take` as
# its last word.
proc ::ztcl::code::claude::take {h cmd} {
    set var ::ztcl::code::claude::got([dict get $h thread])
    trace remove variable $var write [list ::ztcl::code::claude::Got $cmd]
    trace add variable $var write [list ::ztcl::code::claude::Got $cmd]
    thread::send -async [dict get $h thread] H::take $var
}

proc ::ztcl::code::claude::Got {cmd name1 name2 op} {
    upvar #0 ${name1}($name2) v
    RecordOut $name2 o [dict get $v out]
    trace remove variable ${name1}($name2) write [list ::ztcl::code::claude::Got $cmd]
    {*}$cmd $v
}

proc ::ztcl::code::claude::input {h bytes} {
    thread::send -async [dict get $h thread] [list H::input $bytes]
}

proc ::ztcl::code::claude::resize {h cols rows} {
    RecordOut [dict get $h thread] r ${cols}x$rows
    thread::send -async [dict get $h thread] [list H::resize $cols $rows]
}

# Stops the session. With a record, gives the dict of RecordFinish:
# `zip` (the path of the record) and `upload` (the URL of the comment on
# the issue, or the error of the upload).
proc ::ztcl::code::claude::stop {h} {
    set t [dict get $h thread]
    set info {}
    catch {set info [thread::send $t {list $::H::sid $::H::transcript [H::status]}]}
    catch {thread::send $t H::stop}
    catch {thread::release $t}
    # The file with the tokens of -mcp-server.
    if {[dict exists $h mcp_file] && [dict get $h mcp_file] ne ""} {catch {file delete [dict get $h mcp_file]}}
    set r {}
    if {[dict exists $h record] && [dict get $h record] ne ""} {
        if {[catch {RecordFinish $t $info [dict get $h record]} r]} {set r [dict create zip "" upload "" error $r]}
    }
    # The copy of the state folder of a guest, with its login.
    if {[dict exists $h copy] && [dict get $h copy] ne ""} {catch {file delete -force [dict get $h copy]}}
    return $r
}

# ------------------------------------------------------------ the record

# A record of a session is one zip file in ROOT/REPO/issue-N (or
# ROOT/REPO/no-issue) with these files:
#
# - session.cast: the output of the terminal, in the format asciicast
#   2: a line of JSON with the size, then one line [SECONDS, "o", TEXT]
#   for each piece of output and [SECONDS, "r", "COLSxROWS"] for each
#   change of size. The keys of the person are not in it.
# - transcript.jsonl: the transcript of Claude Code, and its folder
#   `subagents` when it has one.
# - manifest.json: the session, the repository, the branch, the commit,
#   the issue, the times, the exit status, and the SHA-256 of each other
#   file, signed with Ed25519 in the format of the records of
#   `ztcl::meter`: the signed text is the manifest before `,"sig"`,
#   then `}`, so `ztcl::meter verify` checks it.
#
# The state of the record of each thread, while it runs.
namespace eval ::ztcl::code::claude {
    variable rec
    array set rec {}
}

# Starts the record of the thread T: a folder of work and the file of
# the cast.
proc ::ztcl::code::claude::RecordOpen {t size} {
    variable rec
    set root [file join $::env(HOME) .cache ztcl claude-rec]
    file mkdir $root
    set stage [file join $root [Uuid]]
    file mkdir $stage
    catch {file attributes $stage -permissions 00700}
    set ch [open [file join $stage session.cast] w]
    fconfigure $ch -encoding utf-8 -translation lf
    set now [clock milliseconds]
    lassign $size cols rows
    puts $ch "{\"version\": 2, \"width\": $cols, \"height\": $rows, \"timestamp\": [expr {$now / 1000}]}"
    set rec($t) [dict create ch $ch stage $stage start $now pending ""]
}

# Adds one event of the kind KIND (o or r) to the cast of the thread T.
proc ::ztcl::code::claude::RecordOut {t kind data} {
    variable rec
    if {![info exists rec($t)] || $data eq ""} return
    set r $rec($t)
    if {$kind eq "o"} {
        lassign [tui::Utf8 [dict get $r pending]$data] data pending
        dict set rec($t) pending $pending
        if {$data eq ""} return
    }
    set s [format %.3f [expr {([clock milliseconds] - [dict get $r start]) / 1000.0}]]
    puts [dict get $r ch] "\[$s, \"$kind\", [Json $data]\]"
}

# A JSON string: each control character as \uXXXX.
proc ::ztcl::code::claude::Json {s} {
    variable json_map
    if {![info exists json_map]} {
        set json_map [list \\ \\\\ \" \\\" \n \\n \r \\r \t \\t]
        for {set i 0} {$i < 32} {incr i} {
            if {$i in {9 10 13}} continue
            lappend json_map [format %c $i] [format \\u%04x $i]
        }
    }
    return "\"[string map $json_map $s]\""
}

# The issue of a branch: its first number of 1 to 7 digits that is the
# whole of a part between `/`, `-`, and `_`, such as 1471 of
# `1471-chained-imports` or `fix/1471`. "" when it has none.
proc ::ztcl::code::claude::IssueOf {branch} {
    if {[regexp {(?:^|[/_-])#?([0-9]{1,7})(?:[/_-]|$)} $branch -> n]} {return [scan $n %d]}
    return ""
}

# The owner and the name of a repository of GitHub, from the URL of its
# remote, or "".
proc ::ztcl::code::claude::RepoOf {url} {
    if {[regexp {github\.com[:/]+([^/]+/[^/]+)} $url -> nwo]} {return [regsub {\.git$} $nwo ""]}
    return ""
}

# The Ed25519 seed of FILE, 32 bytes. A missing file gets a new random
# seed, only for the user (0600).
proc ::ztcl::code::claude::KeySeed {file} {
    if {![file exists $file]} {
        file mkdir [file dirname $file]
        set f [open /dev/urandom rb]
        set b [read $f 32]
        close $f
        set ch [open $file {WRONLY CREAT EXCL} 0o600]
        puts $ch [binary encode hex $b]
        close $ch
    }
    set ch [open $file r]
    set hex [string trim [read $ch]]
    close $ch
    if {![regexp {^[0-9a-fA-F]{64}$} $hex]} {error "the key file \"$file\" must have a seed of 64 hex digits"}
    return [binary decode hex $hex]
}

# The signed manifest: FIELDS is a list of keys and JSON values, FILES a
# dict of names and their SHA-256 in hex.
proc ::ztcl::code::claude::Manifest {fields files seed} {
    package require ztcl::crypto
    set items {}
    foreach {k v} $fields {lappend items "[Json $k]:$v"}
    lappend items "\"files\":{[join [lmap {n h} $files {string cat [Json $n] : [Json $h]}] ,]}"
    lappend items "\"key\":\"[binary encode hex [ztcl::crypto pubkey ed25519 $seed]]\""
    set body "\{[join $items ,]"
    set sig [ztcl::crypto sign ed25519 $seed [encoding convertto utf-8 "$body\}"]]
    return "$body,\"sig\":\"[binary encode hex $sig]\"\}"
}

# The files below DIR, as paths relative to DIR, sorted.
proc ::ztcl::code::claude::Files {dir {pre ""}} {
    set out {}
    foreach p [lsort [glob -nocomplain -directory $dir -tails *]] {
        set full [file join $dir $p]
        if {[file isdirectory $full]} {
            lappend out {*}[Files $full $pre$p/]
        } else {
            lappend out $pre$p
        }
    }
    return $out
}

# Ends the record of the thread T. INFO is the session id, the path of
# the transcript, and the status. OPTS is the dict of the options of
# `start`. Writes the zip, attaches it to the issue, and gives a dict:
# `zip`, `issue`, and `upload` (the URL of the comment, or the error).
proc ::ztcl::code::claude::RecordFinish {t info opts} {
    variable rec
    if {![info exists rec($t)]} {return {}}
    set r $rec($t)
    unset rec($t)
    close [dict get $r ch]
    set stage [dict get $r stage]
    set end [clock milliseconds]
    lassign $info sid transcript status
    if {$transcript ne "" && [file isfile $transcript]} {
        file copy $transcript [file join $stage transcript.jsonl]
        set sub [file join [file rootname $transcript] subagents]
        if {[file isdirectory $sub]} {file copy $sub [file join $stage subagents]}
    }
    set project [dict get $opts project]
    set branch ""; set commit ""; set nwo ""
    catch {set branch [string trim [exec git -C $project rev-parse --abbrev-ref HEAD 2>@1]]}
    catch {set commit [string trim [exec git -C $project rev-parse HEAD 2>@1]]}
    catch {set nwo [RepoOf [string trim [exec git -C $project remote get-url origin 2>@1]]]}
    set issue [dict get $opts issue]
    if {$issue eq ""} {set issue [IssueOf $branch]}
    package require ztcl::crypto
    set files {}
    foreach n [Files $stage] {
        set ch [open [file join $stage $n] rb]
        set data [read $ch]
        close $ch
        lappend files $n [binary encode hex [ztcl::crypto hash sha256 $data]]
    }
    set fields [list version 1 kind [Json ztcl-code-claude] session [Json $sid] \
        repo [Json $nwo] branch [Json $branch] commit [Json $commit] \
        issue [expr {$issue eq "" ? "null" : $issue}] isolation [Json [dict get $opts isolation]] \
        start_ms [dict get $r start] end_ms $end status [Json $status]]
    set m [Manifest $fields $files [KeySeed [dict get $opts key]]]
    set ch [open [file join $stage manifest.json] w]
    fconfigure $ch -encoding utf-8 -translation lf
    puts -nonewline $ch $m
    close $ch
    set repo [expr {$nwo ne "" ? [file tail $nwo] : [file tail $project]}]
    set dir [file join [dict get $opts root] $repo [expr {$issue eq "" ? "no-issue" : "issue-$issue"}]]
    file mkdir $dir
    set name [clock format [expr {[dict get $r start] / 1000}] -format %Y%m%d-%H%M%S -gmt 1]
    if {$sid ne ""} {append name -[string range $sid 0 7]}
    set zip [file join [file normalize $dir] $name.zip]
    if {$::tcl_platform(platform) eq "windows"} {
        exec tar -a -c -f $zip -C $stage .
    } else {
        exec sh -c {cd "$1" && zip -q -r -X "$2" .} sh $stage $zip
    }
    file delete -force $stage
    set up ""
    if {[dict get $opts upload] && $issue ne "" && $nwo ne ""} {
        set body "The record of a session of \`ztcl code claude\`: session \`$sid\`, branch \`$branch\` at \`[string range $commit 0 11]\`, status \`$status\`. \`manifest.json\` in the zip has the SHA-256 of each file and an Ed25519 signature; check it with \`ztcl::meter verify\`."
        if {[catch {exec gh issue comment $issue -R $nwo --body $body --attach $zip 2>@1} out]} {
            set up "error: [lindex [split [string trim $out] \n] end]"
        } else {
            set up [lindex [split [string trim $out] \n] end]
        }
    }
    return [dict create zip $zip issue $issue upload $up]
}

# ------------------------------------------------------------ the panel

# The state of the panel of one session: a dict that `note` updates.
proc ::ztcl::code::claude::panelNew {} {
    return [dict create tools {} open {} files {} todos {} in 0 out 0 cache_read 0 cache_write 0 \
        prompts 0 model "" state idle last "" session ""]
}

# Adds one event of the thread to the state of the panel.
proc ::ztcl::code::claude::note {p e} {
    variable max_tools
    switch -- [dict get $e kind] {
        prompt {
            dict incr p prompts
            dict set p state thinking
            dict set p last [dict get $e text]
        }
        tool {
            # A resumed transcript repeats the entries of the session.
            if {[lsearch -index 0 -exact [dict get $p tools] [dict get $e id]] >= 0} {return $p}
            set name [dict get $e name]
            set row [list [dict get $e id] $name [dict get $e arg] run]
            set tools [dict get $p tools]
            lappend tools $row
            if {[llength $tools] > $max_tools} {set tools [lrange $tools end-[expr {$max_tools - 1}] end]}
            dict set p tools $tools
            dict set p state "tool $name"
            if {$name in {Edit Write MultiEdit NotebookEdit} && [dict get $e arg] ne ""} {
                set files [dict get $p files]
                set f [dict get $e arg]
                set files [lsearch -all -inline -not -exact $files $f]
                lappend files $f
                dict set p files $files
            }
        }
        result {
            set tools [dict get $p tools]
            set i [lsearch -index 0 -exact $tools [dict get $e id]]
            if {$i >= 0} {lset tools $i 3 [expr {[dict get $e error] ? "fail" : "ok"}]}
            dict set p tools $tools
            dict set p state thinking
        }
        text {
            dict set p last [dict get $e text]
            dict set p state idle
        }
        thinking {dict set p state thinking}
        todos {dict set p todos [dict get $e list]}
        session {dict set p session [dict get $e id]}
        usage {
            foreach k {in out cache_read cache_write} {dict incr p $k [dict get $e $k]}
            if {[dict get $e model] ne ""} {dict set p model [dict get $e model]}
        }
    }
    return $p
}

# A count as 1234, 12.3k, or 1.2M.
proc ::ztcl::code::claude::Count {n} {
    if {$n < 10000} {return $n}
    if {$n < 1000000} {return [format %.1fk [expr {$n / 1000.0}]]}
    return [format %.1fM [expr {$n / 1000000.0}]]
}

# The lines of the panel, plain text with no escape sequence: a list of
# {STYLE TEXT}, where STYLE is head, dim, ok, fail, run, or text.
proc ::ztcl::code::claude::panelLines {p h rows} {
    set l {}
    lappend l [list head "Claude Code · [dict get $h isolation]"]
    if {[dict get $p model] ne ""} {lappend l [list dim [dict get $p model]]}
    lappend l [list text "state  [dict get $p state]"]
    lappend l [list text "tokens [Count [dict get $p in]] in · [Count [dict get $p out]] out"]
    lappend l [list dim "cache  [Count [dict get $p cache_read]] read · [Count [dict get $p cache_write]] write"]
    if {[dict get $h isolation] eq "process"} {
        lappend l [list dim "writes [llength [dict get $h write]] paths only"]
    } elseif {[dict get $h isolation] eq "vm"} {
        set vi [dict get $h vm]
        lappend l [list dim "guest: [llength [dict get $vi shares]] shares, net nat"]
        if {![dict get $vi mcp]} {lappend l [list fail "no MCP: no free share for ztcl"]}
    } else {
        lappend l [list fail "no sandbox: full user access"]
    }
    set todos [dict get $p todos]
    if {[llength $todos]} {
        lappend l [list text ""] [list head "Tasks"]
        foreach t $todos {
            lassign $t st text
            set mark [dict get {completed ✓ in_progress ▸ pending ·} $st]
            lappend l [list [dict get {completed ok in_progress run pending dim} $st] "$mark $text"]
        }
    }
    set files [dict get $p files]
    if {[llength $files]} {
        lappend l [list text ""] [list head "Files ([llength $files])"]
        foreach f [lrange $files end-5 end] {lappend l [list dim [file tail $f]]}
    }
    lappend l [list text ""] [list head "Tools ([llength [dict get $p tools]])"]
    # The newest tools fill the rest of the rows.
    set room [expr {$rows - [llength $l]}]
    set tools [dict get $p tools]
    if {$room > 0} {
        foreach t [lrange $tools end-[expr {$room - 1}] end] {
            lassign $t id name arg st
            set mark [dict get {run ● ok ✓ fail ✗} $st]
            lappend l [list $st "$mark $name [string map [list [dict get $h project]/ ""] $arg]"]
        }
    }
    return [lrange $l 0 [expr {$rows - 1}]]
}

# ------------------------------------------------------------ the TUI

namespace eval ::ztcl::code::claude::tui {
    variable h {}
    variable vt ""
    variable cols 80
    variable rows 24
    variable ccols 80
    variable crows 23
    variable panel 1
    variable state {}
    variable pending ""
    variable done 0
    variable status running
    variable paste 0
    variable panel_dirty 1
}

# Splits BYTES at the end of the last whole UTF-8 sequence. Gives the
# text and the bytes that remain.
proc ::ztcl::code::claude::tui::Utf8 {bytes} {
    set n [string length $bytes]
    set i [expr {$n - 1}]
    set back 0
    while {$i >= 0 && $back < 4} {
        scan [string index $bytes $i] %c c
        if {$c < 0x80} break
        if {$c >= 0xc0} {
            set need [expr {$c >= 0xf0 ? 4 : $c >= 0xe0 ? 3 : 2}]
            if {$n - $i < $need} {
                return [list [encoding convertfrom utf-8 [string range $bytes 0 $i-1]] [string range $bytes $i end]]
            }
            break
        }
        incr i -1
        incr back
    }
    return [list [encoding convertfrom utf-8 $bytes] ""]
}

# The SGR sequence of a cell.
proc ::ztcl::code::claude::tui::Sgr {fg bg attrs} {
    set s 0
    foreach a $attrs {
        append s [dict get {bold ;1 dim ;2 italic ;3 underline ;4 blink ;5 inverse ;7 hidden ;8 strike ;9} $a]
    }
    foreach {c base} [list $fg 38 $bg 48] {
        if {$c eq ""} continue
        if {[string index $c 0] eq "#"} {
            scan $c #%2x%2x%2x r g b
            append s ";$base;2;$r;$g;$b"
        } else {
            append s ";$base;5;$c"
        }
    }
    return "\x1b\[${s}m"
}

# The text of one row of cells with its SGR sequences.
proc ::ztcl::code::claude::tui::Row {cells} {
    set out ""
    set last ""
    foreach c $cells {
        lassign $c text width fg bg attrs
        if {$width == 0} continue
        set key "$fg|$bg|$attrs"
        if {$key ne $last} {
            append out [Sgr $fg $bg $attrs]
            set last $key
        }
        append out [expr {$text eq "" ? " " : $text}]
    }
    return "$out\x1b\[0m"
}

proc ::ztcl::code::claude::tui::Layout {} {
    variable cols
    variable rows
    variable ccols
    variable crows
    variable panel
    set pw $::ztcl::code::claude::panel_width
    set ccols $cols
    if {$panel && $cols >= $::ztcl::code::claude::min_with_panel} {set ccols [expr {$cols - $pw - 1}]}
    set crows [expr {max(1, $rows - 1)}]
}

proc ::ztcl::code::claude::tui::Out {s} {
    puts -nonewline stdout $s
}

# Draws the rows of the terminal that changed, the panel, and the
# status line, then puts the cursor where Claude Code has it.
proc ::ztcl::code::claude::tui::Draw {} {
    variable vt
    variable ccols
    variable crows
    variable cols
    variable panel_dirty
    set rowsOut [ztcl::vt dirty $vt]
    if {[llength $rowsOut]} {
        set cells [ztcl::vt cells $vt]
        foreach r $rowsOut {
            Out "\x1b\[[expr {$r + 1}];1H[Row [lindex $cells $r]]"
        }
    }
    if {$panel_dirty} {
        DrawPanel
        set panel_dirty 0
    }
    set m [ztcl::vt modes $vt]
    variable paste
    if {[dict get $m bracketed_paste] != $paste} {
        set paste [dict get $m bracketed_paste]
        Out [expr {$paste ? "\x1b\[?2004h" : "\x1b\[?2004l"}]
    }
    lassign [ztcl::vt cursor $vt] x y
    Out "\x1b\[[expr {$y + 1}];[expr {$x + 1}]H"
    Out [expr {[dict get $m cursor_visible] ? "\x1b\[?25h" : "\x1b\[?25l"}]
    flush stdout
}

proc ::ztcl::code::claude::tui::DrawPanel {} {
    variable ccols
    variable cols
    variable crows
    variable rows
    variable state
    variable h
    variable status
    set pw [expr {$cols - $ccols - 1}]
    if {$pw > 0} {
        set lines [::ztcl::code::claude::panelLines $state $h $crows]
        set styles {head "\x1b[1m" dim "\x1b[2m" ok "\x1b[32m" fail "\x1b[31m" run "\x1b[33m" text ""}
        for {set r 0} {$r < $crows} {incr r} {
            set l [lindex $lines $r]
            set text [string range [lindex $l 1] 0 [expr {$pw - 2}]]
            set pad [string repeat " " [expr {$pw - 1 - [string length $text]}]]
            set st [expr {$l eq "" ? "" : [dict get $styles [lindex $l 0]]}]
            Out "\x1b\[[expr {$r + 1}];[expr {$ccols + 1}]H\x1b\[2m│\x1b\[0m $st$text\x1b\[0m$pad"
        }
    }
    # The status line.
    set s " ztcl code claude · [dict get $h isolation]"
    set sid [dict get $state session]
    if {$sid eq ""} {set sid [dict get $h session]}
    if {$sid ne ""} {append s " · session [string range $sid 0 7]"}
    if {$status ne "running"} {append s " · $status"}
    append s " · Ctrl-\] panel"
    set s [string range $s 0 [expr {$cols - 1}]]
    Out "\x1b\[$rows;1H\x1b\[7m$s[string repeat " " [expr {$cols - [string length $s]}]]\x1b\[0m"
}

proc ::ztcl::code::claude::tui::Resize {} {
    variable cols
    variable rows
    variable ccols
    variable crows
    variable vt
    variable h
    variable panel_dirty
    Layout
    ztcl::vt resize $vt $ccols $crows
    ::ztcl::code::claude::resize $h $ccols $crows
    Out "\x1b\[2J"
    set panel_dirty 1
}

proc ::ztcl::code::claude::tui::WatchSize {} {
    variable cols
    variable rows
    after 250 ::ztcl::code::claude::tui::WatchSize
    if {[catch {ztcl::pty tty size} sz]} return
    lassign $sz c r
    if {$c != $cols || $r != $rows} {
        set cols $c
        set rows $r
        Resize
        Draw
    }
}

# Gets the result of one `take`, then asks again.
proc ::ztcl::code::claude::tui::Took {r} {
    variable vt
    variable pending
    variable state
    variable h
    variable status
    variable done
    variable panel_dirty
    set out [dict get $r out]
    if {$out ne ""} {
        lassign [Utf8 $pending$out] text pending
        set reply [ztcl::vt feed $vt $text]
        if {$reply ne ""} {::ztcl::code::claude::input $h [encoding convertto utf-8 $reply]}
    }
    foreach e [dict get $r events] {set state [::ztcl::code::claude::note $state $e]}
    if {[llength [dict get $r events]]} {set panel_dirty 1}
    if {[dict get $r status] ne $status} {
        set status [dict get $r status]
        set panel_dirty 1
    }
    Draw
    if {$status ni {running starting}} {
        set done 1
        return
    }
    ::ztcl::code::claude::take $h ::ztcl::code::claude::tui::Took
}

proc ::ztcl::code::claude::tui::Key {} {
    variable h
    variable panel
    variable panel_dirty
    if {[catch {read stdin} data] || [eof stdin]} {
        fileevent stdin readable {}
        return
    }
    # Ctrl-] shows or hides the panel. Each other byte goes to Claude.
    if {[string first \x1d $data] >= 0} {
        set panel [expr {!$panel}]
        set data [string map [list \x1d ""] $data]
        Resize
        Draw
    }
    if {$data ne ""} {::ztcl::code::claude::input $h $data}
}

# Runs Claude Code in the harness with the TUI until it ends. Gives the
# exit code of Claude Code.
proc ::ztcl::code::claude::tui {args} {
    namespace upvar tui vt vt h h cols cols rows rows state state status status done done ccols ccols crows crows
    if {[catch {ztcl::pty tty size} sz]} {error "ztcl code claude needs a terminal"}
    lassign $sz cols rows
    tui::Layout
    set vt [ztcl::vt new -size [list $ccols $crows] -scrollback 2000]
    set state [panelNew]
    set h [start -size [list $ccols $crows] {*}$args]
    set rec {}
    ztcl::pty tty raw
    fconfigure stdin -blocking 0 -translation binary
    fconfigure stdout -translation binary -buffering full -encoding utf-8
    # The alternate screen, with no line wrap at the right side.
    tui::Out "\x1b\[?1049h\x1b\[?7l\x1b\[2J"
    fileevent stdin readable ::ztcl::code::claude::tui::Key
    after 250 ::ztcl::code::claude::tui::WatchSize
    take $h ::ztcl::code::claude::tui::Took
    try {
        vwait ::ztcl::code::claude::tui::done
    } finally {
        tui::Out "\x1b\[0m\x1b\[?2004l\x1b\[?7h\x1b\[?25h\x1b\[?1049l"
        flush stdout
        ztcl::pty tty restore
        fconfigure stdout -translation auto -buffering line
        set rec [stop $h]
    }
    set s $status
    puts "claude: $s"
    set sid [dict get $state session]
    if {$sid eq ""} {set sid [dict get $h session]}
    if {$sid ne ""} {puts "session: $sid  (ztcl code claude -- --resume $sid)"}
    if {[dict exists $rec zip] && [dict get $rec zip] ne ""} {puts "record: [dict get $rec zip]"}
    if {[dict exists $rec upload] && [dict get $rec upload] ne ""} {puts "issue #[dict get $rec issue]: [dict get $rec upload]"}
    if {[dict exists $rec error]} {puts "record: [dict get $rec error]"}
    set p $state
    puts "tools: [llength [dict get $p tools]] · tokens: [Count [dict get $p in]] in, [Count [dict get $p out]] out"
    if {[lindex $s 0] eq "exit"} {return [lindex $s 1]}
    return 1
}
