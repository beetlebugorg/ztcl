# The checks of the channel slots from C: tests/cext/cxchan.c. The
# script uses no channel command, so the WebAssembly path runs it too.
proc try {args} {
    set code [catch {uplevel 1 $args} msg]
    puts "[lrange $args 0 1] $code:$msg"
}
puts [catch {load $dir/cxchan.so} msg]:$msg
set m [cxchan open]
try cxchan info $m
try cxchan cfg $m
try cxchan cfg $m -translation
try cxchan cfg $m -size
try cxchan cfg $m -nosuch
try cxchan cfg $m -empty 0
try cxchan write $m "one\ntwo\r\nthree\rfour"
try cxchan info $m
try cxchan raw $m
try cxchan flush $m
try cxchan info $m
try cxchan raw $m
try cxchan tell $m
try cxchan seek $m 0
try cxchan gets $m
try cxchan info $m
try cxchan gets $m
try cxchan getsobj $m
try cxchan tell $m
try cxchan read $m
try cxchan eof $m
try cxchan gets $m
try cxchan seek $m 4
try cxchan eof $m
try cxchan read $m 3
try cxchan cfg $m -translation binary
try cxchan read $m
try cxchan seek $m 0
try cxchan cfg $m -translation lf
try cxchan read $m
try cxchan seek $m 0
try cxchan cfg $m -translation cr
try cxchan read $m
try cxchan seek $m 0
try cxchan cfg $m -translation crlf
try cxchan read $m
try cxchan seek $m 0 end
try cxchan cfg $m -translation {auto crlf}
try cxchan cfg $m -translation
try cxchan write $m "\nfive\n"
try cxchan cfg $m -translation {auto lf}
try cxchan flush $m
try cxchan raw $m
# Encodings.
try cxchan seek $m 0 end
try cxchan cfg $m -encoding utf-8
try cxchan write $m "é中"
try cxchan cfg $m -encoding iso8859-1
try cxchan write $m "é中"
try cxchan cfg $m -encoding binary
try cxchan cfg $m -translation
try cxchan wbytes $m "\x01\xff"
try cxchan cfg $m -translation auto
try cxchan cfg $m -encoding utf-8
try cxchan flush $m
try cxchan tell $m
try cxchan seek $m -11 end
try cxchan read $m
try cxchan seek $m -11 end
try cxchan rbytes $m 20
try cxchan seek $m -11 end
try cxchan cfg $m -encoding iso8859-1
try cxchan read $m
try cxchan cfg $m -encoding nosuch
try cxchan cfg $m -encoding utf-8
# Buffering.
try cxchan cfg $m -buffering line
try cxchan cfg $m -buffering
try cxchan seek $m 0 end
try cxchan write $m "a"
try cxchan info $m
try cxchan write $m "b\nc"
try cxchan info $m
try cxchan cfg $m -buffering none
try cxchan write $m "d"
try cxchan info $m
try cxchan cfg $m -buffering full
try cxchan cfg $m -buffersize 10
try cxchan info $m
try cxchan cfg $m -buffering bad
try cxchan cfg $m -blocking 0
try cxchan cfg $m -blocking
try cxchan cfg $m -blocking 1
try cxchan cfg $m -eofchar x
try cxchan cfg $m -eofchar
try cxchan seek $m 0
try cxchan read $m
try cxchan eof $m
try cxchan cfg $m -eofchar {}
# Input that blocks.
try cxchan cfg $m -empty 1
try cxchan seek $m 0 end
try cxchan write $m "\npart"
try cxchan flush $m
try cxchan seek $m -5 end
try cxchan gets $m
try cxchan gets $m
try cxchan blocked $m
try cxchan read $m
try cxchan cfg $m -empty 0
try cxchan gets $m
# Ungets.
try cxchan seek $m 0
try cxchan ungets $m "back\n"
try cxchan gets $m
try cxchan gets $m
try cxchan ungets $m "tail\n" end
try cxchan read $m 10
# A transform.
set n [cxchan open]
try cxchan push $n
try cxchan info $n
try cxchan write $n "Hello, World\nline 2\n"
try cxchan flush $n
try cxchan raw $n
try cxchan seek $n 0
try cxchan pop $n
try cxchan info $n
try cxchan seek $n 0
try cxchan read $n
try cxchan seek $n 0
try cxchan push $n
try cxchan gets $n
try cxchan read $n
try cxchan same $n $n
try cxchan closed
try cxchan close $n
try cxchan closed
try cxchan info $n
# Events.
try cxchan events $m
try cxchan error $m
try cxchan names
try cxchan std
try cxchan close $m
try cxchan closed
try cxchan names
# A read writes the output that waits first, because the type can seek
# (ztcl#2618).
set w [cxchan open]
try cxchan write $w "abcdef"
try cxchan flush $w
try cxchan seek $w 0
try cxchan write $w "XY"
try cxchan raw $w
try cxchan read $w 2
try cxchan raw $w
try cxchan close $w
# A write gives back the input that waits, so it goes to the place of the
# reader, and each kind of read writes the output first.
proc both {args} {
    set w [cxchan open]
    cxchan cfg $w -buffersize 10
    cxchan write $w "abcdef\nghijklmnopqrstuvwxyz\n"
    cxchan flush $w
    cxchan seek $w 0
    foreach c $args {
        puts "$c [catch {cxchan [lindex $c 0] $w {*}[lrange $c 1 end]} msg]:$msg"
        puts [cxchan raw $w]
        puts [cxchan info $w]
    }
    cxchan close $w
}
both {write XY} {rbytes 2} tell
both {write XY} gets tell
both {write XY} getsobj tell
both {read 1} {write XY} {read 1} {read 1} tell {read 12} tell
both {read 1} {write XY} gets tell gets tell
both {read 1} {write XY} {rbytes 1} tell {rbytes 12} tell
both {ungets Q} {write XY} {read 1} {read 2}
both read {write XY} {read 1} eof
both {cfg -blocking 0} {write XY} {read 2}
set r [cxchan open r]
try cxchan info $r
try cxchan cfg $r
try cxchan write $r x
try cxchan close $r
try cxchan info nosuch
