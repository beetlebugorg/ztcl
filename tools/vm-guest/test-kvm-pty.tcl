# The test of `ztcl::pty spawn -isolation vm` on KVM and on the Windows
# Hypervisor Platform (test-kvm.sh runs it in GUESTDIR, with the root
# folder there; on Windows, run it in a folder with bzImage and
# agent.cpio, docs/dev/vm-claude.md): a shell on a PTY of a
# new guest echoes its input, sees its size, gets SIGWINCH from
# `resize`, and gives its exit status.
proc check {what got want} {
    if {$got ne $want} { error "$what: got \"$got\", want \"$want\"" }
    puts "ok: $what"
}
set kernel bzImage
if {[file exists kernel.name]} {
    set f [open kernel.name]; set kernel [read $f]; close $f
}
set opts [list -kernel $kernel -initrd agent.cpio -cmdline "rdinit=/sbin/agent quiet" -memory 64]

proc readUntil {p pat {ms 5000}} {
    set buf ""
    set end [expr {[clock milliseconds] + $ms}]
    while {[clock milliseconds] < $end} {
        append buf [read $p]
        if {[string match $pat $buf]} { return $buf }
        after 20
    }
    error "no match of $pat: [string range $buf end-300 end]"
}
proc say {p text} {
    puts -nonewline $p $text
    flush $p
}

set t0 [clock milliseconds]
set p [ztcl::pty spawn -isolation vm {*}$opts -size {100 30} -env {PS1 {$ }} /bin/busybox sh]
puts "spawn: [expr {[clock milliseconds] - $t0}] ms"
fconfigure $p -blocking 0
say $p "/bin/busybox stty size; /bin/busybox tty\r"
set out [readUntil $p "*30 100*/dev/pts/*"]
puts "ok: the size and the terminal of the guest"
say $p "echo hello-\$((6*7))\r"
readUntil $p "*hello-42*"
puts "ok: the shell echoes its input"
check "size" [ztcl::pty size $p] {100 30}
# The line editor of an interactive shell takes SIGWINCH for itself, so
# a child shell has the trap. It runs after the sleep.
say $p [string cat {/bin/busybox sh -c 'trap "echo WINCH-\$(/bin/busybox stty size)" WINCH; /bin/busybox sleep 1'} "\r"]
after 300
ztcl::pty resize $p 120 40
readUntil $p "*WINCH-40 120*"
puts "ok: resize sends SIGWINCH"
check "size after resize" [ztcl::pty size $p] {120 40}
check "status while it runs" [ztcl::pty status $p] running
# Raw mode: a byte goes to the program with no newline.
say $p "/bin/busybox stty raw -echo; /bin/busybox dd bs=1 count=1 2>/dev/null | /bin/busybox od -c; /bin/busybox stty sane\r"
after 300
say $p "x"
readUntil $p "*0000000   x*"
puts "ok: raw mode"
say $p "exit 3\r"
set end [expr {[clock milliseconds] + 5000}]
while {[ztcl::pty status $p] eq "running" && [clock milliseconds] < $end} { read $p; after 20 }
check "exit status" [ztcl::pty status $p] {exit 3}
close $p

# kill sends a signal to the group of the program.
set p [ztcl::pty spawn -isolation vm {*}$opts /bin/busybox sleep 60]
ztcl::pty kill $p TERM
set end [expr {[clock milliseconds] + 5000}]
while {[ztcl::pty status $p] eq "running" && [clock milliseconds] < $end} { after 20 }
check "kill" [ztcl::pty status $p] {signal TERM}
close $p

# A close ends a program that still runs.
set p [ztcl::pty spawn -isolation vm {*}$opts /bin/busybox sleep 60]
set t0 [clock milliseconds]
close $p
check "close of a program that runs" [expr {[clock milliseconds] - $t0 < 3000}] 1

# Each -share goes at its folder of the guest: share0 as a bind mount of
# /mnt/share, and share1 as a mount of its own. A share without rw is
# read-only.
set p [ztcl::pty spawn -isolation vm {*}$opts -share {. /mnt/a} -share {. /mnt/b} /bin/busybox sh -c {
    /bin/busybox ls /mnt/a/agent.cpio /mnt/b/agent.cpio
    /bin/busybox touch /mnt/a/x 2>/dev/null || echo ro-a
    /bin/busybox touch /mnt/b/x 2>/dev/null || echo ro-b
}]
fconfigure $p -blocking 0
set out [readUntil $p "*ro-b*"]
check "the shares at their folders" [regexp {/mnt/a/agent.cpio.*/mnt/b/agent.cpio.*ro-a.*ro-b} $out] 1
close $p
# Windows has no exec -isolation vm yet.
if {[catch {exec -isolation vm {*}$opts -share {. /work} /bin/busybox ls /work/agent.cpio} r]} {
    if {![string match {bad option "-isolation"*} $r]} {error $r}
    puts "skip: exec -isolation vm"
} else {
    check "exec -isolation vm: a share at its folder" $r /work/agent.cpio
}

# Errors.
check "a missing program" [catch {ztcl::pty spawn -isolation vm {*}$opts /nope} msg] 1
check "its code" [lrange $::errorCode 0 1] {POSIX ENOENT}
check "a vm option needs -isolation vm" [catch {ztcl::pty spawn -memory 64 /bin/sh} msg] 1
check "its message" $msg {option "-memory" needs -isolation vm}
puts done
