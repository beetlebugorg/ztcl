# The checks of the boundary of a program on a PTY of a guest
# (`ztcl::pty spawn -isolation vm`), the path of `ztcl code claude
# -isolation vm`: the files, the environment, the network, the limits,
# and the stop. Run it in a folder with the kernel of the guest
# (bzImage, with virtio-net) and the initramfs of pack.tcl (agent.cpio):
#   ztcl --allow vm,socket,file,channels,clock,event,exec \
#        --exec-timeout 20000 test-vm-safety.tcl
# It runs on KVM and on the Windows Hypervisor Platform.
proc check {what got want} {
    if {$got ne $want} { error "$what: got \"$got\", want \"$want\"" }
    puts "ok: $what"
}
set boot [list -kernel bzImage -initrd agent.cpio -cmdline "rdinit=/sbin/agent quiet"]

# Runs a shell script on a PTY of a new guest and gives its output, with
# no carriage return.
proc guest {opts script {ms 20000}} {
    set p [ztcl::pty spawn -isolation vm {*}$opts /bin/busybox sh -c $script]
    fconfigure $p -blocking 0 -translation binary
    set ::pout($p) ""
    fileevent $p readable [list apply {{p} {
        append ::pout($p) [read $p]
        if {[eof $p]} { set ::pdone($p) 1 }
    }} $p]
    set t [after $ms [list set ::pdone($p) timeout]]
    vwait ::pdone($p)
    after cancel $t
    set r [list [string map {\r {}} $::pout($p)] $::pdone($p) [ztcl::pty status $p]]
    close $p
    return $r
}

# The files: the guest has a folder of the host only through -share, and a
# share without rw takes no write.
file mkdir share-ro share-rw
set f [open share-ro/in.txt w]; puts $f "from the host"; close $f
lassign [guest [list {*}$boot -memory 128 -share [list share-ro /mnt/ro] -share [list share-rw /mnt/rw rw]] {
B=/bin/busybox
$B cat /mnt/ro/in.txt
$B touch /mnt/ro/x 2>/dev/null && echo ro-written || echo ro-refused
$B touch /mnt/share/y 2>/dev/null && echo share-written || echo share-refused
echo from-the-guest > /mnt/rw/out.txt && echo rw-written
echo mounts: $($B awk '$3 == "virtiofs" || $3 == "9p" {print $2}' /proc/mounts)
}] out
check "files: the guest reads a share" [string match "*from the host*" $out] 1
check "files: a share without rw takes no write" [string match "*ro-refused*" $out] 1
check "files: a share with rw takes a write" [string match "*rw-written*" $out] 1
set f [open share-rw/out.txt]; set got [string trim [read $f]]; close $f
check "files: the host sees the write of the guest" $got from-the-guest
# Each file system of the host in the guest is a share. The agent also
# mounts the first share at /mnt/share, and that name takes no write
# either: the device of the share refuses it.
check "files: the host file systems are the shares" [regexp -inline {mounts: [^\n]*} $out] {{mounts: /mnt/share /mnt/ro /mnt/rw}}
check "files: the second name of a share without rw takes no write" [string match "*share-refused*" $out] 1
check "files: no write reached the host through it" [file exists share-ro/y] 0
check "files: no file of the share-ro folder came from the guest" [file exists share-ro/x] 0

# The environment: the program gets the pairs of -env and TERM, and no
# variable of the host.
lassign [guest [list {*}$boot -memory 64] {/bin/busybox env | /bin/busybox sort}] out
set names [lsort [lmap l [split [string trim $out] \n] {lindex [split $l =] 0}]]
foreach n {USERPROFILE APPDATA LOCALAPPDATA PATHEXT USERNAME SSH_AUTH_SOCK ANTHROPIC_API_KEY} {
    check "env: no $n of the host" [expr {$n in $names}] 0
}
check "env: no path of a Windows host" [regexp -line {(^|[=; ])[A-Za-z]:[\\/]} $out] 0
lassign [guest [list {*}$boot -memory 64] {echo "A=$A"} ] out
check "env: no variable without -env" [string trim $out] "A="

# The network: none without -net nat, and the policy of the interpreter
# with it (loopback by default: no name, no outside address).
lassign [guest [list {*}$boot -memory 64] {/bin/busybox ip -o link | /bin/busybox grep -c eth0; exit 0}] out
check "net: no network without -net nat" [string trim $out] 0
lassign [guest [list {*}$boot -memory 64 -net nat] {
B=/bin/busybox
$B nslookup example.com 10.0.2.3 2>&1 | $B grep -c REFUSED
echo x | $B nc -w 3 1.1.1.1 80 > /dev/null 2>&1; echo "outside=$?"
}] out
check "net: a name off the policy gets REFUSED" [expr {[lindex [split [string trim $out] \n] 0] >= 1}] 1
check "net: an outside address is refused" [string match "*outside=1*" $out] 1

# The limits: the memory of -memory, one CPU on Windows (each count on
# KVM), and the time limit of exec, which ends the program.
lassign [guest [list {*}$boot -memory 96] {/bin/busybox awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo}] out
check "limits: the guest has at most the memory of -memory" [expr {[string trim $out] <= 96}] 1
set t0 [clock milliseconds]
lassign [guest [list {*}$boot -memory 64] {/bin/busybox sleep 60} 40000] out how status
check "limits: the time limit ends a program" [expr {[clock milliseconds] - $t0 < 30000}] 1
check "limits: its status is a kill" $status {signal KILL}

# The stop: the close of the channel ends the program and deletes the
# guest.
set p [ztcl::pty spawn -isolation vm {*}$boot -memory 64 /bin/busybox sleep 60]
after 300
close $p
check "stop: no guest after close" [catch {ztcl::vm status vm1}] 1
file delete -force share-ro share-rw
puts done
