# The test of `ztcl::vm -net nat` on the Windows Hypervisor Platform: the
# checks of the network of test-kvm.tcl, and the count of CPUs. Run it in a folder with the
# kernel of the guest (bzImage, with virtio-net) and the initramfs of
# pack.tcl (agent.cpio):
#   ztcl --allow vm,socket,file,channels,clock,event,thread test-whp-net.tcl
# The agent sets the address and the route of eth0 from the command line
# (ztcl.net=), with no DHCP.
proc check {what got want} {
    if {$got ne $want} { error "$what: got \"$got\", want \"$want\"" }
    puts "ok: $what"
}
set boot [list -kernel bzImage -initrd agent.cpio -cmdline "rdinit=/sbin/agent quiet" -memory 256]
proc run {vm script} {
    dict get [ztcl::vm exec $vm -timeout 30000 /bin/busybox sh -c $script] stdout
}

set vm [ztcl::vm create {*}$boot -net nat]
ztcl::vm start $vm
check "net: eth0 has the address of the NAT" [string match "*inet 10.0.2.15/24*" [run $vm {/bin/busybox ip addr show eth0}]] 1
check "net: the route" [string match "*default via 10.0.2.2*" [run $vm {/bin/busybox ip route}]] 1
check "net: ping the gateway" [run $vm {/bin/busybox ping -c 3 -W 2 10.0.2.2 > /dev/null; echo $?}] "0\n"
# The loopback policy permits no name: the NAT answers REFUSED, and no
# query goes to the name server of the host.
check "net: DNS refused by the policy" [string match "*REFUSED*" [run $vm {/bin/busybox nslookup example.com 10.0.2.3 2>&1}]] 1
# TCP to a server on the host loopback, in a thread: the guest gets 16
# MB, then sends 16 MB, and the server counts it.
set srv [thread::create {
    proc acc {mode ch addr port} {
        fconfigure $ch -translation binary
        if {$mode eq "source"} {
            set blk [string repeat x 65536]
            for {set i 0} {$i < 256} {incr i} { puts -nonewline $ch $blk }
            close $ch
        } else {
            fconfigure $ch -blocking 0
            set ::n 0
            fileevent $ch readable [list rd $ch]
        }
    }
    proc rd ch {
        incr ::n [string length [read $ch]]
        if {[eof $ch]} { tsv::set net sink $::n; close $ch }
    }
    thread::wait
}]
set p1 [thread::send $srv {lindex [fconfigure [socket -server {acc source} -myaddr 127.0.0.1 0] -sockname] 2}]
set p2 [thread::send $srv {lindex [fconfigure [socket -server {acc sink} -myaddr 127.0.0.1 0] -sockname] 2}]
set t0 [clock milliseconds]
check "net: TCP from the host" [run $vm "/bin/busybox nc 10.0.2.2 $p1 | /bin/busybox wc -c"] "16777216\n"
set t1 [clock milliseconds]
run $vm "/bin/busybox dd if=/dev/zero bs=64k count=256 2>/dev/null | /bin/busybox nc 10.0.2.2 $p2"
set waited 0
while {![tsv::exists net sink] && $waited < 100} { after 20; incr waited }
check "net: TCP to the host" [expr {[tsv::exists net sink] ? [tsv::get net sink] : -1}] 16777216
puts "16 MB from the host: [expr {$t1 - $t0}] ms, to the host: [expr {[clock milliseconds] - $t1}] ms"
check "net: a refused port" [run $vm {/bin/busybox nc 10.0.2.2 1 < /dev/null; echo $?}] "1\n"
thread::release $srv
set waited 0
while {[llength [set log [ztcl::vm netlog $vm]]] == 0 && $waited < 50} { after 20; incr waited }
after 200
lappend log {*}[ztcl::vm netlog $vm]
check "netlog: the refused name" [expr {[lsearch $log "*event refuse*name example.com*"] >= 0}] 1
check "netlog: a TCP connection and its bytes" [expr {[lsearch $log "*event close proto tcp*in 16777216*"] >= 0}] 1
check "netlog: empty after a take" [ztcl::vm netlog $vm] {}
ztcl::vm delete $vm
check "net: a bad network" [catch {ztcl::vm create {*}$boot -net tap}] 1
# The monitor runs one vCPU: -cpus 2 gives a guest of one CPU.
set vm [ztcl::vm create {*}$boot -cpus 2]
ztcl::vm start $vm
check "cpus: -cpus 2 gives one CPU" [run $vm {/bin/busybox nproc}] "1
"
ztcl::vm delete $vm
check "net: -allow needs -net nat" [catch {ztcl::vm create {*}$boot -allow 127.0.0.1}] 1
check "net: no netlog with no -net nat" [catch {ztcl::vm netlog [ztcl::vm create {*}$boot]} m] 1

# -allow and -deny: two servers on the host loopback; the list allows
# the first, and the second gets a refusal with rule -4 in netlog.
set srv [thread::create {
    proc acc {ch addr port} { puts -nonewline $ch hello; close $ch }
    thread::wait
}]
set q1 [thread::send $srv {lindex [fconfigure [socket -server acc -myaddr 127.0.0.1 0] -sockname] 2}]
set q2 [thread::send $srv {lindex [fconfigure [socket -server acc -myaddr 127.0.0.1 0] -sockname] 2}]
set vm [ztcl::vm create {*}$boot -net nat -allow [list 127.0.0.1:$q1] -deny {10.0.0.0/8}]
ztcl::vm start $vm
check "allow: a port on the list" [run $vm "/bin/busybox nc 10.0.2.2 $q1 < /dev/null"] hello
check "allow: a port off the list" [run $vm "/bin/busybox nc 10.0.2.2 $q2 < /dev/null; echo \$?"] "1\n"
check "allow: the refusal in netlog" [expr {[lsearch [ztcl::vm netlog $vm] "*event refuse proto tcp*rule -4*"] >= 0}] 1
ztcl::vm delete $vm
thread::release $srv

# -forward: a connection to a host port goes to a listener of the guest.
set probe [socket -server {apply {{c a p} {close $c}}} -myaddr 127.0.0.1 0]
set hp [lindex [fconfigure $probe -sockname] 2]
set vm2 [ztcl::vm create {*}$boot -net nat -forward [list $hp 8081]]
check "forward: a host port in use" [catch {ztcl::vm start $vm2}] 1
ztcl::vm delete $vm2
close $probe
set vm [ztcl::vm create {*}$boot -net nat -forward [list $hp 8080]]
ztcl::vm start $vm
run $vm {(echo hello | /bin/busybox nc -l -p 8080 > /dev/null 2>&1 &)}
set got ""
for {set i 0} {$i < 50 && $got eq ""} {incr i} {
    after 50
    if {[catch {set s [socket 127.0.0.1 $hp]}]} continue
    fconfigure $s -blocking 1
    set got [read $s]
    close $s
}
check "forward: the guest answers on the host port" [string trim $got] hello
ztcl::vm delete $vm
puts done
