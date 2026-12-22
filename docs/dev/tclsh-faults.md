# Faults of the comparison with tclsh

Random and hand-made scripts ran in ztcl and in tclsh 9.1.0 and 8.6 on Linux on 2026-12-22. A second reader ran each script again and tried to refute it. The cause and the fix are notes from reading, not proofs.

Left: one commit and one test for each fault. The faults of channels and threads that ztcl#2597 lists are not here.

## Channels, files, clock, and encodings

### io-0: read N on a nonblocking channel loops forever and eats all memory when the last character is cut (utf-16, shiftjis and other table encodings)

- Level: both. Confirmed.
- Harm: hang
- Tcl: before / 1 / end
- ztcl: before, then about 11 s at full CPU until the 4 GB cap, and the process ends with exit status 0 and no message. Same with -encoding shiftjis and bytes a\x82
- Second reader: Reproduced at 9.1 and 8.6: prints 'before', runs 11-12 s to the 4 GB cap, exit 0, no message. tclsh 9.1 and 8.6 print 1. No doc or open ticket (#2597 lists other channel faults).
- Cause: src/chan.zig:1086-1093 decodeTable: the while loop raises `want` and decodes again while got.used < raw.len, but a cut last character never lets got.used grow. The silent exit 0 is index 47 (src/cli/main.zig:867-879).
- Fix: Leave the loop when a pass does not raise got.used. Shares the exit-0 cause with 47.

```tcl
lassign [chan pipe] a b; fconfigure $a -blocking 0 -encoding unicode; fconfigure $b -translation binary; puts -nonewline $b abc; flush $b; puts before; puts [string length [read $a 5]]; puts end
```

### io-1: gets drops a blank line: the \n after a complete CR LF at the end of the buffer is thrown away

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: x {} y
- ztcl: x y {}
- Second reader: Reproduced at both levels: tclsh {x {} y}, ztcl {x y {}}.
- Cause: src/chan.zig:2267-2269 readLine: after next passes the LF of the CR LF, `next >= len` is true and auto_cr is set; dropAutoLf (2217-2221) drops the next LF.
- Fix: Set auto_cr only when the LF was not taken (next == e + unit). Own cause.

```tcl
lassign [chan pipe] a b; fconfigure $a -blocking 0 -encoding utf-8; fconfigure $b -translation binary -buffering none; puts -nonewline $b x\r\n; set r [gets $a]; puts -nonewline $b \ny\n; lappend r [gets $a] [gets $a]; puts $r
```

### io-2: CR LF split between two reads gives an extra newline with iso8859-1 and table encodings

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: x {} y
- ztcl: x {} {{} y} (a second newline; same with shiftjis; utf-8 is right). 9.1 on a file a\r\nb\r\nc with shiftjis: read 2, read 1 gives a\n, \n; Tcl a\n, b
- Second reader: Reproduced at both levels with iso8859-1: tclsh {x {} y}, ztcl {x {} {{} y}}.
- Cause: src/chan.zig:2433 cmdRead: auto_cr needs !c.binary, which an iso8859-1 channel fails; readTable sets none.
- Fix: Set auto_cr after each read in auto mode that ends in CR, also for iso8859-1 and in readTable. Same area as 26 and 27.

```tcl
lassign [chan pipe] a b; fconfigure $a -blocking 0 -encoding iso8859-1; fconfigure $b -translation binary -buffering none; puts -nonewline $b x\r; set r [split [read $a] \n]; puts -nonewline $b \ny; lappend r [split [read $a] \n]; puts $r
```

### io-3: open with permissions 0600 makes a file with the wrong mode

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: 0o600
- ztcl: 0o110 (600 decimal and the umask; 0640 gives 0o200): the owner cannot read or write the file
- Second reader: Reproduced at 9.1: tclsh9.1 0o600, ztcl 0o110. 8.6 agrees. io-40.16 fails in the suite record, but no documented difference.
- Cause: src/chan.zig:1596 cmdOpen: int86(argv[3]) reads 0600 as decimal at level 9.1.
- Fix: Read a word of 0 and octal digits as octal for the permissions of open at each level. Own cause.

```tcl
close [open n3 w 0600]; puts [file attributes n3 -permissions]   ;# n3 must not exist
```

### io-4: Integer overflow panics in clock add, scan and format

- Level: both. Confirmed.
- Harm: crash
- Tcl: 9.1: error integer value too large to represent (8.6: a wrapped number)
- ztcl: panic: integer overflow, the process dies. Also: clock add with seconds, minutes, hours, weeks, months, years; clock scan "1 day" -base 9223372036854775807 -gmt 1; 8.6: clock format 9223372036854775807 -timezone EST5EDT
- Second reader: Reproduced: panic integer overflow at 9.1 and 8.6 for clock add with days, weeks, months, years, and clock scan '1 day' -base maxint. tclsh9.1 gives 'integer value too large to represent'. Not reproduced: seconds with base 0 (no panic), and 8.6 clock format maxint -timezone EST5EDT (no panic, another year than tclsh8.6).
- Cause: src/clock.zig:2302, 2306, 2312 subAdd; 275 localToUtc; 107 gregorianToJd: unchecked i64 arithmetic.
- Fix: Checked add and mul with the error 'integer value too large to represent'. Same class as 5 and 6.

```tcl
clock add 0 9223372036854775807 days -gmt 1
```

### io-5: A POSIX time zone name with a long digit run panics

- Level: both. Confirmed.
- Harm: crash
- Tcl: no crash (an error, or a time in ABC)
- ztcl: panic: integer overflow; also ABC5DEF,J99999999999999999999,J1
- Second reader: Reproduced at both levels: panic for the M and the J form. tclsh9.1 and 8.6 format the time in ABC (8.6 gives an error for the J form, no crash).
- Cause: src/clock.zig:345 and 360 parseRule: digits accumulate in an i64 with no limit.
- Fix: Limit the digits and refuse a number out of range. Same class as 4 and 6.

```tcl
clock format 0 -timezone ABC5DEF,M3.99999999999999999999999.1,M4.1.1
```

### io-6: clock scan with %Q panics on a large star date

- Level: both. Confirmed.
- Harm: crash
- Tcl: 9.1: input string does not match supplied format
- ztcl: panic: integer overflow
- Second reader: Reproduced at both levels: panic. tclsh9.1: input string does not match supplied format.
- Cause: src/clock.zig:1177-1184 starSeconds (panic at 1184; called from 1808).
- Fix: Limit the digits of the stardate and use checked arithmetic. Same class as 4 and 5.

```tcl
clock scan "Stardate 9000000000000000000.1" -format %Q -gmt 1
```

### io-7: clock scan -format %Z accepts a zone name and ignores it, so the time is wrong by hours

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 1000028760
- ztcl: 999999960 (same for EST, MST, EDT, CEST, BST, and for %z)
- Second reader: Reproduced at both levels for PST and EST with %Z: tclsh 1000028760, ztcl 999999960. The claim for %z is false: a numeric offset -0800 agrees.
- Cause: src/clock.zig:1839-1860 Scan.apply 'z','Z': a name other than gmt, utc, or one letter sets no offset.
- Fix: Look the name up in the legacy zone table of the free scan; error for an unknown name. Shares the table with 42.

```tcl
clock scan {2001-09-09 01:46 PST} -format {%Y-%m-%d %H:%M %Z} -gmt 1
```

### io-8: zlib stream add returns an empty string in place of the output

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 789c4b4c4a0600024d0127
- ztcl: an empty line; the data comes only from a later get
- Second reader: Reproduced at both levels: tclsh gives 789c4b4c4a0600024d0127, ztcl an empty string.
- Cause: src/zlib.zig:924-925 streamCmd: after feed it returns Value.empty for add as for put.
- Fix: For add, return the data of get after feed. Own cause.

```tcl
set s [zlib stream compress]; puts [binary encode hex [$s add -finalize abc]]
```

### io-9: A child of exec inherits an ignored SIGPIPE

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 1,child killed: write on pipe with no readers
- ztcl: 0, Also exec yes | head -1 gives 'yes: standard output: Broken pipe' in place of a child that dies by the signal; a program that does not check its writes never ends
- Second reader: Reproduced at both levels: tclsh 1 'child killed: write on pipe with no readers', ztcl 0. exec yes | head -1 gives 'yes: standard output: Broken pipe' with CHILDSTATUS. Tcl restores the signals in the child. No doc lists it.
- Cause: src/sys.zig:618-624 ignorePipeSignal (called at src/cli/main.zig:793, 1006, 2436); the child branch before execve at src/proc.zig:930 does not restore SIGPIPE.
- Fix: Set SIGPIPE to SIG_DFL in the child before execve (and for posix_spawn on macOS). Own cause.

```tcl
puts [catch {exec sh -c {kill -PIPE $$}} e],$e
```

### io-10: .. is folded as text, so a path through a missing folder, a file or a symbolic link names the wrong file

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 0,
- ztcl: 1,nope/../one.tcl and more. open nope/../x and file exists a.txt/.. succeed too. With lk a link to d1/sub: file exists lk/../sub is 1 in Tcl and 0 in ztcl, and glob lk/../* lists the current folder
- Second reader: Reproduced at both levels: file exists nope/.. is 1 (tclsh 0), open nope/../x works, file exists a.txt/.. is 1, and with lk -> d1/sub, lk/../sub is 0 (tclsh 1) and glob lk/../* lists the current folder. docs/limits.md:71 says host paths are 'as in tclsh, with symlinks followed'; file.tcl:203 covers only file normalize.
- Cause: src/fsroot.zig:362-371 fold and 953-960: `..` takes the last part off as text also in host mode.
- Fix: In host mode keep the `..` parts in the path given to the system calls. Also the cause of the glob a.txt/.. part of 50.

```tcl
puts [file exists nope/..],[glob -nocomplain nope/../*.tcl]   ;# nope does not exist
```

### io-11: During a background chan copy, gets, read and puts on the busy channels are allowed and take the data

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 1,error reading "file5": device or resource busy / 6
- ztcl: 0,abcdef / 0 (the copy writes nothing)
- Second reader: Reproduced at both levels: tclsh gives the busy error and 6, ztcl gets abcdef and the copy writes 0.
- Cause: src/chan.zig:2935-2936: copying() (478) is checked only in fcopy, not in cmdGets, cmdRead, or writeText.
- Fix: Give EBUSY in gets, read, and puts when copying() is true for that side. Own cause.

```tcl
set f [open zz wb]; puts -nonewline $f abcdef; close $f; set i [open zz]; set o [open nn w]; chan copy $i $o -command {set v}; puts [catch {gets $i} e],$e; vwait v; puts $v
```

### io-12: chan copy counts bytes of the input, not characters

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 11
- ztcl: 12; a UTF-8 text of 5 characters to a shiftjis file gives 9, Tcl 5
- Second reader: Reproduced at both levels: tclsh 11, ztcl 12.
- Cause: src/chan.zig:3015 copyData: total adds r.used or chunk.len (raw bytes) in each branch but the one with -size at level 9.
- Fix: Count the characters of the decoded text; bytes only when both sides are binary. Same function as 13 and 14.

```tcl
set f [open a wb]; puts -nonewline $f abc\ndef\r\nghi; close $f; set i [open a]; set o [open b w]; puts [chan copy $i $o]
```

### io-13: chan copy at level 8.6 between a UTF-8 channel and a binary channel corrupts the text

- Level: 8.6. Confirmed.
- Harm: wrong-value
- Tcl: e38182
- ztcl: 42; the other way, binary input to a utf-8 output, ztcl writes c3a3c281c282 and Tcl e38182
- Second reader: Reproduced at 8.6: tclsh8.6 e38182, ztcl 42. At 9.1 both give EILSEQ.
- Cause: src/chan.zig:3015 copyData: the rule for a binary side applies only with from.enc or to.enc set; utf-8 has enc == null and goes to writeText, which truncates.
- Fix: Apply the 8.6 rule when one side is utf-8 and the other is binary. Same function as 12 and 14.

```tcl
set f [open u wb]; puts -nonewline $f \xe3\x81\x82; close $f; set i [open u]; fconfigure $i -encoding utf-8; set o [open b w]; fconfigure $o -translation binary; chan copy $i $o; close $o; set f [open b rb]; puts [binary encode hex [read $f]]
```

### io-14: chan copy loses the text before an invalid byte

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: the good text before the byte is written (run with \u3042\n\u3044\xff!: e381820ae38184)
- ztcl: 0, the output is empty
- Second reader: Reproduced at 9.1: output size 2 in tclsh9.1 (ab), 0 in ztcl. 8.6 agrees (4).
- Cause: src/chan.zig:3015 copyData: the error of decode or decodeTable goes up before the text before the bad byte is written.
- Fix: Write the text before the invalid byte, then give the error. Same function as 12 and 13.

```tcl
set f [open u wb]; puts -nonewline $f ab\xff!; close $f; set i [open u]; fconfigure $i -encoding utf-8; set o [open b w]; catch {chan copy $i $o}; close $o; puts [file size b]
```

### io-15: A strict iso8859-1 file channel writes ? for a character that it cannot encode, with no error

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: error writing: invalid or incomplete multibyte or wide character (EILSEQ)
- ztcl: no error, the file has ?
- Second reader: Reproduced at 9.1 with LANG unset: tclsh9.1 EILSEQ, ztcl no error. It is wider than reported: an explicit -encoding iso8859-1 with no -profile also writes ?, while fconfigure -profile says strict. Commit 355c7ef5 made it on purpose and a unit test in src/tests.zig expects 0; no doc lists it as a difference. The owner must decide.
- Cause: src/chan.zig:1386 writeBytes: strict9 is false when enc_name is set and the script gave no -profile.
- Fix: Use the default profile strict for iso8859-1 too, and change the test of 355c7ef5; or list the difference in docs/reference/chan.tcl. Own cause.

```tcl
set f [open zz w]; puts $f \u3042; close $f   ;# LANG unset: system encoding iso8859-1
```

### io-16: Pipes, sockets and reflected channels ignore the system encoding

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: iso8859-1,iso8859-1
- ztcl: utf-8,iso8859-1. The same for chan pipe, socket, chan create, and stdin. open |... writes c3a9 for \u00e9 where Tcl writes e9; exec also passes an argument \u00e9 as c3 a9
- Second reader: Reproduced at both levels with LANG unset: tclsh iso8859-1 for open |cat, chan pipe, and stdin; ztcl utf-8. open |cat writes c3a9 for U+00E9 (tclsh e9). exec printf with the argument é gives c3a9 at 9.1 only. docs/reference/encoding.tcl:189 names only a new file channel.
- Cause: src/chan.zig:1631: only the open of a file calls setEncoding with sys_encoding; adopt (pipes, sockets) and src/chanrefl.zig create do not.
- Fix: Set the system encoding in adopt, in chanrefl create, and for stdin; encode the arguments of exec. Own cause.

```tcl
puts [fconfigure [open "|cat"] -encoding],[encoding system]   ;# LANG unset
```

### io-17: A new socket writes lf, not crlf, and says {auto lf}

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: auto crlf
- ztcl: auto lf
- Second reader: Reproduced at both levels for the client and the accepted socket: tclsh {auto crlf}, ztcl {auto lf}.
- Cause: src/chan.zig adopt: output stays lf for a socket; only fconfigure -translation auto (2846) gives crlf.
- Fix: Set output = .crlf where kind becomes .socket. Own cause.

```tcl
set S [socket -server {apply {{c h p} {set ::c $c}}} -myaddr 127.0.0.1 0]; set k [socket 127.0.0.1 [lindex [fconfigure $S -sockname] 2]]; vwait c; puts [fconfigure $k -translation]
```

### io-18: UTF-16BE, UTF-32, UCS-2 and CESU-8 are not known as a channel encoding

- Level: 9.1. Confirmed.
- Harm: wrong-error
- Tcl: no error
- ztcl: unknown encoding "utf-16be"; also cesu-8, ucs-2, ucs-2be, ucs-2le, utf-32, utf-32be, utf-32le. encoding convertto knows them
- Second reader: Reproduced at 9.1: utf-16be, cesu-8, ucs-2, ucs-2be, ucs-2le, utf-32, utf-32be, utf-32le are refused; tclsh9.1 takes each.
- Cause: src/enc.zig:925-927 forChannel: only unicode, utf-16, utf-16le map to .utf16.
- Fix: Add the forms of encuni.zig as channel encodings. Own cause.

```tcl
set f [open zz w]; fconfigure $f -encoding utf-16be
```

### io-19: A strict utf-8 or utf-16 channel writes a lone surrogate

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: error EILSEQ
- ztcl: no error, the file has ED A0 80; -profile replace also writes ED A0 80 where Tcl writes EF BF BD
- Second reader: Reproduced at 9.1 for utf-8 and utf-16: tclsh9.1 EILSEQ, ztcl no error; -profile replace writes eda080 (tclsh efbfbd).
- Cause: src/chan.zig:1378-1386 writeBytes (no surrogate check for utf-8) and src/enc.zig fromUtf .utf16.
- Fix: Check surrogates by the profile in both paths. Same class as 22 and 23.

```tcl
set f [open zz w]; fconfigure $f -encoding utf-8; puts $f abc\ud800def
```

### io-20: A strict utf-16 channel accepts an odd last byte and a lone surrogate

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: error EILSEQ
- ztcl: a and U+FFFD; a lone surrogate comes back as it is
- Second reader: Reproduced at 9.1: odd last byte gives 'a' and U+FFFD, a lone surrogate is read with no error; tclsh9.1 EILSEQ for both.
- Cause: src/enc.zig toUtf .utf16 (about 948-973): never sets st.fail, ignores st.profile.
- Fix: Set st.fail for strict; U+FFFD only for replace. Own cause.

```tcl
set f [open zz wb]; puts -nonewline $f a\0b; close $f; set f [open zz]; fconfigure $f -encoding utf-16le; read $f
```

### io-21: encoding convertfrom -profile tcl8 maps bytes 0x80 to 0x9F to C1 controls for table encodings

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: 8364 (U+20AC)
- ztcl: 128 (U+0080); also cp932, big5, euc-jp, tis-620 and more, and on a channel with -profile tcl8
- Second reader: Reproduced at 9.1: shiftjis, cp932, big5, euc-jp, tis-620 give 128, tclsh9.1 8364; also on a channel with -profile tcl8.
- Cause: src/enc.zig:979 and 991 toUtf .table: ch = b.
- Fix: Use encuni.tcl8Byte(b) at level 9. Own cause.

```tcl
scan [encoding convertfrom -profile tcl8 shiftjis \x80] %c
```

### io-22: encoding convertto utf-8 with -profile replace keeps a surrogate

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: efbfbd
- ztcl: eda080
- Second reader: Reproduced at 9.1: tclsh9.1 efbfbd, ztcl eda080.
- Cause: src/enc.zig:278-286 encode, utf-8: only strict looks at surrogates.
- Fix: Write U+FFFD for each surrogate with replace. Same branch as 23, same class as 19.

```tcl
binary encode hex [encoding convertto -profile replace utf-8 \ud800]
```

### io-23: encoding convertto -failindex utf-8 loses the converted start

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: a (fi is 1)
- ztcl: empty string (fi is 1)
- Second reader: Reproduced at 9.1: tclsh9.1 {a 1}, ztcl {{} 1}.
- Cause: src/enc.zig:284: returns text[0..0].
- Fix: Return the text up to the byte offset of the surrogate. Same branch as 22.

```tcl
encoding convertto -failindex fi utf-8 a\ud800
```

### io-24: CESU-8 decodes overlong forms

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: two U+FFFD
- ztcl: w
- Second reader: Reproduced at 9.1: tclsh9.1 two U+FFFD, ztcl 'w'.
- Cause: src/encuni.zig:111-121 nextChar and decodeCesu (about 261): overlong forms pass.
- Fix: Refuse a two-byte form below 0x80 (but C0 80) and a three-byte form below 0x800. Own cause.

```tcl
encoding convertfrom -profile replace cesu-8 \xc1\xb7
```

### io-25: -translation binary with -profile tcl8 or replace writes the low byte of a wide character

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: a?
- ztcl: aB
- Second reader: Reproduced at 9.1: tclsh9.1 'a?', ztcl 'aB'.
- Cause: src/chan.zig:1386-1427 writeBytes: a wide character on a binary channel with a profile other than strict goes out as its low byte.
- Fix: Write ? at level 9 when the profile is not strict. Same function as 15.

```tcl
set f [open zz w]; fconfigure $f -translation binary -profile replace; puts -nonewline $f a\u3042; close $f; set f [open zz rb]; puts [read $f]
```

### io-26: read of CR LF by count takes the LF at once: tell and seek current differ

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 2 / 2
- ztcl: 3 / 1
- Second reader: Reproduced at both levels: tclsh {2 2}, ztcl {3 1}. Low harm: only tell and seek 0 current show it; the text of the reads is the same without the seek.
- Cause: src/chan.zig charSpan (about 2313): CR LF is one unit in auto mode.
- Fix: End the span after the CR and set auto_cr. Same area as 2 and 27.

```tcl
set f [open zz wb]; puts -nonewline $f a\r\nb; close $f; set f [open zz]; read $f 2; puts [tell $f]; seek $f 0 current; puts [string length [read $f]]
```

### io-27: A nonblocking read with -translation crlf returns a CR whose LF has not come

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: x Ny
- ztcl: xR Ny
- Second reader: Reproduced at both levels: tclsh {x Ny}, ztcl {xR Ny}.
- Cause: src/chan.zig:2412-2428 cmdRead: only a cut UTF-8 character is held back, not a last CR in the mode crlf; readTable the same.
- Fix: Keep a last CR in the buffer when input is .crlf and the end of file has not come. Same area as 2 and 26.

```tcl
lassign [chan pipe] a b; fconfigure $a -blocking 0 -translation crlf; fconfigure $b -translation binary; puts -nonewline $b x\r; flush $b; set r [list [read $a]]; puts -nonewline $b \ny; flush $b; lappend r [read $a]; puts [string map {\r R \n N} $r]
```

### io-28: chan truncate keeps the read-ahead, so gets returns data that is cut off

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: d
- ztcl: defghi
- Second reader: Reproduced: tclsh 'd', ztcl 'defghi'. It differs at 8.6 too, not only at 9.1.
- Cause: src/chan.zig chanTruncate (about 3409-3419): flushOut, no dropReadAhead (1296).
- Fix: Call dropReadAhead before the truncate. Own cause; the level is both.

```tcl
set f [open zz wb]; puts -nonewline $f abc\ndefghi\njkl\n; close $f; set f [open zz r+]; gets $f; chan truncate $f 5; puts [gets $f]
```

### io-29: The gzip header of -headerVar, -header and stream header has a false crc and type

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: crc 1 os 0 size 1 type text
- ztcl: crc 3904355907 os 0 size 1 time 0 type binary (crc is the CRC-32 of the data, type is always binary)
- Second reader: Reproduced at both levels: tclsh crc 1, type text, no time when 0; ztcl gives the CRC-32 of the data, type binary, time 0. zlib stream gunzip header gives an empty dict (tclsh a dict). docs/reference/zlib.tcl:143 lists the keys, not these values.
- Cause: src/zlib.zig:516 gunzip: the header dict is built from the data CRC and a constant type.
- Fix: Read FHCRC and FTEXT of the flag byte, leave time out when 0, and fill the header of a stream. Own cause.

```tcl
zlib gunzip [zlib gzip a -header {type text crc 1}] -headerVar h; puts [lsort -stride 2 $h]
```

### io-30: zlib takes characters above U+00FF with no error

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: 1,expected code point values below 0xff but value at byte offset 1 was 0x100
- ztcl: 0,1027557401; zlib compress \u3042 packs the low byte (data loss)
- Second reader: Reproduced at 9.1: tclsh9.1 gives the error with TCL VALUE BYTES, ztcl gives 1027557401, and zlib compress of U+3042 packs the low byte. 8.6 agrees.
- Cause: src/zlib.zig:210-213 bytesOf: toBytes truncates at each level.
- Fix: At level 9 fail with TCL VALUE BYTES for a character above 0xFF. Own cause.

```tcl
puts [catch {zlib crc32 a\u0100} e],$e
```

### io-31: zlib push does not check the direction of the channel

- Level: both. Confirmed.
- Harm: wrong-error
- Tcl: 1 (decompression may only be applied to readable channels)
- ztcl: 0; zlib push gzip on a read-only channel also succeeds, and zlib push gzip -dictionary is accepted
- Second reader: Reproduced at both levels: gunzip on a write-only channel and gzip on a read-only channel succeed, and gzip -dictionary is taken; tclsh gives an error for each.
- Cause: src/zlib.zig pushCmd (about 1112-1139): no check of the direction; -dictionary accepted for gzip.
- Fix: Check readable and writable for the mode; refuse -dictionary for gzip and gunzip. Own cause.

```tcl
puts [catch {set f [open zz w]; zlib push gunzip $f} e]
```

### io-32: glob with no wildcard does not find a dangling symbolic link

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: lnk
- ztcl: empty (glob lnk* finds it)
- Second reader: Reproduced at both levels: glob lnk and glob -types l lnk are empty, tclsh gives lnk; glob lnk* finds it.
- Cause: src/filecmd.zig:1555-1562 globWalk: the literal path is checked with a stat that follows the link.
- Fix: Use lstat for the last name of the literal run. Same class as 34.

```tcl
exec ln -s nowhere lnk; puts [glob -nocomplain lnk]
```

### io-33: glob -directory {} finds nothing

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: a.txt
- ztcl: empty (8.6 with no -nocomplain: an error)
- Second reader: Reproduced at both levels: empty at 9.1 and an error at 8.6; tclsh a.txt. -tails too.
- Cause: src/filecmd.zig:1689 and 1705: an empty -directory makes the path /pattern.
- Fix: Take an empty -directory as the current folder. Own cause.

```tcl
close [open a.txt w]; puts [glob -nocomplain -directory {} *.txt]
```

### io-34: file copy of a dangling symbolic link fails

- Level: both. Confirmed.
- Harm: wrong-error
- Tcl: link
- ztcl: no such file or directory
- Second reader: Reproduced at both levels: file copy and also file rename of a dangling link fail with ENOENT; tclsh copies and renames the link.
- Cause: src/filecmd.zig:610 renameOrCopy: the source is looked up with stat before isLinkName and copyLinkOne (587).
- Fix: Test isLinkName(source) (lstat) before the stat, for copy and rename. Same class as 32.

```tcl
exec ln -s nowhere lk; file copy lk lk2; puts [file type lk2]
```

### io-35: A local time in a DST gap is resolved to the wrong side for zones at or east of Greenwich

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 1711843200
- ztcl: 1711846800; clock scan {2024-03-31 01:30} with -validate 0, :Pacific/Apia 2011-12-30 and CET-1CEST differ too
- Second reader: Reproduced at both levels for clock add: tclsh 1711843200, ztcl 1711846800. clock scan of 01:30 in the gap differs at 8.6 only; 9.1 agrees.
- Cause: src/clock.zig:273-281 localToUtc: in a gap it falls back to the first guess `a`.
- Fix: Take the offset in force at UTC = local time first, as ConvertLocalToUTC of Tcl. Own cause.

```tcl
clock add 1711674000 2 days -timezone :Europe/London
```

### io-36: clock scan -format does not take a missing month and day from the base

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: 168307200
- ztcl: 157766400; also %m, %y, %b, %C, %g, %G and {%Y %m}
- Second reader: Reproduced at 9.1 for %Y and %m: tclsh9.1 168307200 (month and day of the base), ztcl 157766400. 8.6 agrees with ztcl.
- Cause: src/clock.zig:2026-2029 subScan: month 1 and day 1 when a year was read.
- Fix: At level 9.1 take the missing month and day from the base. Own cause.

```tcl
clock scan 1975 -format %Y -base 200000000 -gmt 1
```

### io-37: clock scan takes the base date in the wrong zone when the input has %z

- Level: 8.6. Confirmed.
- Harm: wrong-value
- Tcl: 200021400
- ztcl: 199935000 (one day less)
- Second reader: Reproduced at 8.6: tclsh8.6 200021400, ztcl 199935000. 9.1 agrees.
- Cause: src/clock.zig subScan (1985-2040): baseFields uses the zone of the options, not the scanned offset.
- Fix: At level 8.6 use the scanned offset for the base date. Own cause.

```tcl
clock scan {07:00 +0530} -format {%H:%M %z} -base 200000000 -gmt 1
```

### io-38: clock uses 1582 for the change to the Gregorian calendar, Tcl 9.1.0 uses 1752

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: 1700-11-23
- ztcl: 1700-12-04 (docs/reference/clock.tcl states 1582, so check the intent)
- Second reader: Reproduced at 9.1: tclsh9.1 1700-11-23 for the default, C, system, and it locales; ztcl 1700-12-04. 8.6 agrees. docs/reference/clock.tcl:26 and 154 state 1582 for the root locale but do not list it as a difference from 9.1.
- Cause: src/clock.zig:768 root_keys GREGORIAN_CHANGE_DATE 2299161 and 838 changeDate.
- Fix: Use 2361222 for format, scan, and add at level 9.1, or add a `difference` to docs/reference/clock.tcl. The owner must decide. Own cause.

```tcl
clock format -8491200748 -gmt 1 -format %Y-%m-%d
```

### io-39: %O fields lose the leading zero

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 01
- ztcl: 1
- Second reader: Reproduced at both levels: tclsh 01, ztcl 1.
- Cause: src/clock.zig:755-769 root_keys has no LOCALE_NUMERALS; the numeral code at 876 falls back to a plain number.
- Fix: Add the numerals 00 to 99 to the root locale. Own cause.

```tcl
clock format 0 -format %Om -gmt 1
```

### io-40: %p with no hour adds 12 hours

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: 157852800
- ztcl: 157896000
- Second reader: Reproduced at 9.1: tclsh9.1 157852800, ztcl 157896000. 8.6 agrees with ztcl.
- Cause: src/clock.zig:2033-2039 subScan: f.pm with no hour sets h = 0 + 12.
- Fix: At level 9.1 use the meridian only when an hour field was read. Own cause.

```tcl
clock scan {1975-01-02 PM} -format {%Y-%m-%d %p} -gmt 1
```

### io-41: clock scan rejects hour 0 with am or pm

- Level: 9.1. Confirmed.
- Harm: wrong-error
- Tcl: a time, no error
- ztcl: error invalid time (hour); also free scan "0:30 am" and {17 05 PM} with {%H %I %p}
- Second reader: Reproduced at 9.1: {0:40 PM} with %I gives 45600 in tclsh9.1 and the error 'invalid time (hour)' in ztcl; the free scan '0:30 am' the same (tclsh9.1 1800).
- Cause: src/clock.zig:2095-2098 validFields: h < 1 for the 12-hour field, and pm with an hour above 12.
- Fix: Accept 0 in the 12-hour field at level 9.1, and check only the hour field in use. Own cause.

```tcl
clock scan {0:40 PM} -format {%I:%M %p} -gmt 1 -base 0
```

### io-42: Legacy zone names are not valid for -timezone

- Level: 9.1. Confirmed.
- Harm: wrong-error
- Tcl: 17:46:40
- ztcl: error time zone "PST" not found; also gmt, utc, est, CEST, BST, EDT, Z
- Second reader: Reproduced at 9.1: tclsh9.1 17:46:40 for -timezone PST, ztcl 'time zone "PST" not found'. tclsh8.6 also gives an error, so only 9.1.
- Cause: src/clock.zig:608-650 findZone: no table of the legacy names.
- Fix: Look up the legacy table of the free scan in findZone at level 9.1. Shares the table with 7.

```tcl
clock format 1000000000 -timezone PST -format %H:%M:%S
```

### io-43: clock scan -format accepts fields that are too short and separators that are absent

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: error: input string does not match supplied format (each)
- ztcl: a time for each
- Second reader: Reproduced: '100' with %Y and '05:00 +5' with %z give a time at both levels where tclsh gives an error. '1975-01-02x' with %nx differs at 8.6 only; 9.1 agrees.
- Cause: src/clock.zig num() (about 1518): no minimum of digits; 290-325 parseOffset takes 1 to 5 digits; 1608-1625 and 1697: white space of the format is optional.
- Fix: Require 4 digits for %Y and %G, 2 or 4 for an offset; at 8.6 one space for %n, %t, and a space. Own cause.

```tcl
clock scan 100 -format %Y -gmt 1; clock scan {05:00 +5} -format {%H:%M %z} -gmt 1; clock scan 1975-01-02x -format %Y-%m-%d%nx -gmt 1
```

### io-44: clock scan does not split digits between fields at level 8.6

- Level: 8.6. Confirmed.
- Harm: wrong-error
- Tcl: 199958526
- ztcl: error input string does not match supplied format; also 197512 with %Y%m%d
- Second reader: Reproduced at 8.6: 0826 with %H%M%S gives 199958526 and 197512 with %Y%m%d gives 157852800 in tclsh8.6; ztcl gives an error. 9.1 agrees.
- Cause: src/clock.zig:1651: lookAhead (1430) runs only for 9.1.
- Fix: Give each field its minimum of digits at level 8.6 too. Own cause.

```tcl
clock scan 0826 -format %H%M%S -base 200000000 -gmt 1
```

### io-45: clock scan does not take prefixes of AM, PM, day and month names

- Level: both. Confirmed.
- Harm: wrong-error
- Tcl: a time
- ztcl: error input string does not match supplied format; 8.6 also Monda for %A and Febru for %B
- Second reader: Reproduced: {12 P} with %I %p gives 43200 in tclsh at both levels, an error in ztcl. Monda for %A and Febru for %B differ at 8.6 only.
- Cause: src/clock.zig:1751-1762 and word(): only the full text matches.
- Fix: Match a unique prefix as Tcl does (names: 8.6 only). Own cause.

```tcl
clock scan {12 P} -format {%I %p} -gmt 1 -base 0
```

### io-46: The free clock scan of 9.1 rejects and accepts other forms than Tcl

- Level: 9.1. Confirmed.
- Harm: wrong-error
- Tcl: 157852800
- ztcl: syntax error. ztcl accepts day, a day, T03:04, {2 Jan last day}, {19750102 +0100}, which Tcl rejects; {+0100 12:00} gives 199969200 and Tcl 199936800. 8.6: +5 gives 199982000 and Tcl 199999700
- Second reader: Reproduced at 9.1: {19750102 GMT} is a syntax error in ztcl; day, {a day}, T03:04, {2 Jan last day}, {19750102 +0100} are accepted where tclsh9.1 gives an error; {+0100 12:00} gives 199969200 (tclsh9.1 199936800). At 8.6: +5 gives 199982000 (tclsh8.6 199999700).
- Cause: src/clockfree.zig Parser.item (about 366): not read line by line; the grammar differs from tclGetDate.y of 9.1.
- Fix: Compare the grammar with tclGetDate.y of 9.1 case by case. Several small causes in one file.

```tcl
clock scan {19750102 GMT} -gmt 1
```

### io-47: ztcl ends with exit status 0 and no message when it runs out of memory

- Level: both. Confirmed.
- Harm: wrong-error
- Tcl: message 'unable to alloc' on stderr, and the script stops with a failure
- ztcl: no output, exit status 0, so a caller sees a success
- Second reader: Reproduced with ulimit -v 4000000 in --tclsh mode: no output, exit 0. Without --tclsh ztcl prints 'q2.tcl:0: OutOfMemory' and exits 1. tclsh9.1 catches the error and goes on. The memory limit itself is not the fault; the status 0 is.
- Cause: src/cli/main.zig:867-879 tclshError: an error other than TclError (OutOfMemory) falls to leave(it, 0) with no message; called from 860 and 864.
- Fix: In tclshError print the error name and leave with 1. Also the cause of the silent exit 0 of index 0.

```tcl
proc f {} {set l {}; while 1 {lappend l [string repeat x 100000000]}}; puts [catch f e]; puts after   ;# with ulimit -v 4000000
```

### io-48: utf-16 channel with -eofchar stops at a byte that is not on a unit border

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: 3 (all characters)
- ztcl: stops at the byte 0x61
- Second reader: Reproduced at 9.1: tclsh9.1 3, ztcl 1. Tcl tests the eof character on the decoded text.
- Cause: src/chan.zig:1024-1030 cutAtEof: indexOfScalarPos on the raw bytes.
- Fix: For utf-16 (and other multi-byte encodings) match the eof character on a unit border. Own cause.

```tcl
set f [open zz wb]; puts -nonewline $f \r\0a\nb\0; close $f; set f [open zz]; fconfigure $f -encoding utf-16le -eofchar a; puts [string length [read $f]]
```

### io-49: fblocked is 0 after a nonblocking read that took all the data

- Level: both. Confirmed.
- Harm: minor
- Tcl: 1
- ztcl: 0
- Second reader: Reproduced at both levels: tclsh 1, ztcl 0. Low harm.
- Cause: src/chan.zig:2396-2403 cmdRead: the loop stops at a short read and does not set c.blocked.
- Fix: Set c.blocked when a nonblocking read stops short of its count or of the end. Own cause.

```tcl
lassign [chan pipe] a b; fconfigure $a -blocking 0; puts -nonewline $b abc; flush $b; read $a; puts [fblocked $a]
```

### io-50: Small differences of glob and file names

- Level: both. Confirmed.
- Harm: minor
- Tcl: empty / a/b / native / empty
- ztcl: a.txt/.. / a//b / native root / ../ ./
- Second reader: Reproduced at both levels, all four parts: glob a.txt/.. gives a.txt/.., file nativename a//b gives a//b, file system gives {native root}, glob -types hidden */ gives ./ ../. No doc lists them. Low harm.
- Cause: src/filecmd.zig globWalk (about 1570), nativename (about 1021), file system (about 1060); the glob a.txt/.. part is the fold of src/fsroot.zig:362 (index 10).
- Fix: Skip . and .. for a pattern with no leading dot, normalize in nativename, give `native` alone in host mode. One part shares the cause of 10.

```tcl
close [open a.txt w]; puts [glob -nocomplain a.txt/..]; puts [file nativename a//b]; puts [file system a.txt]; puts [glob -nocomplain -types hidden */]
```

### io-51: Small differences of clock format

- Level: both. Confirmed.
- Harm: minor
- Tcl: C.E. / Stardate -277306.0 / CET
- ztcl: AD / Stardate 00306.1 / CEST
- Second reader: Only the %Q part is a fault: tclsh gives a negative stardate for a year before 1946 (Stardate -277306.2), ztcl 00334.2, at both levels. The %EE part is documented (docs/reference/clock.tcl:209: the English texts AD and BC are built in). The CET-1CEST part is not a fault: ztcl applies the POSIX rule in 2100, tclsh stops its table.
- Cause: src/clock.zig:1170-1173 starDate: @max(d.year - 1946, 0).
- Fix: Print the signed year difference in %Q. Drop the other two parts. Own cause.

```tcl
clock format 0 -format %EE -gmt 1 -locale en; clock format -9487990085 -format %Q -gmt 1; clock format [expr {130*31556952+190*86400}] -timezone CET-1CEST -format %Z
```

### io-53: exec and open | give an error code of NONE where Tcl gives TCL OPERATION EXEC

- Level: both. Confirmed.
- Harm: minor
- Tcl: TCL OPERATION EXEC PIPESYNTAX
- ztcl: NONE; the same for a last word > < << 2>, a channel not open for writing, and zlib level and buffer size (TCL VALUE COMPRESSIONLEVEL, BUFFERSIZE)
- Second reader: Reproduced at both levels: -errorcode NONE where tclsh gives TCL OPERATION EXEC PIPESYNTAX, SYNTAX, BADCHAN, and TCL VALUE COMPRESSIONLEVEL and BUFFERSIZE. docs/reference/exec.tcl:46 lists only the code of a bad option; issue 730 is closed and covers other commands. Low harm.
- Cause: src/proc.zig cmdExec plan errors use it.fail; src/zlib.zig:226 and 232.
- Fix: Use failCode with the code of Tcl. Own cause.

```tcl
catch {exec echo |} m o; puts [dict get $o -errorcode]
```

## Numbers, lists, and dicts

### num-0: lsearch -stride with an empty -index list panics

- Level: 9.1. Confirmed.
- Harm: crash
- Tcl: 0
- ztcl: panic: index out of bounds: index 0, len 0 (process aborts)
- Second reader: Reproduced at 9.1: tclsh9.1 gives 0 (and -1 for an empty list), ztcl aborts with 'panic: index out of bounds: index 0, len 0' at listcmd.zig:416. No doc or open ticket covers it. 8.6 has no -stride, so 9.1 only.
- Cause: src/listcmd.zig:415-416: `if (stride > 1) if (path) |p| { index(it, p[0], stride)` reads p[0] of an empty -index path.
- Fix: Confirmed: take the group index only when p.len > 0 (treat an empty path as no path). Fault 17 has the same cause (an empty -index path is not null).

```tcl
lsearch -stride 2 -index {} {a b} a
```

### num-1: dict update does not unset the variable of a missing key, so an old value is written into the dict

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: a 1
- ztcl: a 1 b 5
- Second reader: Reproduced at 9.1 and 8.6, at top level and in a proc: Tcl gives `a 1`, ztcl `a 1 b 5`. `dict update d b d {}` gives `a 1 b {a 1}` where Tcl has 'can't read "d"'. The manual page says a variable of a missing key is unset. Not documented, no ticket.
- Cause: src/dict.zig:983-985: `if (try lookup(...)) |at| try it.setVar(...)` has no else branch, so the variable keeps its old value and writeBack (989) stores it.
- Fix: Confirmed: unset the variable when the key is missing, before the body runs.

```tcl
set d {a 1}; set x 5; dict update d b x {}; set d
```

### num-2: scan wraps an integer out of range where Tcl 9.1 clamps it, and %u of a negative integer has 32 bits

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: -2147483648
- ztcl: 2147483647
- Second reader: Reproduced at 9.1 only (8.6 agrees): `scan -2147483649 %d` Tcl -2147483648, ztcl 2147483647; `scan -4294967295 %d` Tcl -2147483648, ztcl 1; `scan 18446744073709551615 %ld` and `scan ffffffffffffffff %lx` Tcl 9223372036854775807, ztcl -1; `scan -9223372036854775809 %ld` Tcl min, ztcl max; `scan -1 %u` Tcl 18446744073709551615, ztcl 4294967295. Positive values up to 4294967295 with %d wrap in both (`scan 4294967295 %d` = -1), so the clamp is only for a negative text below -2^31 and a text above the 64-bit signed range. docs/tcl91.md 'not done' names format, not scan.
- Cause: src/more.zig:1729-1732 (narrow: `fits` tests only the magnitude, then bit-casts the negated low 32 bits; %u widens from u32) and 1747-1752 (the 64-bit branch bit-casts u64 to i64 with no clamp).
- Fix: Corrected: at 9.x, a negative text with magnitude > 2^31 gives minInt(i32); a magnitude that fits u32 with no sign still wraps; for the 64-bit sizes clamp to the i64 range when n > maxInt(i64) (min for a sign); %u of a negative integer gives the 64-bit unsigned form. Keep 8.6 as it is.

```tcl
scan -2147483649 %d
```

### num-3: ldexp of zero gives a number that is not zero

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: 0.0
- ztcl: 1.56575653125701e-294
- Second reader: Reproduced at 9.1: `ldexp(0,100)` Tcl 0.0, ztcl 1.56575653125701e-294; `ldexp(0.0,1085)` Tcl 0.0, ztcl 512.0. ldexp of zero is zero by C99. No doc, no ticket. Not in 8.6.
- Cause: src/math9.zig:272-276 cmdLdexp passes x = 0 to std.math.ldexp, which gives a wrong result for zero.
- Fix: Confirmed: return x for 0, an infinity, or NaN before std.math.ldexp.

```tcl
expr {ldexp(0,100)}
```

### num-4: acosh of a large negative number gives a value in place of a domain error

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: error: domain error: argument not in valid range
- ztcl: a number, -5.9748...
- Second reader: Reproduced at 9.1: Tcl gives 'domain error: argument not in valid range' (ARITH DOMAIN) for both arguments, ztcl gives -5.974823291587345 and 5.065601459353773. acosh has the domain x >= 1.
- Cause: src/math9.zig:150-152: acosh calls std.math.acosh with no test of x < 1.
- Fix: Confirmed: return NaN when x < 1, so the common check gives the domain error.

```tcl
expr {acosh(-29152.656918928333)}
```

### num-5: log10 of a subnormal number is wrong from about the 11th digit

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: -310.0
- ztcl: -309.9999999626766
- Second reader: Reproduced at both levels: Tcl -310.0 (the exact value, same as glibc), ztcl -309.9999999626766. `log(1e-310)` and `log10(5e-324)` agree, so only log10 of a subnormal with a nonzero low word is wrong.
- Cause: src/libm/libm.zig:647-649 and 660: after `x *= 0x1.0p54` only hx is loaded again; line 660 `ix = (hx << 32) | (ix & 0xFFFFFFFF)` takes the low word of the number before the scaling.
- Fix: Confirmed: `ix = @bitCast(x)` after the scaling, and hx from it. Check log2 and log1p of the same file for the pattern.

```tcl
expr {log10(1e-310)}
```

### num-6: A list value with one element is accepted as a number when the text of the list is not a number

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: error: cannot use a list as left operand of "+" (8.6: can't use non-numeric string as operand of "+")
- ztcl: 6
- Second reader: Reproduced at both levels: `expr {[list { 5}]+1}` is an error in Tcl and 6 in ztcl. Same for `incr` (6), `format %d` (5), `string repeat a` (aaaaa), and `string is integer` (1 where Tcl has 0). The text of the value is `{ 5}`, which is no number. `[list 5]+1` gives 6 in both, so only an element that needs quoting is wrong. Open ticket 2453 is about speed, not this.
- Cause: src/expr.zig:586-589 numberOf: `while (cur == .list) { if (len != 1) return null; cur = items[0]; }` takes the element with no test that the text of the list equals the text of the element.
- Fix: Confirmed: unwrap only when the element needs no quoting as a list item (else parse the text of the list). Fault 7 uses the same function.

```tcl
expr {[list { 5}]+1}
```

### num-7: expr does not change a one-element list result to its number form

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 16
- ztcl: 0x10
- Second reader: Reproduced at both levels: `expr {[list 0x10]}` Tcl 16, ztcl 0x10; `set l {}; lset l end+1 02; expr {$l}` Tcl 2, ztcl 02; `expr {[list NaN]}` Tcl domain error, ztcl NaN.
- Cause: src/expr.zig:614-617 numberForm: only `.str` goes through numberOf; `else => v` gives a .list back as it is.
- Fix: Confirmed: send a .list of length 1 through numberOf too, with the quoting test of fault 6.

```tcl
expr {[list 0x10]}
```

### num-8: The text of a number literal is lost through ?:, ** and parentheses

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 1
- ztcl: 0
- Second reader: Reproduced at both levels: `(1 ? 0x10 : 2) eq "0x10"` Tcl 1, ztcl 0; `$a**1` with a = 0x10 and `expr {(0x10)}` Tcl 0x10, ztcl 16; at 9.1 only, `$a % 100000000000000000000` Tcl 0x10, ztcl 16 (8.6 gives 16 in both); `(-2147483648) ? (NaN) : (-2147483649)` Tcl NaN, ztcl domain error. Each is a case where Tcl gives the operand value with its text and ztcl gives a new number.
- Cause: src/expr.zig:289-296 literalText puts the text back only on a node that is the literal itself; a literal in parentheses or in a branch of ?: stays a number, and numberForm (618) then also refuses the NaN literal. pow (expr.zig:932) and the big % make a new integer.
- Fix: Corrected: keep the text for a literal in parentheses and in the branches of a ternary (the NaN case too); for x**1, and at 9.x for a % with the dividend as the result, return the operand value. One cause for the four scripts.

```tcl
expr {(1 ? 0x10 : 2) eq "0x10"}
```

### num-9: Unary plus on a NaN literal gives no error

- Level: both. Confirmed.
- Harm: wrong-error
- Tcl: error: cannot use non-numeric floating-point value "NaN" as operand of "+"
- ztcl: 1
- Second reader: Reproduced at both levels: Tcl gives the error 'cannot use non-numeric floating-point value ... as operand of "+"', ztcl gives 1. With no later operator (`expr {+NaN}`) ztcl gives a domain error, so only the message differs there; the fault is the case where the value goes on into another operator and no error comes.
- Cause: src/expr.zig:355-365 unary(): `.double => ... else if (o == .pos) return a` (and the negation) folds the sign into a NaN literal, so the unary operator never runs.
- Fix: Confirmed: do not fold when the double literal is NaN, for + and for -.

```tcl
expr {(+(NaN)) ne 1}
```

### num-12: lsearch -subindices gives no index path with -bisect or with no match

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 1 1
- ztcl: 1
- Second reader: Reproduced at both levels: `lsearch -bisect -subindices -index 1 {{a 1} {b 2}} 2` Tcl `1 1`, ztcl `1`; `lsearch -subindices -index 1 {{a 1} {b 2}} 3` Tcl `-1 1`, ztcl `-1`. With -inline, 9.1 gives `2` and ztcl `b 2` (8.6 gives `b 2` in both, so that part is 9.1 only). The manual page says -subindices gives the full path.
- Cause: src/listcmd.zig:547-552 (the return of -bisect) and 484-485, 554 (the returns of -1) do not use `subindices`; only the match path at about 530-543 does.
- Fix: Confirmed: build the result of -bisect and of no match with the code of a normal match (append the -index path; at 9.x the key for -inline).

```tcl
lsearch -bisect -subindices -index 1 {{a 1} {b 2}} 2
```

### num-13: linsert with the index e or en inserts before the last element

- Level: 8.6. Confirmed.
- Harm: wrong-value
- Tcl: a b X
- ztcl: a X b
- Second reader: Reproduced at 8.6, at top level and in a proc: `linsert {a b} en X` and `e` give `a b X` in Tcl and `a X b` in ztcl. `linsert {a b} en-0 X`, `lindex {a b c} en-1`, and `e-1` are a bad index in Tcl 8.6 and ztcl accepts them. At 9.1 both refuse `en`.
- Cause: src/listcmd.zig:251 spliceOf: `if (std.mem.startsWith(u8, str, "end")) i +|= 1` while the index parse (scalar.parseIndex through listcmd.zig:50) accepts the prefixes e and en at 8.6, also with an offset.
- Fix: Confirmed: take the from-end flag from the parse for the +1, and in the parse refuse a prefix of end that has an offset.

```tcl
linsert {a b} en X
```

### num-14: format has no %a and %A

- Level: 9.1. Confirmed.
- Harm: wrong-error
- Tcl: 0x1.8p+0
- ztcl: error: bad field specifier "a"
- Second reader: Reproduced at 9.1: `format %a 1.5` Tcl 0x1.8p+0, ztcl 'bad field specifier "a"' (also %A). The manual page of format in 9 has %a and %A. docs/dev/tcl9.md:58 records the probe with the decision 'Add.', and docs/tcl91.md 'What is not done' does not list it (it names only the 64-bit changes of format), so no documented difference covers it; no open ticket found.
- Cause: src/format.zig:213: the conversion set "diuxXobcsfeEgG" has no a and A.
- Fix: Confirmed: add %a and %A at level 9.x, or list it in 'What is not done' of docs/tcl91.md.

```tcl
format %a 1.5
```

### num-15: lsearch -regexp does not check the pattern when no element is compared

- Level: both. Confirmed.
- Harm: wrong-error
- Tcl: error: cannot compile regular expression pattern: parentheses () not balanced
- ztcl: -1
- Second reader: Reproduced at both levels: Tcl gives 'cannot compile regular expression pattern: parentheses () not balanced' (REGEXP REG_EPAREN), ztcl -1.
- Cause: src/listcmd.zig:491-497: the pattern goes to regex.matches only in the loop over the elements, which does not run for an empty list or a start past the end.
- Fix: Confirmed: compile the pattern once before the loop and before each early return.

```tcl
lsearch -regexp {} (
```

### num-16: lsearch reads a typed pattern before it checks -start past the end

- Level: both. Confirmed.
- Harm: wrong-error
- Tcl: -1
- ztcl: error: expected integer but got "abc"
- Second reader: Reproduced at both levels: Tcl -1, ztcl 'expected integer but got "abc"'. Tcl returns for a start past the end before it converts the pattern.
- Cause: src/listcmd.zig:425-426 read want_i and want_f before the -start code at 427-433.
- Fix: Confirmed: compute the start first and return the no-match result when it is at or past the end, then read the typed pattern.

```tcl
lsearch -integer -exact -start 5 {1 2} abc
```

### num-17: lsearch -subindices accepts an empty -index

- Level: both. Confirmed.
- Harm: wrong-error
- Tcl: error: -subindices cannot be used without -index option
- ztcl: -1
- Second reader: Reproduced at both levels: Tcl gives '-subindices cannot be used without -index option' (TCL OPERATION LSEARCH BAD_OPTION_MIX), ztcl -1.
- Cause: src/listcmd.zig:408: `if (subindices and path == null)`; `-index {}` gives a path of length 0, not null. That line also has no error code.
- Fix: Confirmed: refuse a path of length 0 too. Same cause as fault 0: make an empty -index path null where the option is parsed, which fixes both.

```tcl
lsearch -subindices -index {} {{a 1} {b 2}} 3
```

### num-18: lsort -stride checks the group index of an empty list

- Level: both. Confirmed.
- Harm: wrong-error
- Tcl: empty string
- ztcl: error: when used with "-stride", the leading "-index" value must be within the group
- Second reader: Reproduced at both levels (ztcl has -stride of lsort at 8.6 as Tcl does): Tcl gives an empty string, ztcl the error 'when used with "-stride", the leading "-index" value must be within the group'.
- Cause: src/more.zig:568-574: the check of idx[0] against the stride runs with no test that the list has elements.
- Fix: Confirmed: return the empty list (after the stride and length checks) before the check of the index.

```tcl
lsort -stride 2 -index 2 {}
```

### num-19: string range does not read a bad last index when the first is end+1

- Level: 9.1. Confirmed.
- Harm: wrong-error
- Tcl: error: bad index "foo": must be integer?[+-]integer? or end?[+-]integer?
- ztcl: empty string
- Second reader: Reproduced at 9.1, at top level and in a proc: Tcl gives 'bad index "foo"' (TCL VALUE INDEX), ztcl an empty string. At 8.6 both give an empty string, as the comment (#1610) says.
- Cause: src/stringcmd.zig:674-677: the early return for a first index of end+N has no test of the level.
- Fix: Confirmed: use the early return only when !it.tcl9().

```tcl
string range abcdef end+1 foo
```

### num-20: lgamma loses digits near 1 and 2

- Level: 9.1. Confirmed.
- Harm: minor
- Tcl: -5.334282684674405e-10
- ztcl: -5.334283016724095e-10
- Second reader: Reproduced at 9.1: `lgamma(1.0000000009241403)` Tcl -5.334282684674405e-10, ztcl -5.334283016724095e-10. An exact evaluation (mpmath, 30 digits) gives -5.3342826846744049e-10, so Tcl is right and ztcl has a relative error of 6e-8. `lgamma(1.25)`: Tcl -0.09827183642181316 (exact ...13161), ztcl ...1270. Low harm.
- Cause: src/math9.zig:196-198: lgamma calls std.math.lgamma(f64, x), which loses digits near the roots 1 and 2.
- Fix: Confirmed: an lgamma_r with the polynomials around 1 and 2 (the FreeBSD/musl form, MIT/BSD) in src/libm.

```tcl
expr {lgamma(1.0000000009241403)}
```

### num-21: dict remove, dict update, lremove, and lreverse rewrite the text of a value that they do not change

- Level: both. Confirmed.
- Harm: minor
- Tcl: a 1 a 2
- ztcl: a 2
- Second reader: Reproduced: `dict remove {a 1 a 2} c` at 9.1 Tcl `a 1 a 2`, ztcl `a 2` (8.6 gives `a 2` in both); `set d {a 1 a 2}; dict update d c v {}; set d` Tcl `a 1 a 2` at both levels, ztcl `a 2`; at 9.1 `lremove {a b}` Tcl `a b`, ztcl `a b`, and `lreverse {{a}}` Tcl `{a}`, ztcl `a`. The value differs as a string, so a script can see it; low harm. Not documented.
- Cause: src/dict.zig:891-897 (dict remove always goes through applyEdits on pairs()), src/dict.zig:798-812 writeBack (dict update writes with no edit), src/tcl9.zig:641 cmdLremove, src/listcmd.zig:228 cmdLreverse: each makes a new list or dict when nothing changes.
- Fix: Confirmed, with the levels: return the argument itself when no key or element goes (dict remove, lremove, lreverse of 0 or 1 element at 9.x only); dict update writes nothing when no edit applies, at both levels.

```tcl
dict remove {a 1 a 2} c
```

### num-23: An integer above 64 bits in lsort -integer and lsearch -integer has another errorCode

- Level: 9.1. Confirmed.
- Harm: minor
- Tcl: ARITH IOVERFLOW {integer value too large to represent}
- ztcl: TCL VALUE NUMBER
- Second reader: Reproduced at 9.1: `lsort -integer {18446744073709551616 3}` Tcl 'integer value too large to represent' with ARITH IOVERFLOW, ztcl 'expected integer but got "18446744073709551616"' with TCL VALUE NUMBER; same for 9223372036854775808, for `lsearch -integer -exact {1 2} 18446744073709551616`, and for a big element of the list. At 8.6 ztcl agrees with Tcl. The code is not NONE and docs/language.md says arithmetic errors have the codes of Tcl, so the documented difference does not cover it. Low harm.
- Cause: src/listcmd.zig:425 and 500 (lsearch) and the key parse of lsort in src/more.zig use it.int (src/interp/convert.zig:93-95, failInt), which at 9.1 gives one error for text that is no number and for an integer above 64 bits; cmds.zig:712 and int86 (convert.zig:102) have the IOVERFLOW form.
- Fix: Confirmed: in these two commands give ARITH IOVERFLOW with 'integer value too large to represent' when bigint.isIntegerText is true for the text, at both levels.

```tcl
catch {lsort -integer {18446744073709551616 3}}; set errorCode
```

## Interpreters, traces, namespaces, and TclOO

### dyn-0: A hidden command that deletes its own interpreter segfaults

- Level: both. Confirmed.
- Harm: crash
- Tcl: 1 (errorcode TCL IDELETE)
- ztcl: Segmentation fault, src/child.zig:1218 in invokeHidden. Also `s hide A; interp invokehidden s A` (Tcl: 0 {}), and a hidden `set` whose write trace deletes s
- Second reader: Reproduced with --allow interp at 9.1 and 8.6: tclsh prints 1, ztcl segfaults in invokeHidden. No doc row or open ticket covers it.
- Cause: src/child.zig:1228 (`defer target.capabilities = caps`) runs after `leave(it, target, s)` at :1243, which frees the doomed child
- Fix: Confirmed: restore target.capabilities before leave(), not in a defer. Own cause.

```tcl
interp create s; interp alias s A {} interp delete s; s eval {proc h {} {A; return R}}; s hide h; puts [catch {s invokehidden h} m]
```

### dyn-1: Calling an import of a finished coroutine segfaults

- Level: both. Confirmed.
- Harm: crash
- Tcl: 1 / invalid command name "c"
- ztcl: Segmentation fault at address 0x0, coro.zig:168 swapAsm. The same crash comes from `interp hide {} c` followed by two `interp invokehidden {} c`
- Second reader: Reproduced at 9.1 and 8.6: tclsh gives 1 / invalid command name "c", ztcl segfaults at address 0 in swapAsm.
- Cause: src/coro.zig:334-343 finish removes only the coroutine's own key; src/coro.zig:405-408 resumeCmd checks c.running but not c.done
- Fix: Confirmed: drop import keys and the hidden entry at finish, and fail in resumeCmd when c.done. The import part shares the shared-delete-routine cause of 3, 8, 9, 10, 40.

```tcl
namespace eval n {namespace export c; proc g {} {yield 1}; coroutine c g}; namespace import n::c; n::c; puts [catch c m]; puts $m
```

### dyn-2: Recursion through a TclOO forward overflows the native stack

- Level: both. Confirmed.
- Harm: crash
- Tcl: 1 / too many nested evaluations (infinite loop?)
- ztcl: SEGV after about 20 s. `forward new A new` and `forward unknown my` ran past the time limit
- Second reader: Reproduced at 9.1 and 8.6: tclsh gives 1 / too many nested evaluations, ztcl segfaults (stack overflow through myCmd). A crash, not a nesting-limit difference. Ticket 2352 (NRE design) does not cover it.
- Cause: src/oo.zig:1702-1715 (.forward case of run) calls it.callWords with no nesting count and no native-stack check
- Fix: Confirmed: count a nesting level and check the native stack in the forward case. Own cause.

```tcl
oo::class create A {forward k my k}; A create a; puts [catch {a k} m]; puts $m
```

### dyn-3: A command that another command replaces is not deleted (object, class, child interp, suspended coroutine)

- Level: both. Confirmed.
- Harm: leak
- Tcl: {} (the destructor runs)
- ztcl: ::a (no destructor). `interp create ch; proc g {} {yield}; coroutine ch g; interp children` gives {} in Tcl and `ch` in ztcl. 2000 rounds of `coroutine c g; interp alias {} c {} list; interp alias {} c {}` use 854 MB, against 67 MB with `rename c {}`
- Second reader: Reproduced at 9.1 and 8.6: tclsh prints an empty list, ztcl prints ::a. I did not rerun the child-interp and memory side claims.
- Cause: src/interp/setup.zig:660 addCommand only puts the key; src/cmds.zig:925 runs only old.on_delete; src/coro.zig:453-456 calls only its own commandGone
- Fix: Confirmed: one shared routine that deletes the old command, called wherever a key is replaced. Shared with 8, 9, 10, 40 and the import part of 1.

```tcl
oo::class create A; A create a; proc a {} {}; puts [info class instances A]
```

### dyn-4: A proc defined with a relative name in a namespace that is being deleted revives the namespace

- Level: both. Confirmed.
- Harm: leak
- Tcl: 0 {}
- ztcl: 1 {::n::p ::n::q}. In a loop memory grows from 47 MB (2000 rounds) to 81 MB (8000)
- Second reader: Reproduced at 9.1 and 8.6: tclsh gives 0 {}, ztcl gives 1 {::n::p ::n::q}; 3000 rounds leave 3006 namespaces in ztcl against 3 in Tcl. basic-15.3, which the code cites, only covers a proc that replaces a command still in the dying namespace.
- Cause: src/cmds.zig:898 and src/coro.zig:450 call reviveNs (src/interp/resolve.zig:435) for every name
- Fix: Corrected: the proposed rule (revive for an absolute name) is wrong. In tclsh an absolute name into a deleted namespace fails with `unknown namespace`, and a relative new name goes into the dying namespace. Tcl revives only when the proc replaces a command that still exists there (my cases A and E give 1; B, C, D give 0). Revive only when `prev != null`. Own cause.

```tcl
namespace eval n {proc p {} {namespace delete ::n; proc q {} {return 1}; q}}; n::p; puts [list [namespace exists n] [info commands n::*]]
```

### dyn-5: `array unset name pattern` fires no unset traces

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: T a 1 unset
- ztcl: no output. A trace on the whole array is not fired either. An element that the trace sets again stays in Tcl and is lost in ztcl
- Second reader: Reproduced at 9.1 and 8.6: tclsh prints `T a 1 unset`, ztcl prints nothing.
- Cause: src/extra.zig:768-786: pattern matches are removed with m.orderedRemoveAtMany, with no unset trace even for a .traced cell
- Fix: Confirmed: for a .traced cell, unset each collected match through trace.unset; keep the fast path for untraced arrays. Own cause.

```tcl
proc log args {puts $args}; array set a {1 x 2 y}; trace add variable a(1) unset {log T}; array unset a 1
```

### dyn-6: Deleting a parent interpreter does not stop a script that runs in its child

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 1 with errorcode TCL IDELETE
- ztcl: 0 1: the script in the deleted grandchild runs on, including loops and procs
- Second reader: Reproduced with --allow interp at 9.1 and 8.6: tclsh gives 1 {attempt to call eval in deleted interpreter}, ztcl gives 0 1. The comment above doom says a child runs on as in Tcl; tclsh shows otherwise.
- Cause: src/child.zig:769-772 doom marks and cancels only x, and only when x.active != 0
- Fix: Confirmed: doom the running children too (recursively), and correct the comment. Same family as 7.

```tcl
interp create s; interp create {s t}; interp alias {s t} A {} interp delete s; puts [list [catch {interp eval {s t} {A; set z 1}} m] $m]
```

### dyn-7: `interp cancel` of an interpreter does not cancel a script that runs in its child

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: 1 (TCL CANCEL), also with -unwind
- ztcl: 0: the script completes
- Second reader: Reproduced with --allow interp: tclsh prints 1, ztcl prints 0. It reproduces at 8.6 as well as 9.1, so the level is both, not 9.1 only.
- Cause: src/interp/limits.zig:432-446 cancelEval sets the flags of `it` only
- Fix: Confirmed: set the cancel flags on the running children as well. Same family as 6.

```tcl
interp create s; interp create {s t}; interp alias {s t} A {} interp cancel s; puts [catch {interp eval {s t} {A; set z 1}} m]
```

### dyn-8: Command delete traces fire only for rename, proc, namespace delete, and coroutine end

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: ::a {} delete
- ztcl: no output. Same for a class destroy, `interp alias {} q {}`, `interp delete`, replacement by an alias, coroutine, ensemble or import, and an object command under `namespace delete`
- Second reader: Reproduced at 9.1 and 8.6: tclsh prints `::a {} delete`, ztcl prints nothing. I did not rerun the other listed forms.
- Cause: src/oo.zig:1295 removeCommand, src/child.zig:775-786 destroy and src/child.zig:1132 deleteAlias remove the key with no trace.commandEvent
- Fix: Confirmed: call trace.commandEvent from the shared delete routine of 3. Shared with 3, 9, 10, 40.

```tcl
proc log args {puts $args}; oo::class create A; A create a; trace add command a delete log; a destroy
```

### dyn-9: Imports do not follow a replaced or deleted source command

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 1 / wrong # args for the new ensemble
- ztcl: 0 / S. The import of a destroyed object also stays
- Second reader: Reproduced at 9.1 and 8.6: tclsh gives 1 / wrong # args for the ensemble, ztcl gives 0 / S.
- Cause: Only src/cmds.zig:928-937 (cmdProc) moves imports to the new command; the ensemble, coroutine and import creation paths do not
- Fix: Confirmed: move imports on a replacement and drop them on a delete, in the shared routine of 3.

```tcl
proc x {} {return S}; namespace export x; namespace eval im {namespace import ::x}; namespace ensemble create -command x -map {a list}; puts [catch im::x m]; puts $m
```

### dyn-10: Deleting an alias or a child that has an import removes the wrong key

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: {} {}
- ztcl: ::n::x {}: the alias still runs
- Second reader: Reproduced with --allow interp at 9.1 and 8.6: tclsh gives {} {}, ztcl gives ::n::x {}.
- Cause: src/child.zig:1114-1126 findAlias returns the first key whose Command is the alias, which can be the import key; :1132 removes that key. destroy (:775-786) scans the same way
- Fix: Confirmed: remove by c.name, then drop its imports. Shared routine of 3.

```tcl
namespace eval n {namespace export x}; interp alias {} n::x {} list A; namespace eval im {namespace import ::n::x}; interp alias {} n::x {}; puts [list [info commands n::x] [info commands im::x]]
```

### dyn-11: `info vars` and `info commands` with a relative qualified pattern use the global namespace

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: {} {}
- ztcl: ::a::p ::a::v. If ::b::a exists, Tcl lists ::b::a::* for commands and procs and ztcl lists ::a::*
- Second reader: Reproduced at 9.1 and 8.6: tclsh gives {} {}, ztcl gives ::a::p ::a::v. docs/tcl91.md covers relative variable lookup, not these info patterns.
- Cause: src/cmds.zig:2345: `space = std.mem.trim(u8, ns.qualifiers(pattern.?), ":")` never resolves a relative qualifier against it.ns
- Fix: Confirmed: resolve the qualifier against the current namespace and give {} when it does not exist. Own cause.

```tcl
namespace eval a {proc p {} {}; variable v 1}; namespace eval b {puts [list [info commands a::*] [info vars a::*]]}
```

### dyn-12: `info exists` fires no read trace

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 1
- ztcl: 0, also for array elements
- Second reader: Reproduced at 9.1 and 8.6: tclsh prints 1, ztcl prints 0.
- Cause: src/cmds.zig:2320-2334: info exists fires a read trace only for tcl_precision. The vm.zig inline form was not checked
- Fix: Confirmed: for a .traced cell with a read trace, run trace.read (ignore its error), then test the cell. Own cause.

```tcl
proc p {} {trace add variable v read {apply {args {upvar 1 v v; set v 1}}}; info exists v}; puts [p]
```

### dyn-13: lset, ledit, and the dict commands that write return the value from before the write trace

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: T
- ztcl: 9 2. Same for ledit (9.1), dict set, unset, append, lappend and incr. set, append, lappend, incr and lassign are right. The dict and ledit forms were run at 9.1
- Second reader: Reproduced at 9.1 and 8.6: tclsh prints T, ztcl prints `9 2`. I ran only the lset form.
- Cause: src/more.zig:163 (cmdLset), src/tcl9.zig:664 (cmdLedit), src/dict.zig:1106, :1123, :1235 call it.setVar and return their own value
- Fix: Confirmed: use it.setVarResult at these sites. Related to 14.

```tcl
set L {1 2}; trace add variable L write {set ::L T;#}; puts [lset L 0 9]
```

### dyn-14: A write trace that removes itself and changes the variable: the command returns the old value

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: T
- ztcl: 2, also for incr, append and lappend
- Second reader: Reproduced at 9.1 and 8.6: tclsh prints T, ztcl prints 2.
- Cause: src/interp/vars.zig:455: `if (it.traces.vars != 0)` is tested after the trace took the count to 0
- Fix: Confirmed: read the count before setVar, or have trace.write set a flag that a trace ran. Related to 13.

```tcl
proc t args {trace remove variable ::v write t; set ::v T}; set v 0; trace add variable v write t; puts [set v 2]
```

### dyn-15: No unset trace at the end of a proc for an array element or a variable with no value

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: a 1 unset
- ztcl: no output. `proc q {} {trace add variable v unset log; return}` gives `v {} unset` in Tcl and nothing in ztcl
- Second reader: Reproduced at 9.1 and 8.6: tclsh prints `a 1 unset`, ztcl prints nothing.
- Cause: src/trace.zig:640-650 frameGone fires only when t.inner != .undef, and once with idx null, so element traces never match
- Fix: Confirmed: fire the element traces first, then the whole-variable traces, also for an undefined variable that has traces. Own cause.

```tcl
proc log args {puts $args}; proc p {} {set a(1) x; trace add variable a(1) unset log; return}; p
```

### dyn-16: While one execution trace of a command runs, all execution traces of that command are off

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: T2 T1 body body T1 T2 body body body
- ztcl: T2 body T1 body body
- Second reader: Reproduced at 9.1 and 8.6: tclsh gives `T2 T1 body body T1 T2 body body body`, ztcl gives `T2 body T1 body body`.
- Cause: src/trace.zig:1099 (`if (t.busy) return it.call(...)`) with t.busy set at :1104: one flag for the whole command
- Fix: Confirmed: keep the busy mark in each ExecTrace entry. Own cause.

```tcl
proc log x {lappend ::L $x}; proc p args {log body}; trace add execution p enter {apply {args {log T1; p x}}}; trace add execution p enter {apply {args {log T2; p y}}}; p a; puts $L
```

### dyn-17: Leave and step traces of a proc enclose its tailcall

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: p 0 {} leave (before q runs)
- ztcl: p 0 Q leave (after q). enterstep and leavestep of p also step into q in ztcl
- Second reader: Reproduced at 9.1 and 8.6: tclsh prints `p 0 {} leave`, ztcl prints `p 0 Q leave`. Ticket 2352 (stackless calls) is related design work but does not name it. I did not rerun the step-trace claim.
- Cause: src/trace.zig:1094 execCallNamed: the inner it.call returns only after the tailcall ran, and the leave traces follow it (read at the entry, not traced to the leave lines)
- Fix: Confirmed in principle: run the leave traces before the pending tailcall. Own cause.

```tcl
proc log args {puts $args}; proc p {} {tailcall q}; proc q {} {return Q}; trace add execution p leave log; p
```

### dyn-18: break, continue, return and other codes of a trace script are ignored

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 1 {can't set "v": X}
- ztcl: 0 1. Read traces are the same. Execution traces too: `proc f {} {return ok}; trace add execution f leave {apply {args {return -code break B}}}; catch f` gives 3 in Tcl and 0 in ztcl
- Second reader: Reproduced at 9.1 and 8.6: tclsh gives 1 {can't set "v": X}, ztcl gives 0 1. I ran only the write-trace form.
- Cause: src/trace.zig:235-245 runHook: `else => {}` drops every code but TclError
- Fix: Confirmed: return the code from runHook; variable traces turn any code but ok into an error, execution traces pass it on. Own cause.

```tcl
set v 0; trace add variable v write {return -code break X;#}; puts [list [catch {set v 1} m] $m]
```

### dyn-19: In the delete trace of `rename c {}` the command is already gone

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 0 (c still runs)
- ztcl: 1
- Second reader: Reproduced at 9.1 and 8.6: tclsh prints 0, ztcl prints 1.
- Cause: src/cmds.zig:1037 fetchRemove runs before trace.commandEvent at :1042
- Fix: Confirmed: run the delete traces while the command is in the table, then remove it if it is still the same command. Fits the shared routine of 3.

```tcl
proc c {} {return OLD}; trace add command c delete {apply {args {puts [catch {c}]}}}; rename c {}
```

### dyn-20: `upvar` or `global`-style links with a qualified local name from a proc have no effect

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 1. If ::u already exists: error `variable "::u" already exists`. If the source is a proc local: a TCL UPVAR error
- ztcl: 0. No error in any of the three cases
- Second reader: Reproduced at 9.1 and 8.6: tclsh prints 1, ztcl prints 0. I did not rerun the two error cases.
- Cause: src/interp/vars.zig:319-332 linkVar: outside a namespace eval the qualified name goes to it.frame.find and a frame local as it is
- Fix: Confirmed: for a name with `::`, link the namespace entry with the exists and traces checks, and refuse a proc-local target. Same function as 32.

```tcl
array set a {1 x}; proc t {} {upvar 0 ::a ::u}; t; puts [array exists u]
```

### dyn-21: `const` on an existing variable succeeds

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: 1 {can't make constant "y": variable already exists}, then 4
- ztcl: 0 {}, then an error because y is a constant now with the value 3. In a proc it is the same, also for a parameter
- Second reader: Reproduced at 9.1: tclsh gives 1 {can't make constant "y": variable already exists} and `set y 4` works; ztcl gives 0 {} and `set y 4` then fails. 8.6 has no const in either.
- Cause: src/tcl9.zig:306-330 cmdConst: the switch at :316-325 passes a plain variable with a value (`else => {}`)
- Fix: Confirmed: fail with TCL LOOKUP CONST when the cell has a value and is not a constant. Own cause.

```tcl
set y 1; puts [list [catch {const y 3} m] $m]; set y 4
```

### dyn-22: `namespace inscope ::` runs without a frame of its own

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 2 2
- ztcl: 1 1. `tailcall uplevel 1 {set loc}` in a command called by `namespace inscope ::` then reads the wrong frame (error in place of the value)
- Second reader: Reproduced at 9.1 and 8.6: tclsh gives `2 2`, ztcl gives `1 1`. The script shows `namespace eval ::` has the same fault, so the title is too narrow. uplevel-8.0 in suite.md is another matter.
- Cause: src/ns.zig:842-848 evalIn: for the global namespace it runs on &it.global and pushes no frame
- Fix: Confirmed: push a namespace frame that resolves in the global variables. Covers both `namespace eval ::` and `namespace inscope ::`. Own cause.

```tcl
proc l {} {info level}; puts [list [namespace inscope :: l] [namespace eval :: l]]
```

### dyn-23: A constructor that ends with return -level 2, break or continue does not fail

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 1 L
- ztcl: 4 L. With `return -level 2 L` or `-code return L`, `proc p {} {A create a; return P}` errors in Tcl, and ends p with L in ztcl. The object is deleted in both
- Second reader: Reproduced at 9.1 and 8.6: tclsh gives `1 L`, ztcl gives `4 L`. I did not rerun the -level 2 claim.
- Cause: src/oo.zig, end of object creation (reported ~2423-2478; I did not read these lines)
- Fix: Fix not checked against the code: turn every code but ok from the constructor chain into an error that keeps the result. Own cause.

```tcl
oo::class create A {constructor {} {return -code continue L}}; puts [list [catch {A create a} m] $m]
```

### dyn-24: A replaced or self-destroyed object still runs its methods, self and next in calls in progress

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: {}
- ztcl: ::a. After `destroy` inside a destructor, `my m` still works in ztcl and is an error in Tcl. `self class` of a deleted class gives ::A (Tcl 9.1: error, 8.6: {})
- Second reader: Reproduced at 9.1 and 8.6: tclsh prints an empty string, ztcl prints ::a. I did not rerun the destructor and `self class` claims.
- Cause: src/oo.zig:2044 cmdSelf returns fullV(c.obj) with no check of o.dead
- Fix: Confirmed for self: check dead there. The my and next parts were not checked. Own cause.

```tcl
oo::class create A {method m {} {[self] destroy; self}}; puts [[A create a] m]
```

### dyn-25: `info class instances` and `info class subclasses` leave out users by mixin

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: ::a
- ztcl: {}. With `oo::define A mixin M`, `info class subclasses M` is ::A in Tcl and {} in ztcl
- Second reader: Reproduced at 9.1 and 8.6: tclsh prints ::a, ztcl prints an empty list. I did not rerun the subclasses claim.
- Cause: src/oo.zig:3407-3418 reads only cls.instances and cls.subs
- Fix: Confirmed: add the objects and classes that have the class as a mixin. Own cause.

```tcl
oo::class create M; oo::class create A; A create a; oo::objdefine a mixin M; puts [info class instances M]
```

### dyn-26: export or unexport in a mixin of a method that the mixin does not define applies to the method

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 0 / Ak
- ztcl: 1 / unknown method "k". The other way round, `export` in a mixin makes an unexported method callable in ztcl and not in Tcl
- Second reader: Reproduced at 9.1 and 8.6: tclsh gives 0 / Ak, ztcl gives 1 / unknown method "k".
- Cause: src/oo.zig:1470-1478 isPublic: the mixin loop at :1475 returns the exported flag of a mixin entry that has no body (kind .none)
- Fix: Confirmed: a body-less export entry of a mixin must not decide over the entry that has the implementation. Own cause.

```tcl
oo::class create A {method k {} {return Ak}}; oo::class create B {unexport k}; A create a; oo::objdefine a mixin B; puts [catch {a k} m]; puts $m
```

### dyn-27: `info level 0` in a coroutine gives the qualified command name

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: g
- ztcl: ::g. errorInfo and `wrong # args` messages have the full name too
- Second reader: Reproduced at 9.1 and 8.6: tclsh prints g, ztcl prints ::g.
- Cause: src/coro.zig:511: `@constCast(c.words)[0] = try qualified(it, c.words[0])`
- Fix: Confirmed: use the qualified name for the lookup only and keep the original words in the frame. Own cause.

```tcl
proc g {} {info level 0}; puts [coroutine c g]
```

### dyn-28: `return -options` / -code with level 0 drops the other options

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: -zz 1 -code 3 -level 0
- ztcl: -code 3 -level 0. Also `proc p {} {return -code 7 -zz 1 x}; catch p m o`, and `try ... on 5 {m o}`
- Second reader: Reproduced at 9.1 and 8.6: tclsh gives `-zz 1 -code 3 -level 0`, ztcl gives `-code 3 -level 0`. I ran only the level 0 form.
- Cause: src/cmds.zig:1243-1262 cmdReturn: only the .ok case keeps `extra` (it.ok_opts)
- Fix: Confirmed: keep extra.items for each code that is not ok and add it to the options of catch and try. Own cause.

```tcl
catch {return -level 0 -code 3 -zz 1 x} m o; puts $o
```

### dyn-29: A last parameter `args` with a default is not the rest parameter

- Level: both. Confirmed.
- Harm: wrong-error
- Tcl: {} / 1 2
- ztcl: d / error wrong # args
- Second reader: Reproduced at 9.1 and 8.6: tclsh prints {} then `1 2`; ztcl prints d, then fails on `x 1 2` with wrong # args.
- Cause: src/cmds.zig:880: `eql(name, "args") and parts.len == 1`
- Fix: Confirmed: drop the parts.len test; the default is ignored. Own cause.

```tcl
proc x {{args d}} {set args}; puts [x]; puts [x 1 2]
```

### dyn-30: Constructor or destructor `next` with no next implementation gives no error

- Level: both. Confirmed.
- Harm: wrong-error
- Tcl: 1 / no next constructor implementation (TCL OO NOTHING_NEXT)
- ztcl: 0 / the object
- Second reader: Reproduced at 9.1 and 8.6: tclsh gives 1 / no next constructor implementation, ztcl gives 0 and the object.
- Cause: src/oo.zig:1984: `if (c.kind != .method) return Value.empty;`
- Fix: Confirmed: fail with TCL OO NOTHING_NEXT and the word constructor or destructor. Own cause.

```tcl
oo::class create A {constructor {} {next}}; puts [catch {A new} m]; puts $m
```

### dyn-31: Links and traces to a variable in a namespace that does not exist succeed

- Level: both. Confirmed.
- Harm: wrong-error
- Tcl: 1 / 1 (parent namespace doesn't exist)
- ztcl: 0 / 0. `set nosuch::v 1` then works
- Second reader: Reproduced at 9.1 and 8.6: tclsh prints 1 and 1, ztcl prints 0 and 0.
- Cause: src/trace.zig:719-721 targetOf calls findVar with make and no parentNsExists; src/interp/vars.zig:303 checks only the link name, not the target
- Fix: Confirmed: check parentNsExists on the target name before the cell is made. Own cause.

```tcl
puts [catch {trace add variable nosuch::v read x} m]; puts [catch {apply {{} {upvar #0 ::x::y z; set z 1}}} m]
```

### dyn-32: `namespace upvar` or `upvar` of a namespace variable to itself in a namespace eval gives no error

- Level: both. Confirmed.
- Harm: wrong-error
- Tcl: 1 (can't upvar from variable to itself)
- ztcl: 0 (run at 9.1)
- Second reader: Reproduced at 9.1 and 8.6: tclsh prints 1, ztcl prints 0.
- Cause: src/interp/vars.zig:311: `if (cell == target) return;` in the it.frame.ns != null branch
- Fix: Confirmed: fail there as the frame branch at :321 does. The fix must keep `variable` and `global` in a namespace eval working. Same function as 20.

```tcl
namespace eval n::k {puts [catch {namespace upvar ::n::k v v} m]}
```

### dyn-33: errorCode is NONE where Tcl sets a code, so `try ... trap` does not match

- Level: both. Confirmed.
- Harm: wrong-error
- Tcl: 2 (the trap runs)
- ztcl: 1 (not trapped). Other cases: nesting limit TCL LIMIT STACK, calls in an interp over its command limit, upvar TCL UPVAR, enter trace that removes the command TCL LOOKUP, namespace import and export, ensemble map, yield through C code TCL OPERATION, set of an array TCL WRITE
- Second reader: Reproduced at 9.1 and 8.6: tclsh prints 2 (the trap runs), ztcl prints 1. It is about errorCode, not message wording. I ran only the write-trace case and did not check the listed sites.
- Cause: src/trace.zig:655 traceFail uses it.fail; src/trace.zig:1096 and src/interp/vars.zig:303, :316, :327 also use it.fail (read). The other listed sites were not read
- Fix: Confirmed for the trace site: use failCode with the codes of Tcl. Own cause, many sites.

```tcl
set v 1; trace add variable v write {error q}; puts [catch {try {set v 2} trap {TCL WRITE} {} {return T}}]
```

### dyn-34: An empty variable trace command is run as a command

- Level: both. Confirmed.
- Harm: wrong-error
- Tcl: 0: an empty command does nothing
- ztcl: 1: the words of the trace are run as a command
- Second reader: Reproduced at 9.1 and 8.6: tclsh prints 0, ztcl prints 1.
- Cause: src/trace.zig:360 fire calls runHook with an empty tr.cmd, and runHook (:200-213) appends the trace words to it
- Fix: Confirmed: skip a variable trace entry with an empty command and no target. Own cause.

```tcl
set g 1; trace add variable g {read write} {}; puts [catch {set g} m]
```

### dyn-35: -errorstack differs from Tcl

- Level: both. Confirmed.
- Harm: minor
- Tcl: INNER {returnImm x {}} CALL p
- ztcl: INNER {error x}
- Second reader: Reproduced at 9.1 and 8.6: tclsh gives `INNER {returnImm x {}} CALL p`, ztcl gives `INNER {error x}`. The INNER word is a bytecode name of Tcl and is not a fault (design; execute-8.5 is a known `bug` row). Only the missing `CALL p` is real. Minor.
- Cause: The -errorstack that catch builds has no CALL entry for the catching frame (src/cmds.zig catch options; not traced to a line)
- Fix: Narrowed: add the CALL words of the catching frame. Leave INNER as it is. Own cause.

```tcl
proc p {} {catch {error x} m o; dict get $o -errorstack}; puts [p]
```

### dyn-36: `export f` of an undefined method cannot be deleted or renamed

- Level: both. Confirmed.
- Harm: minor
- Tcl: 0
- ztcl: 1 (method f does not exist). renamemethod is the same
- Second reader: Reproduced at 9.1 and 8.6: tclsh prints 0, ztcl prints 1.
- Cause: src/oo.zig:2907 and :2917: `m == null or m.?.kind == .none`
- Fix: Confirmed: test only m == null. Own cause.

```tcl
oo::class create A {export f}; puts [catch {oo::define A deletemethod f}]
```

### dyn-37: `obj destroy` does not return the result of the destructor

- Level: both. Confirmed.
- Harm: minor
- Tcl: 7
- ztcl: {}
- Second reader: Reproduced at 9.1 and 8.6: tclsh prints 7, ztcl prints an empty string.
- Cause: src/oo.zig:1213: `if (failure == null) it.result = saved;` in destroyMode
- Fix: Confirmed: for an explicit destroy, return the result of the destructor chain. Own cause.

```tcl
oo::class create A {destructor {return 7}}; puts [[A new] destroy]
```

### dyn-38: Introspection of methods in a call differs: info call of an unexported method, self caller, info frame

- Level: both. Confirmed.
- Harm: minor
- Tcl: the chain of `unknown`
- ztcl: {method k ::M method}. `self caller` in a method reached by a forward or tailcall is an error in Tcl and gives data in ztcl. `info frame 0` in a method has type `proc` where Tcl has `source` with the file and line
- Second reader: Reproduced at 9.1 and 8.6: tclsh gives the chain of unknown, ztcl gives {method k ::M method}. The `info frame` part is already recorded (info-30.13, info-30.14, info-38.x `bug` rows in docs/dev/suite.md), so drop it. I did not rerun `self caller`. Minor.
- Cause: src/oo.zig info class/object call builds the chain with no public check (not traced to a line)
- Fix: Narrowed: use the public chain for info call and test the caller frame in self caller. The info frame part is a known bug.

```tcl
oo::class create M {method k {} {}; unexport k}; puts [info class call M k]
```

### dyn-39: Step traces do not see the target command of an alias or an ensemble

- Level: both. Confirmed.
- Harm: minor
- Tcl: al enterstep, then `set zz 1` enterstep
- ztcl: only al enterstep
- Second reader: Reproduced with --allow interp at 9.1 and 8.6: tclsh prints `al enterstep` and `{set zz 1} enterstep`, ztcl prints only the first. docs/language.md:64 says `Step traces do not run`, which is stale (they run), so it does not cover this. Minor.
- Cause: src/child.zig:957 aliasRun calls the target with no step hook. The ensemble dispatch was not checked
- Fix: Confirmed for the alias: run the step hooks for the rewritten words when step traces are on. Also correct docs/language.md:64. Own cause.

```tcl
proc log args {puts $args}; interp alias {} al {} set zz 1; proc p {} {al}; trace add execution p enterstep log; p
```

### dyn-40: `info coroutine` after its namespace is deleted still gives the name; `coroprobe c yield 1` gives the previous value

- Level: both. Confirmed.
- Harm: minor
- Tcl: {}
- ztcl: ::n::c. `coroprobe c yield 1` (9.1) returns the last transfer value and not 1
- Second reader: Reproduced at 9.1 and 8.6: tclsh prints an empty string, ztcl prints ::n::c, while `info commands ::n::c` is already empty. I did not rerun the coroprobe claim. Minor.
- Cause: src/coro.zig:668-673 current() tests c.deleted, which only coro.commandGone sets; namespace delete removes the command without calling it (callers: only src/cmds.zig:1044 and src/coro.zig:455)
- Fix: Corrected: call coro.commandGone, or set deleted for a running coroutine, when namespace delete removes the command. This is the shared delete routine of 3, 8, 9, 10. The coroprobe part is unverified.

```tcl
namespace eval n {}; proc g {} {namespace delete n; info coroutine}; puts [coroutine n::c g]
```

## Regular expressions, strings, format, and scan

### re-0: regexp with a back reference and no match takes cubic time (hang on a text of a few KB)

- Level: both (timed at 9.1). Confirmed.
- Harm: hang
- Tcl: 0, about 1 ms (n=100: 1 ms, n=200: 1 ms)
- ztcl: n=25: 175 ms, n=50: 1.4 s, n=100 (800 characters): 10.4 s, n=500: no result after more than 60 s. {(\w+) \1}, {(.)(.)\2\1}, {<(\w+)>.*</\1>} are also slow.
- Second reader: Reproduced at 9.1 and 8.6: n=25 205 ms, n=50 1.3 s, n=100 10.8 s (tclsh 9.1: 1 ms). The time grows with the cube of the length. docs/dev/design.md describes the mechanism (no simulation with a back reference), but no user page lists it as a difference and no open ticket has it.
- Cause: src/regex.zig:2969-2988 (Matcher.search, has_backref branch): a full dissect for each start lo and each end e; memo off at :2333 for has_backref
- Fix: As reported: find the candidate spans with a simulation of a program where \N is a copy of its group, then dissect only those spans. Shares the cause area with 18.

```tcl
regexp {(\w+)\s+\1} [string repeat "abc def " 500]
```

### re-1: format %e and %g round an exact half up, not by the exact value of the double

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 4682.12; 52.5; 1.12e+00; 2e+01
- ztcl: 4682.13; 52.6; 1.13e+00; 3e+01
- Second reader: Reproduced at both levels: 4682.13, 52.6, 1.13e+00, 3e+01; also format %.1e 0.125 gives 1.3e-01 (Tcl 1.2e-01). The values are exact halves, and Tcl rounds by the exact value (half to even).
- Cause: src/format.zig:418 (%g) and :589 (sci): std.fmt.float.render rounds the shortest digits half up when prec < short_digits (15, :448)
- Fix: As reported: use sciExact/exactDigits when the dropped digit of the shortest form is a lone 5.

```tcl
format %g 4682.125; format %.3g 52.55; format %.2e 1.125; format %.0e 25
```

### re-2: scan %[...] matches bytes, not characters: wrong matches and cut UTF-8 characters

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: U+E9 U+EA; {{}}; U+65E5; U+E9
- ztcl: U+E9 U+EA U+F0; a lone byte 0xC3; U+65E5 and a lone byte 0xE6; {{}}
- Second reader: Reproduced at both levels: the four results are as reported (extra U+F0, a lone byte C3, U+65E5 with a lone byte E6, and an empty result for the negated set).
- Cause: src/more.zig:1576-1597 (set of 256 bits from the bytes of the format) and :1639 (test of s[si] one byte at a time)
- Fix: As reported: decode code points in the set and in the input. Same byte handling as 12.

```tcl
scan \u00e9\u00ea\u00f0 %\[\u00e8-\u00eb\]; scan \u00e9 %\[\u00c3\]; scan \u65e5\u672c %\[\u65e5\]; scan \u00e9\u00ea %\[^\u00ea\]
```

### re-3: switch -regexp -indexvar gives byte offsets

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: {2 3} {2 2} {3 3}
- ztcl: {5 6} {5 5} {6 6}
- Second reader: Reproduced at both levels: {5 6} {5 5} {6 6} against {2 3} {2 2} {3 3}.
- Cause: src/cmds.zig:833-838: m.caps holds byte offsets
- Fix: As reported: regex.capValue(it, &m, g, true) (src/regex.zig:3008) for the index variable.

```tcl
switch -regexp -matchvar m -indexvar i -- "x\U1F600ab" {{(a)(b)} {set i}}
```

### re-4: A quantifier with a minimum of 1 or more on a capture group captures the wrong last pass

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: aa a; a {}; abab b; aaab a
- ztcl: aa aa; a a; abab ab; aab a (with a back reference the match itself differs)
- Second reader: Reproduced at both levels. The clear fault is {(a+)+\1b} on aaab: ztcl gives aab, which is not the leftmost match. The pure capture cases (aa aa, a a, abab ab) differ from tclsh but re_syntax.n does not state which pass a group keeps, so they are engine behavior of Tcl.
- Cause: src/regex.zig:2880-2928 (repeat): it returns the first split of the passes from the left and never tries another split of the same span, so a later back reference fails
- Fix: As reported (x{m-1,n-1} then one captured x for min >= 1); it also gives the captures of Tcl. Related to 7.

```tcl
regexp -inline {(a+)+} aa; regexp -inline {(.*)+} a; regexp -inline {(a|b|ab)+} abab; regexp -inline {(a+)+\1b} aaab
```

### re-5: A capture of a failed alternative stays set

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: abc {}; acd {}
- ztcl: abc b; acd a
- Second reader: Reproduced at both levels: abc b and acd a against abc {} and acd {}. A group of an alternative that did not match must be unset by any rule.
- Cause: src/regex.zig:2346-2351 (.alt): clearCaps(x) runs only before the alternative x; the groups of a failed alternative (set by repeat before it returned false) stay
- Fix: As reported: clear the groups of x when dissect(x) fails.

```tcl
regexp -inline {(a|b)*|.*} abc; regexp -inline {(?:(a)*|ac)d} acd
```

### re-6: A group under * ? or {0,n} that matches nothing is set to the empty string, not unset

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: v1 is {-1 -1}; the second gives 0
- ztcl: v1 is {1 0}; the second gives 1. The same for (a*)?, ()*, (){0}, (a*){0,3}, and the changed match of {(A?){0,2}x\1}.
- Second reader: Reproduced, but only a part is a fault. For * ? and {0,n}, re_syntax.n says that for (a*)* against bc "both the whole RE and the parenthesized subexpression match an empty string": ztcl gives {0 -1} as the manual says, and tclsh gives {-1 -1}. That part needs a decision, not a fix. The part that is wrong by any rule is {0}: {x(){0}y} sets the group to {1 0}.
- Cause: src/regex.zig:2887-2891 (repeat, lo == hi and min == 0): the body is dissected at the empty span also when max == 0
- Fix: Corrected: with max == 0 clear the groups of the body and return lo == hi. Follow the engine of Tcl for * ? {0,n} only if the owner decides for tclsh against the manual; that decision also changes {(|a)*\1b} and case 17.

```tcl
regexp -indices {x(a*)*y} xy v0 v1; set v1; regexp {(|a)*\1b} b
```

### re-7: The passes of an iteration follow the greediness of the quantifier; Tcl follows that of the body

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: aaa aaa; aaa a; abbc bb
- ztcl: aaa a; aaa aaa; abbc b
- Second reader: Reproduced at both levels: aaa a, aaa aaa, abbc b. re_syntax.n supports Tcl here: a subexpression takes the longest or shortest text by its own preference, so (a+) under *? takes aaa and (a+?) under * takes a.
- Cause: src/regex.zig:2353 passes r.greedy to repeat (:2880), which sets the length of each pass
- Fix: As reported: use the preference of the body (sub.pref != .lazy) for the length of a pass. Related to 4.

```tcl
regexp -inline {^(a+)*?$} aaa; regexp -inline {^(a+?)*$} aaa; regexp -inline {x|(a|b|bb)*?c} abbc
```

### re-8: A backslash in a bracket of a glob pattern is an escape; in Tcl it is a plain character

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 0; 1; 1; -1
- ztcl: 1; 0; 0; 0 (switch -glob also takes the wrong arm)
- Second reader: Reproduced at both levels: 1 0 0 0 against 0 1 1 -1. Tcl_StringCaseMatch has no escape inside a bracket.
- Cause: src/stringcmd.zig:75 and :82 (globOne)
- Fix: As reported: remove the two backslash steps inside the bracket. lsearch -glob and switch -glob share it.

```tcl
string match {[a\]]} a; string match {[a\]]} a\]; string match {[a\b]} \\; lsearch -glob {a b} {[a\]]}
```

### re-9: binary encode hex/base64 and binary decode hex/base64 cut a character above U+00FF to its low byte

- Level: 9.1 for encode; both for decode. Confirmed.
- Harm: wrong-value
- Tcl: error; error; error; abc
- ztcl: 6100; AA==; the byte 0xAA; the bytes 00 06 16 26
- Second reader: Reproduced. Encode at 9.1: 6100 and AA== where Tcl 9.1 fails (8.6 gives the same as ztcl, so 9.1 only). Decode at both levels: hex gives the byte aa where Tcl fails, base64 gives 00 06 16 26 where Tcl gives abc.
- Cause: src/more.zig:1281 (bytesOf cuts a character to its low byte)
- Fix: As reported: bytesStrict (src/more.zig:726) for encode at 9.1; for decode read characters, and one above U+007F is an invalid character.

```tcl
binary encode hex a\u0100; binary encode base64 \u0100; binary decode hex \u0141\u0141; binary decode base64 \u0141\u0141YWJj
```

### re-10: scan %d, %ld, %x of a value outside the range wraps or takes the wrong bound

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: -2147483648; -2147483648; 9223372036854775807; -9223372036854775808; 9223372036854775807; 9223372036854775807
- ztcl: 2147483647; 1; -9223372036854775808; 9223372036854775807; -1; 18446744073709551615
- Second reader: Reproduced at 9.1 for all six values (8.6 agrees with ztcl). scan.n of 9.1 shows a clamp (scan 20000000000000000000 %d gives 2147483647), and ztcl wraps or takes the bound of the wrong sign.
- Cause: src/more.zig:1729-1731 (`fits` ignores the sign) and :1746-1748 (a magnitude of 2^63 to 2^64-1 is bitcast)
- Fix: As reported: clamp to the signed 64-bit range first; with no size keep the low 32 bits only for a positive value up to 0xFFFFFFFF, else clamp to 32 bits.

```tcl
scan -2147483649 %d; scan -4294967295 %d; scan 9223372036854775808 %ld; scan -9223372036854775809 %ld; scan ffffffffffffffff %lx; scan 18446744073709551615 %lu
```

### re-12: scan knows only ASCII white space

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 5; 5; a 1
- ztcl: {{}}; {{}}; {a<U+3000>b} 3
- Second reader: Reproduced at both levels: {{}}, {{}}, and a<U+3000>b 3 against 5, 5, a 1. Tcl skips white space with Tcl_UniCharIsSpace.
- Cause: src/more.zig:1463-1465 (isWs tests one byte), used in the skip and in %s (:1634)
- Fix: As reported: decode the character and use ucd.isSpace. Same byte handling as 2.

```tcl
scan \u00a05 %d; scan \u30005 %d; scan a\u3000b %s%n
```

### re-14: regexp -nocase: [[:upper:]] and [[:lower:]] do not become [[:alnum:]]

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 1; 0
- ztcl: 0; 1
- Second reader: Reproduced at both levels: 0 and 1 against 1 and 0. regc_locale.c:1077 changes upper and lower to alnum with REG_ICASE.
- Cause: src/regex.zig:1275 (parseBracket keeps the class)
- Fix: As reported: with nocase map .upper and .lower to .alnum.

```tcl
regexp -nocase {[[:upper:]]} 1; regexp -nocase {[^[:lower:]]} 5
```

### re-15: regexp -nocase does not match the titlecase form of a character, nor sharp s with U+1E9E

- Level: both for the titlecase characters; 9.1 for U+1E9E. Confirmed.
- Harm: wrong-value
- Tcl: 1; 1; 1 (the last one at 9.1)
- ztcl: 0; 0; 0
- Second reader: Reproduced: 0 0 0 against 1 1 1. tclsh 8.6.14 also gives 1 for U+00DF with U+1E9E, so all three are at both levels.
- Cause: src/regex.zig:737-745 (charNode adds only toLower and toUpper); allcases of regc_locale.c:1259 also adds the title form
- Fix: As reported: add ucd.toTitle and the other case forms to the set.

```tcl
regexp -nocase \u01c4 \u01c5; regexp -nocase \[\u01c5\] \u01c4; regexp -nocase \u00df \u1e9e
```

### re-16: regexp: \x reads every hex digit at level 9.1, Tcl 9.1.0 reads at most two

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: ac; a3
- ztcl: {}; {} (it looks for U+061C and U+0613)
- Second reader: Reproduced at 9.1 only: an empty result against ac and a3. re_syntax.n of 9.1 says one or two hex digits, and regc_lex.c:861 reads lexdigits(v, 16, 1, 2).
- Cause: src/regex.zig:1115-1130 (charEscape 'x'): the limit of two digits is only in the 8.6 branch
- Fix: As reported: hexDigits(2) at both levels.

```tcl
regexp -inline {\x61c} ac; regexp -inline {\x613} a3
```

### re-17: A quantified back reference to an unset group matches zero passes; in Tcl it fails

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: {}; {}
- ztcl: bx {}; {} {}
- Second reader: Reproduced at both levels: bx {} and {} {} against no match; also {(a)?\1*x} on x. It is a rule of the engine of Tcl (a back reference to an unset group never matches, and the quantifier is part of the back reference); the manual does not state it, so the harm is low.
- Cause: src/regex.zig:2887-2889 (repeat with min 0 accepts the empty span) with the unset test only in .backref at :2317
- Fix: As reported: in repeat with a .backref body fail when the group is unset. Decide it together with 6.

```tcl
regexp -inline {(?:(a)|b)\1*x} bx; regexp -inline {(a)|\1*} {}
```

### re-19: string toupper, tolower, totitle with one index before the start change nothing

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: Abc; Abc
- ztcl: abc; abc
- Second reader: Reproduced at both levels for toupper, tolower, and totitle: abc against Abc.
- Cause: src/stringcmd.zig:857-860: `last` takes the raw negative `first` before the clamp at :860
- Fix: As reported: clamp first to 0 before last = first.

```tcl
string toupper abc -1; string toupper abc end-10
```

### re-20: string is dict -failindex counts characters twice

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: 4
- ztcl: 3 (U+65E5, two blanks, an open brace: 3 and 1)
- Second reader: Reproduced at 9.1: 3 against 4, and 1 against 3 for U+65E5, two blanks, and an open brace.
- Cause: src/stringcmd.zig:1123-1124: listFaultStart returns charCount already (:1166, :1184), and it is counted again as a byte offset
- Fix: As reported: at = @intCast(b), as the class list does at :1116.

```tcl
string is dict -failindex i "\u00e9 b {a}b"; set i
```

### re-21: string is integer/wideinteger/entier/double -failindex is wrong for 08 and for digits with _

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: 3; 5; 2
- ztcl: 1; 1; 1
- Second reader: Reproduced at 9.1: 1 1 1 against 3 5 2 (8.6 agrees with ztcl).
- Cause: src/stringcmd.zig:1028-1031 (numberPrefix uses value.scanNumber with the forms of 8.6), used for -failindex
- Fix: As reported: at 9.1 scan the prefix with the number forms of Tcl 9. The 2 of Tcl for 127_ (ztcl 3) is not worth a copy.

```tcl
string is integer -failindex i {08 x}; string is entier -failindex i 1_000x; string is double -failindex i 08x
```

### re-22: format %+llx, {% llo}, %+llb, %+llu lose the sign flag; %#llu has no 0d

- Level: both (0d: 9.1). Confirmed.
- Harm: wrong-value
- Tcl: +10000; { 200000}; 0d5
- ztcl: 10000; 200000; 5
- Second reader: Reproduced: %+llx, {% llo}, %+llb lose the flag at both levels; %+llu and %#llu differ at 9.1 (8.6 gives an error in both programs).
- Cause: src/format.zig:270-318: the branch of u x X o b sets `sign` only from the # prefix; plus and space are not read with sp.full
- Fix: As reported: with sp.full put + or a space before the prefix, and 0d for %#llu at 9.1.

```tcl
format %+llx 65536; format {% llo} 65536; format %#llu 5
```

### re-23: format cuts the precision: %f/%e/%g at 300 digits, integers at 1048576

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 402; the last digits are 4940656; 2000000
- ztcl: 302; only zeros (300 decimals); 1048576
- Second reader: Reproduced at both levels: 302 against 402, only zeros for %.330f 5e-324, 1048576 against 2000000. The result is shorter with no error. Low harm.
- Cause: src/format.zig:401 (@min(prec, 300)) and :175/:178 (clamp to 1 << 20)
- Fix: As reported: the full precision on the exact path, or an error; not a shorter result.

```tcl
string length [format %.400f 1.0]; format %.330f 5e-324; string length [format %.2000000d 1]
```

### re-24: format: the flag 0 with - does not pad %s and %c at 9.1, nor any conversion at 8.6

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: ab000|; A0000|; 00005|
- ztcl: ab |; A |; 9.1: 00005|, 8.6: {5 |}
- Second reader: Reproduced: {ab |} and {A |} at both levels, {5 |} at 8.6; tclsh 8.6.14 and 9.1.0 give ab000|, A0000|, 00005|. tclStringObj.c:2611 pads on the right with 0 when the flag 0 is set. No 8.6.16 source is on this host; the code is the same in 8.6.14 and 9.1.0.
- Cause: src/format.zig:346-347: the rule is only for integers and only for level 9.1
- Fix: As reported: let 0 win over - for the integers at both levels, and pad s and c with 0 on the right. A float keeps the blanks (%-05.1f gives {5.0 } in Tcl).

```tcl
format %-05s| ab; format %-05c| 65; format %-05d| 5
```

### re-25: format %#.No adds the 0 to the digits of the precision

- Level: 8.6. Confirmed.
- Harm: wrong-value
- Tcl: 00037; 037
- ztcl: 000037; 0037
- Second reader: Reproduced at 8.6 only: 000037 and 0037 against 00037 and 037.
- Cause: src/format.zig:316 (the 0 of %#o is in `sign`) and :334-342 (the precision then fills the body)
- Fix: As reported: at 8.6 put the 0 in the body before the precision, only when the body has no leading 0.

```tcl
format %#.5o 31; format %#.3o 31
```

### re-26: format %p of 0 has no 0x

- Level: 9.1. Confirmed.
- Harm: wrong-value
- Tcl: 0x0
- ztcl: 0
- Second reader: Reproduced at 9.1: 0 against 0x0 (8.6 has no %p).
- Cause: src/format.zig:206-210 (%p is %#x) and :314 (no prefix for 0 at 9.1)
- Fix: As reported: keep 0x for %p.

```tcl
format %p 0
```

### re-27: scan underflow rules: a number cut by the width, a lone sign with a width, `.`, and a suppressed conversion

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: {}; -1; 0; {{} {}}; {{}}
- ztcl: {{}}; 0; -1; {}; {}
- Second reader: Reproduced at both levels, all five cases: {{}}, 0, -1, {}, {} against {}, -1, 0, {{} {}}, {{}}. Low harm (edge cases of underflow).
- Cause: src/more.zig:1518, 1612, 1670, 1716: the test `si >= s.len and out.items.len == 0`
- Fix: As reported: count each done conversion (also with *), and set underflow by where the parse stopped (at the width, or at the end of the text).

```tcl
scan . %f; scan +7 %1i v; scan + %20X v; scan a {%*3s%i%n}; scan 1.5 {%*3s %X}
```

### re-28: scan %x: a prefix 0x with no digit gives no value

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: 0; 0 xg
- ztcl: {{}}; {} {}
- Second reader: Reproduced at both levels: {{}} and {} {} against 0 and 0 xg.
- Cause: src/more.zig:1704-1714: after 0x with no digit only %i gives 0
- Fix: As reported: go back to the 0 and scan it as a digit.

```tcl
scan 0x %x; scan 0xg %x%s
```

### re-29: scan %[a-c-e]: the end of a range does not start another range

- Level: both. Confirmed.
- Harm: wrong-value
- Tcl: d; {{}}; {} {}
- ztcl: {{}}; -; + x
- Second reader: Reproduced at both levels: {{}}, -, + x against d, {{}}, {} {}.
- Cause: src/more.zig:1589-1595: after a range the scan goes on after its end character
- Fix: As reported: keep the last character as the start of a `-` that follows, as BuildCharSet.

```tcl
scan d {%[a-c-e]}; scan - {%[a-c-e]}; scan +x {%[+--]%s}
```

### re-30: scan %f of -0 gives -0.0

- Level: both. Confirmed.
- Harm: minor
- Tcl: 0.0
- ztcl: -0.0
- Second reader: Reproduced at both levels: -0.0 against 0.0. Low harm.
- Cause: src/more.zig:1669 (parseFloat keeps the sign of -0)
- Fix: As reported: for a text with no point and no exponent make the double from the integer.

```tcl
scan -0 %f
```

### re-31: format %a, %A, %I, %I32, %I64 are errors at 9.1

- Level: 9.1. Confirmed.
- Harm: wrong-error
- Tcl: 0x1p+0; 5; 5; 705032704
- ztcl: an error for each one
- Second reader: Reproduced at 9.1: an error for each. format.n of 9.1 documents %a and %A. docs/dev/tcl9.md has %a as a row to add, but docs/tcl91.md (What is not done) does not list it and no ticket has it. The sizes I, I32, I64 are not in the manual; tclsh takes them.
- Cause: src/format.zig:183-202 (sizes) and the list of conversions at :213
- Fix: As reported: add a and A; the sizes I are optional. Else add %a to the list of docs/tcl91.md.

```tcl
format %a 1.0; format %Id 5; format %I64d 5; format %I32d 5000000000
```

### re-32: format %e, %f, %g accept NaN

- Level: both. Confirmed.
- Harm: wrong-error
- Tcl: an error (floating point value is Not a Number)
- ztcl: nan
- Second reader: Reproduced at both levels: nan against the error "floating point value is Not a Number".
- Cause: src/format.zig:322-324 (src.number takes NaN) and :399
- Fix: As reported: fail when the value is NaN.

```tcl
format %f NaN
```

### re-33: format and scan accept size letters that Tcl refuses

- Level: both. Confirmed.
- Harm: wrong-error
- Tcl: an error for each one
- ztcl: 300; 5; 300; 12; 12; 49; 97
- Second reader: Reproduced at both levels, all seven: a result where Tcl gives an error. Low harm (ztcl accepts a bad format).
- Cause: src/format.zig:183-202 and src/more.zig:1556-1573: a loop over any count of size letters, and width != 0 in place of a flag for a given width
- Fix: As reported: take one size, refuse a size other than h for c, s, n, and [, and keep a flag for a given width.

```tcl
format %hhd 300; format %llld 5; scan 300 %hhd; scan 12 %llld; scan 12 %ls; scan 12 %lc; scan ab %0c
```

### re-34: regexp (?e): an empty branch or an empty group is an error

- Level: both. Confirmed.
- Harm: wrong-error
- Tcl: 1; 1; 1
- ztcl: an error REGEXP
- Second reader: Reproduced at both levels: an error against 1 for the three patterns. re_syntax.n: an empty branch matches the empty string.
- Cause: src/regex.zig:797-798 (parseBranch): badpat for syntax .ere
- Fix: As reported: accept an empty branch when (?e) selected ERE.

```tcl
regexp {(?e)a|} x; regexp {(?e)()} x; regexp {(?e)} x
```

### re-35: regexp (?b): \{,2\} and \{\} are errors

- Level: both. Confirmed.
- Harm: wrong-error
- Tcl: aa; 1
- ztcl: an error REGEXP
- Second reader: Reproduced at both levels: an error against aa and 1. Low harm.
- Cause: src/regex.zig:838 (quantify): p.number() must give a number
- Fix: As reported: a missing minimum in a BRE bound is 0.

```tcl
regexp -inline {(?b)a\{,2\}} aaa; regexp {(?b)a\{\}} x
```

### re-36: regexp: the class [[:ascii:]] is not known

- Level: both. Confirmed.
- Harm: wrong-error
- Tcl: abc
- ztcl: an error REGEXP
- Second reader: Reproduced at both levels: an error against abc. The class is not in re_syntax.n, but regc_locale.c:1041 has it.
- Cause: src/regex.zig:90 (enum Class has no ascii)
- Fix: As reported: add .ascii (c < 128).

```tcl
regexp -inline {[[:ascii:]]+} abc
```

### re-37: regexp accepts patterns that Tcl refuses: a back reference to a (x){0} group or in a lookahead, [\d-z], and \ before a letter that is not ASCII

- Level: both. Confirmed.
- Harm: wrong-error
- Tcl: an error for each one
- ztcl: 0; 1; 1; 1
- Second reader: Reproduced at both levels: 0 1 1 1 where Tcl gives an error for each. re_syntax.n forbids a back reference in a lookahead. Low harm (ztcl accepts a bad pattern).
- Cause: src/regex.zig:1060-1065 (backref: no test of look_depth, `closed` stays set after {0}), :1284-1293 (a class may start a range), :1202 (only ASCII letters and digits are bad escapes)
- Fix: As reported.

```tcl
regexp {(a){0}b\1} b; regexp {(a)(?=\1)} aa; regexp {[\d-z]} -; regexp \\\u00e9 \u00e9
```

### re-39: string first, string last, string range do not check a bad index before an early return

- Level: both for first and last; 9.1 for range. Confirmed.
- Harm: wrong-error
- Tcl: an error for each one
- ztcl: -1; -1; {}
- Second reader: Reproduced: string first and string last with an empty needle give -1 at both levels where Tcl gives the bad index error; string range abc end+1 x gives {} at 9.1 where Tcl 9.1 fails. At 8.6 only the form that is not compiled differs (set c range; string $c ...).
- Cause: src/stringcmd.zig:754 (return before the index is read) and :674-677 (shortcut of #1610, at both levels)
- Fix: As reported: read the index first; keep the shortcut of range only at 8.6.

```tcl
string first {} abc x; string last {} abc x; string range abc end+1 x
```

### re-40: binary encode uuencode accepts any -wrapchar

- Level: both. Confirmed.
- Harm: wrong-error
- Tcl: an error (invalid wrapchar) for xy and for a text with a space
- ztcl: #86)Cxy (the space was run as " \n")
- Second reader: Reproduced at both levels: a result where Tcl gives "invalid wrapchar; will defeat decoding".
- Cause: src/more.zig:1095-1097: no check of the text
- Fix: As reported: the check of BinaryEncodeUu.

```tcl
binary encode uuencode -wrapchar xy abc; binary encode uuencode -wrapchar { } abc
```

### re-41: An index with a blank before or after its sign is accepted at level 8.6

- Level: 8.6. Confirmed.
- Harm: wrong-error
- Tcl: an error for each one (8.6.14)
- ztcl: a; c; b; c
- Second reader: Reproduced at 8.6: a, c, b, c where tclsh 8.6.14 gives the bad index error. The reference is 8.6.14 and no 8.6.16 source is on this host, so confirm with 8.6.16 before the fix; the code comment says only "Tcl 9.1 allows no space".
- Cause: src/scalar.zig:249 and :255 (parseIndex): the two tests of white space have the condition `wide`
- Fix: As reported: drop `wide` from the two tests after a run in 8.6.16.

```tcl
string index abc {1 -1}; string index abc {1+ 1}; string index abc {end- 1}; lrange {a b c} {1 + 1} end
```

### re-42: regexp and regsub accept unique prefixes of their options

- Level: both. Confirmed.
- Harm: wrong-error
- Tcl: an error for each one (the compiled regexp takes only prefixes of -nocase)
- ztcl: 1; 0; a
- Second reader: Reproduced at both levels: 1, 0, a where Tcl gives a bad option error. Low harm (ztcl accepts more).
- Cause: src/regex.zig:3042-3052 (optionName takes a unique prefix)
- Fix: As reported: only the exact names.

```tcl
set r regexp; $r -noc A a; regexp -indice A a; regsub -al A a x
```

### re-43: format %c accepts an integer outside 32 bits

- Level: both for 4294967361; 9.1 for -2147483649. Confirmed.
- Harm: minor
- Tcl: an error
- ztcl: U+FFFD
- Second reader: Reproduced: U+FFFD for 4294967361 at both levels and for -2147483649 at 9.1, where Tcl gives "integer value too large to represent". Low harm.
- Cause: src/format.zig:241-245 (src.int accepts the value, then U+FFFD)
- Fix: As reported: fail when the value does not fit the int of Tcl.

```tcl
format %c 4294967361
```

### re-44: regexp classes [:blank:] and [:print:] differ from Tcl outside ASCII

- Level: both. Confirmed.
- Harm: minor
- Tcl: 0; 1
- ztcl: 1; 0
- Second reader: Reproduced at both levels: 1 and 0 against 0 and 1. regc_locale.c:1123-1126 has only tab and space for blank, and print is the space table plus graph (string is print of U+200B is 0 in both programs; only the regexp class differs). Low harm.
- Cause: src/regex.zig:101 (.blank) and :100 (.print is ucd.isPrint)
- Fix: As reported: blank is space and tab; add the space characters of Tcl to the print class of regexp.

```tcl
regexp {[[:blank:]]} \u00a0; regexp {[[:print:]]} \u200b
```
