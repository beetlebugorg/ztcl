# Faults of the comparison with tclsh

Random and hand-made scripts ran in ztcl and in tclsh 9.1.0 and 8.6 on Linux on 2026-12-22. A second reader ran each script again and tried to refute it. "Not checked" has no second run yet. The cause and the fix are notes from reading, not proofs.

Left: the second run of the area dyn, and the area of regexp and string commands. Then one commit and one test for each fault.

The faults of channels and threads that ztcl#2597 lists are not here.

## Channels, files, clock, and encodings

### io-0: read N on a nonblocking channel loops forever and eats all memory when the last character is cut (utf-16, shiftjis and other table encodings)

- Level: both. Confirmed.
- Tcl: before / 1 / end
- ztcl: before, then about 11 s at full CPU until the 4 GB cap, and the process ends with exit status 0 and no message. Same with -encoding shiftjis and bytes a\x82
- Cause: src/chan.zig:1086-1093 decodeTable: the while loop raises `want` and decodes again while got.used < raw.len, but a cut last character never lets got.used grow. The silent exit 0 is index 47 (src/cli/main.zig:867-879).
- Fix: Leave the loop when a pass does not raise got.used. Shares the exit-0 cause with 47.

```tcl
lassign [chan pipe] a b; fconfigure $a -blocking 0 -encoding unicode; fconfigure $b -translation binary; puts -nonewline $b abc; flush $b; puts before; puts [string length [read $a 5]]; puts end
```

### io-1: gets drops a blank line: the \n after a complete CR LF at the end of the buffer is thrown away

- Level: both. Confirmed.
- Tcl: x {} y
- ztcl: x y {}
- Cause: src/chan.zig:2267-2269 readLine: after next passes the LF of the CR LF, `next >= len` is true and auto_cr is set; dropAutoLf (2217-2221) drops the next LF.
- Fix: Set auto_cr only when the LF was not taken (next == e + unit). Own cause.

```tcl
lassign [chan pipe] a b; fconfigure $a -blocking 0 -encoding utf-8; fconfigure $b -translation binary -buffering none; puts -nonewline $b x\r\n; set r [gets $a]; puts -nonewline $b \ny\n; lappend r [gets $a] [gets $a]; puts $r
```

### io-2: CR LF split between two reads gives an extra newline with iso8859-1 and table encodings

- Level: both. Confirmed.
- Tcl: x {} y
- ztcl: x {} {{} y} (a second newline; same with shiftjis; utf-8 is right). 9.1 on a file a\r\nb\r\nc with shiftjis: read 2, read 1 gives a\n, \n; Tcl a\n, b
- Cause: src/chan.zig:2433 cmdRead: auto_cr needs !c.binary, which an iso8859-1 channel fails; readTable sets none.
- Fix: Set auto_cr after each read in auto mode that ends in CR, also for iso8859-1 and in readTable. Same area as 26 and 27.

```tcl
lassign [chan pipe] a b; fconfigure $a -blocking 0 -encoding iso8859-1; fconfigure $b -translation binary -buffering none; puts -nonewline $b x\r; set r [split [read $a] \n]; puts -nonewline $b \ny; lappend r [split [read $a] \n]; puts $r
```

### io-3: open with permissions 0600 makes a file with the wrong mode

- Level: 9.1. Confirmed.
- Tcl: 0o600
- ztcl: 0o110 (600 decimal and the umask; 0640 gives 0o200): the owner cannot read or write the file
- Cause: src/chan.zig:1596 cmdOpen: int86(argv[3]) reads 0600 as decimal at level 9.1.
- Fix: Read a word of 0 and octal digits as octal for the permissions of open at each level. Own cause.

```tcl
close [open n3 w 0600]; puts [file attributes n3 -permissions]   ;# n3 must not exist
```

### io-4: Integer overflow panics in clock add, scan and format

- Level: both. Confirmed.
- Tcl: 9.1: error integer value too large to represent (8.6: a wrapped number)
- ztcl: panic: integer overflow, the process dies. Also: clock add with seconds, minutes, hours, weeks, months, years; clock scan "1 day" -base 9223372036854775807 -gmt 1; 8.6: clock format 9223372036854775807 -timezone EST5EDT
- Cause: src/clock.zig:2302, 2306, 2312 subAdd; 275 localToUtc; 107 gregorianToJd: unchecked i64 arithmetic.
- Fix: Checked add and mul with the error 'integer value too large to represent'. Same class as 5 and 6.

```tcl
clock add 0 9223372036854775807 days -gmt 1
```

### io-5: A POSIX time zone name with a long digit run panics

- Level: both. Confirmed.
- Tcl: no crash (an error, or a time in ABC)
- ztcl: panic: integer overflow; also ABC5DEF,J99999999999999999999,J1
- Cause: src/clock.zig:345 and 360 parseRule: digits accumulate in an i64 with no limit.
- Fix: Limit the digits and refuse a number out of range. Same class as 4 and 6.

```tcl
clock format 0 -timezone ABC5DEF,M3.99999999999999999999999.1,M4.1.1
```

### io-6: clock scan with %Q panics on a large star date

- Level: both. Confirmed.
- Tcl: 9.1: input string does not match supplied format
- ztcl: panic: integer overflow
- Cause: src/clock.zig:1177-1184 starSeconds (panic at 1184; called from 1808).
- Fix: Limit the digits of the stardate and use checked arithmetic. Same class as 4 and 5.

```tcl
clock scan "Stardate 9000000000000000000.1" -format %Q -gmt 1
```

### io-7: clock scan -format %Z accepts a zone name and ignores it, so the time is wrong by hours

- Level: both. Confirmed.
- Tcl: 1000028760
- ztcl: 999999960 (same for EST, MST, EDT, CEST, BST, and for %z)
- Cause: src/clock.zig:1839-1860 Scan.apply 'z','Z': a name other than gmt, utc, or one letter sets no offset.
- Fix: Look the name up in the legacy zone table of the free scan; error for an unknown name. Shares the table with 42.

```tcl
clock scan {2001-09-09 01:46 PST} -format {%Y-%m-%d %H:%M %Z} -gmt 1
```

### io-8: zlib stream add returns an empty string in place of the output

- Level: both. Confirmed.
- Tcl: 789c4b4c4a0600024d0127
- ztcl: an empty line; the data comes only from a later get
- Cause: src/zlib.zig:924-925 streamCmd: after feed it returns Value.empty for add as for put.
- Fix: For add, return the data of get after feed. Own cause.

```tcl
set s [zlib stream compress]; puts [binary encode hex [$s add -finalize abc]]
```

### io-9: A child of exec inherits an ignored SIGPIPE

- Level: both. Confirmed.
- Tcl: 1,child killed: write on pipe with no readers
- ztcl: 0, Also exec yes | head -1 gives 'yes: standard output: Broken pipe' in place of a child that dies by the signal; a program that does not check its writes never ends
- Cause: src/sys.zig:618-624 ignorePipeSignal (called at src/cli/main.zig:793, 1006, 2436); the child branch before execve at src/proc.zig:930 does not restore SIGPIPE.
- Fix: Set SIGPIPE to SIG_DFL in the child before execve (and for posix_spawn on macOS). Own cause.

```tcl
puts [catch {exec sh -c {kill -PIPE $$}} e],$e
```

### io-10: .. is folded as text, so a path through a missing folder, a file or a symbolic link names the wrong file

- Level: both. Confirmed.
- Tcl: 0,
- ztcl: 1,nope/../one.tcl and more. open nope/../x and file exists a.txt/.. succeed too. With lk a link to d1/sub: file exists lk/../sub is 1 in Tcl and 0 in ztcl, and glob lk/../* lists the current folder
- Cause: src/fsroot.zig:362-371 fold and 953-960: `..` takes the last part off as text also in host mode.
- Fix: In host mode keep the `..` parts in the path given to the system calls. Also the cause of the glob a.txt/.. part of 50.

```tcl
puts [file exists nope/..],[glob -nocomplain nope/../*.tcl]   ;# nope does not exist
```

### io-11: During a background chan copy, gets, read and puts on the busy channels are allowed and take the data

- Level: both. Confirmed.
- Tcl: 1,error reading "file5": device or resource busy / 6
- ztcl: 0,abcdef / 0 (the copy writes nothing)
- Cause: src/chan.zig:2935-2936: copying() (478) is checked only in fcopy, not in cmdGets, cmdRead, or writeText.
- Fix: Give EBUSY in gets, read, and puts when copying() is true for that side. Own cause.

```tcl
set f [open zz wb]; puts -nonewline $f abcdef; close $f; set i [open zz]; set o [open nn w]; chan copy $i $o -command {set v}; puts [catch {gets $i} e],$e; vwait v; puts $v
```

### io-12: chan copy counts bytes of the input, not characters

- Level: both. Confirmed.
- Tcl: 11
- ztcl: 12; a UTF-8 text of 5 characters to a shiftjis file gives 9, Tcl 5
- Cause: src/chan.zig:3015 copyData: total adds r.used or chunk.len (raw bytes) in each branch but the one with -size at level 9.
- Fix: Count the characters of the decoded text; bytes only when both sides are binary. Same function as 13 and 14.

```tcl
set f [open a wb]; puts -nonewline $f abc\ndef\r\nghi; close $f; set i [open a]; set o [open b w]; puts [chan copy $i $o]
```

### io-13: chan copy at level 8.6 between a UTF-8 channel and a binary channel corrupts the text

- Level: 8.6. Confirmed.
- Tcl: e38182
- ztcl: 42; the other way, binary input to a utf-8 output, ztcl writes c3a3c281c282 and Tcl e38182
- Cause: src/chan.zig:3015 copyData: the rule for a binary side applies only with from.enc or to.enc set; utf-8 has enc == null and goes to writeText, which truncates.
- Fix: Apply the 8.6 rule when one side is utf-8 and the other is binary. Same function as 12 and 14.

```tcl
set f [open u wb]; puts -nonewline $f \xe3\x81\x82; close $f; set i [open u]; fconfigure $i -encoding utf-8; set o [open b w]; fconfigure $o -translation binary; chan copy $i $o; close $o; set f [open b rb]; puts [binary encode hex [read $f]]
```

### io-14: chan copy loses the text before an invalid byte

- Level: 9.1. Confirmed.
- Tcl: the good text before the byte is written (run with \u3042\n\u3044\xff!: e381820ae38184)
- ztcl: 0, the output is empty
- Cause: src/chan.zig:3015 copyData: the error of decode or decodeTable goes up before the text before the bad byte is written.
- Fix: Write the text before the invalid byte, then give the error. Same function as 12 and 13.

```tcl
set f [open u wb]; puts -nonewline $f ab\xff!; close $f; set i [open u]; fconfigure $i -encoding utf-8; set o [open b w]; catch {chan copy $i $o}; close $o; puts [file size b]
```

### io-15: A strict iso8859-1 file channel writes ? for a character that it cannot encode, with no error

- Level: 9.1. Confirmed.
- Tcl: error writing: invalid or incomplete multibyte or wide character (EILSEQ)
- ztcl: no error, the file has ?
- Cause: src/chan.zig:1386 writeBytes: strict9 is false when enc_name is set and the script gave no -profile.
- Fix: Use the default profile strict for iso8859-1 too, and change the test of 355c7ef5; or list the difference in docs/reference/chan.tcl. Own cause.

```tcl
set f [open zz w]; puts $f \u3042; close $f   ;# LANG unset: system encoding iso8859-1
```

### io-16: Pipes, sockets and reflected channels ignore the system encoding

- Level: both. Confirmed.
- Tcl: iso8859-1,iso8859-1
- ztcl: utf-8,iso8859-1. The same for chan pipe, socket, chan create, and stdin. open |... writes c3a9 for \u00e9 where Tcl writes e9; exec also passes an argument \u00e9 as c3 a9
- Cause: src/chan.zig:1631: only the open of a file calls setEncoding with sys_encoding; adopt (pipes, sockets) and src/chanrefl.zig create do not.
- Fix: Set the system encoding in adopt, in chanrefl create, and for stdin; encode the arguments of exec. Own cause.

```tcl
puts [fconfigure [open "|cat"] -encoding],[encoding system]   ;# LANG unset
```

### io-17: A new socket writes lf, not crlf, and says {auto lf}

- Level: both. Confirmed.
- Tcl: auto crlf
- ztcl: auto lf
- Cause: src/chan.zig adopt: output stays lf for a socket; only fconfigure -translation auto (2846) gives crlf.
- Fix: Set output = .crlf where kind becomes .socket. Own cause.

```tcl
set S [socket -server {apply {{c h p} {set ::c $c}}} -myaddr 127.0.0.1 0]; set k [socket 127.0.0.1 [lindex [fconfigure $S -sockname] 2]]; vwait c; puts [fconfigure $k -translation]
```

### io-18: UTF-16BE, UTF-32, UCS-2 and CESU-8 are not known as a channel encoding

- Level: 9.1. Confirmed.
- Tcl: no error
- ztcl: unknown encoding "utf-16be"; also cesu-8, ucs-2, ucs-2be, ucs-2le, utf-32, utf-32be, utf-32le. encoding convertto knows them
- Cause: src/enc.zig:925-927 forChannel: only unicode, utf-16, utf-16le map to .utf16.
- Fix: Add the forms of encuni.zig as channel encodings. Own cause.

```tcl
set f [open zz w]; fconfigure $f -encoding utf-16be
```

### io-19: A strict utf-8 or utf-16 channel writes a lone surrogate

- Level: 9.1. Confirmed.
- Tcl: error EILSEQ
- ztcl: no error, the file has ED A0 80; -profile replace also writes ED A0 80 where Tcl writes EF BF BD
- Cause: src/chan.zig:1378-1386 writeBytes (no surrogate check for utf-8) and src/enc.zig fromUtf .utf16.
- Fix: Check surrogates by the profile in both paths. Same class as 22 and 23.

```tcl
set f [open zz w]; fconfigure $f -encoding utf-8; puts $f abc\ud800def
```

### io-20: A strict utf-16 channel accepts an odd last byte and a lone surrogate

- Level: 9.1. Confirmed.
- Tcl: error EILSEQ
- ztcl: a and U+FFFD; a lone surrogate comes back as it is
- Cause: src/enc.zig toUtf .utf16 (about 948-973): never sets st.fail, ignores st.profile.
- Fix: Set st.fail for strict; U+FFFD only for replace. Own cause.

```tcl
set f [open zz wb]; puts -nonewline $f a\0b; close $f; set f [open zz]; fconfigure $f -encoding utf-16le; read $f
```

### io-21: encoding convertfrom -profile tcl8 maps bytes 0x80 to 0x9F to C1 controls for table encodings

- Level: 9.1. Confirmed.
- Tcl: 8364 (U+20AC)
- ztcl: 128 (U+0080); also cp932, big5, euc-jp, tis-620 and more, and on a channel with -profile tcl8
- Cause: src/enc.zig:979 and 991 toUtf .table: ch = b.
- Fix: Use encuni.tcl8Byte(b) at level 9. Own cause.

```tcl
scan [encoding convertfrom -profile tcl8 shiftjis \x80] %c
```

### io-22: encoding convertto utf-8 with -profile replace keeps a surrogate

- Level: 9.1. Confirmed.
- Tcl: efbfbd
- ztcl: eda080
- Cause: src/enc.zig:278-286 encode, utf-8: only strict looks at surrogates.
- Fix: Write U+FFFD for each surrogate with replace. Same branch as 23, same class as 19.

```tcl
binary encode hex [encoding convertto -profile replace utf-8 \ud800]
```

### io-23: encoding convertto -failindex utf-8 loses the converted start

- Level: 9.1. Confirmed.
- Tcl: a (fi is 1)
- ztcl: empty string (fi is 1)
- Cause: src/enc.zig:284: returns text[0..0].
- Fix: Return the text up to the byte offset of the surrogate. Same branch as 22.

```tcl
encoding convertto -failindex fi utf-8 a\ud800
```

### io-24: CESU-8 decodes overlong forms

- Level: 9.1. Confirmed.
- Tcl: two U+FFFD
- ztcl: w
- Cause: src/encuni.zig:111-121 nextChar and decodeCesu (about 261): overlong forms pass.
- Fix: Refuse a two-byte form below 0x80 (but C0 80) and a three-byte form below 0x800. Own cause.

```tcl
encoding convertfrom -profile replace cesu-8 \xc1\xb7
```

### io-25: -translation binary with -profile tcl8 or replace writes the low byte of a wide character

- Level: 9.1. Confirmed.
- Tcl: a?
- ztcl: aB
- Cause: src/chan.zig:1386-1427 writeBytes: a wide character on a binary channel with a profile other than strict goes out as its low byte.
- Fix: Write ? at level 9 when the profile is not strict. Same function as 15.

```tcl
set f [open zz w]; fconfigure $f -translation binary -profile replace; puts -nonewline $f a\u3042; close $f; set f [open zz rb]; puts [read $f]
```

### io-26: read of CR LF by count takes the LF at once: tell and seek current differ

- Level: both. Confirmed.
- Tcl: 2 / 2
- ztcl: 3 / 1
- Cause: src/chan.zig charSpan (about 2313): CR LF is one unit in auto mode.
- Fix: End the span after the CR and set auto_cr. Same area as 2 and 27.

```tcl
set f [open zz wb]; puts -nonewline $f a\r\nb; close $f; set f [open zz]; read $f 2; puts [tell $f]; seek $f 0 current; puts [string length [read $f]]
```

### io-27: A nonblocking read with -translation crlf returns a CR whose LF has not come

- Level: both. Confirmed.
- Tcl: x Ny
- ztcl: xR Ny
- Cause: src/chan.zig:2412-2428 cmdRead: only a cut UTF-8 character is held back, not a last CR in the mode crlf; readTable the same.
- Fix: Keep a last CR in the buffer when input is .crlf and the end of file has not come. Same area as 2 and 26.

```tcl
lassign [chan pipe] a b; fconfigure $a -blocking 0 -translation crlf; fconfigure $b -translation binary; puts -nonewline $b x\r; flush $b; set r [list [read $a]]; puts -nonewline $b \ny; flush $b; lappend r [read $a]; puts [string map {\r R \n N} $r]
```

### io-28: chan truncate keeps the read-ahead, so gets returns data that is cut off

- Level: 9.1. Confirmed.
- Tcl: d
- ztcl: defghi
- Cause: src/chan.zig chanTruncate (about 3409-3419): flushOut, no dropReadAhead (1296).
- Fix: Call dropReadAhead before the truncate. Own cause; the level is both.

```tcl
set f [open zz wb]; puts -nonewline $f abc\ndefghi\njkl\n; close $f; set f [open zz r+]; gets $f; chan truncate $f 5; puts [gets $f]
```

### io-29: The gzip header of -headerVar, -header and stream header has a false crc and type

- Level: both. Confirmed.
- Tcl: crc 1 os 0 size 1 type text
- ztcl: crc 3904355907 os 0 size 1 time 0 type binary (crc is the CRC-32 of the data, type is always binary)
- Cause: src/zlib.zig:516 gunzip: the header dict is built from the data CRC and a constant type.
- Fix: Read FHCRC and FTEXT of the flag byte, leave time out when 0, and fill the header of a stream. Own cause.

```tcl
zlib gunzip [zlib gzip a -header {type text crc 1}] -headerVar h; puts [lsort -stride 2 $h]
```

### io-30: zlib takes characters above U+00FF with no error

- Level: 9.1. Confirmed.
- Tcl: 1,expected code point values below 0xff but value at byte offset 1 was 0x100
- ztcl: 0,1027557401; zlib compress \u3042 packs the low byte (data loss)
- Cause: src/zlib.zig:210-213 bytesOf: toBytes truncates at each level.
- Fix: At level 9 fail with TCL VALUE BYTES for a character above 0xFF. Own cause.

```tcl
puts [catch {zlib crc32 a\u0100} e],$e
```

### io-31: zlib push does not check the direction of the channel

- Level: both. Confirmed.
- Tcl: 1 (decompression may only be applied to readable channels)
- ztcl: 0; zlib push gzip on a read-only channel also succeeds, and zlib push gzip -dictionary is accepted
- Cause: src/zlib.zig pushCmd (about 1112-1139): no check of the direction; -dictionary accepted for gzip.
- Fix: Check readable and writable for the mode; refuse -dictionary for gzip and gunzip. Own cause.

```tcl
puts [catch {set f [open zz w]; zlib push gunzip $f} e]
```

### io-32: glob with no wildcard does not find a dangling symbolic link

- Level: both. Confirmed.
- Tcl: lnk
- ztcl: empty (glob lnk* finds it)
- Cause: src/filecmd.zig:1555-1562 globWalk: the literal path is checked with a stat that follows the link.
- Fix: Use lstat for the last name of the literal run. Same class as 34.

```tcl
exec ln -s nowhere lnk; puts [glob -nocomplain lnk]
```

### io-33: glob -directory {} finds nothing

- Level: both. Confirmed.
- Tcl: a.txt
- ztcl: empty (8.6 with no -nocomplain: an error)
- Cause: src/filecmd.zig:1689 and 1705: an empty -directory makes the path /pattern.
- Fix: Take an empty -directory as the current folder. Own cause.

```tcl
close [open a.txt w]; puts [glob -nocomplain -directory {} *.txt]
```

### io-34: file copy of a dangling symbolic link fails

- Level: both. Confirmed.
- Tcl: link
- ztcl: no such file or directory
- Cause: src/filecmd.zig:610 renameOrCopy: the source is looked up with stat before isLinkName and copyLinkOne (587).
- Fix: Test isLinkName(source) (lstat) before the stat, for copy and rename. Same class as 32.

```tcl
exec ln -s nowhere lk; file copy lk lk2; puts [file type lk2]
```

### io-35: A local time in a DST gap is resolved to the wrong side for zones at or east of Greenwich

- Level: both. Confirmed.
- Tcl: 1711843200
- ztcl: 1711846800; clock scan {2024-03-31 01:30} with -validate 0, :Pacific/Apia 2011-12-30 and CET-1CEST differ too
- Cause: src/clock.zig:273-281 localToUtc: in a gap it falls back to the first guess `a`.
- Fix: Take the offset in force at UTC = local time first, as ConvertLocalToUTC of Tcl. Own cause.

```tcl
clock add 1711674000 2 days -timezone :Europe/London
```

### io-36: clock scan -format does not take a missing month and day from the base

- Level: 9.1. Confirmed.
- Tcl: 168307200
- ztcl: 157766400; also %m, %y, %b, %C, %g, %G and {%Y %m}
- Cause: src/clock.zig:2026-2029 subScan: month 1 and day 1 when a year was read.
- Fix: At level 9.1 take the missing month and day from the base. Own cause.

```tcl
clock scan 1975 -format %Y -base 200000000 -gmt 1
```

### io-37: clock scan takes the base date in the wrong zone when the input has %z

- Level: 8.6. Confirmed.
- Tcl: 200021400
- ztcl: 199935000 (one day less)
- Cause: src/clock.zig subScan (1985-2040): baseFields uses the zone of the options, not the scanned offset.
- Fix: At level 8.6 use the scanned offset for the base date. Own cause.

```tcl
clock scan {07:00 +0530} -format {%H:%M %z} -base 200000000 -gmt 1
```

### io-38: clock uses 1582 for the change to the Gregorian calendar, Tcl 9.1.0 uses 1752

- Level: 9.1. Confirmed.
- Tcl: 1700-11-23
- ztcl: 1700-12-04 (docs/reference/clock.tcl states 1582, so check the intent)
- Cause: src/clock.zig:768 root_keys GREGORIAN_CHANGE_DATE 2299161 and 838 changeDate.
- Fix: Use 2361222 for format, scan, and add at level 9.1, or add a `difference` to docs/reference/clock.tcl. The owner must decide. Own cause.

```tcl
clock format -8491200748 -gmt 1 -format %Y-%m-%d
```

### io-39: %O fields lose the leading zero

- Level: both. Confirmed.
- Tcl: 01
- ztcl: 1
- Cause: src/clock.zig:755-769 root_keys has no LOCALE_NUMERALS; the numeral code at 876 falls back to a plain number.
- Fix: Add the numerals 00 to 99 to the root locale. Own cause.

```tcl
clock format 0 -format %Om -gmt 1
```

### io-40: %p with no hour adds 12 hours

- Level: 9.1. Confirmed.
- Tcl: 157852800
- ztcl: 157896000
- Cause: src/clock.zig:2033-2039 subScan: f.pm with no hour sets h = 0 + 12.
- Fix: At level 9.1 use the meridian only when an hour field was read. Own cause.

```tcl
clock scan {1975-01-02 PM} -format {%Y-%m-%d %p} -gmt 1
```

### io-41: clock scan rejects hour 0 with am or pm

- Level: 9.1. Confirmed.
- Tcl: a time, no error
- ztcl: error invalid time (hour); also free scan "0:30 am" and {17 05 PM} with {%H %I %p}
- Cause: src/clock.zig:2095-2098 validFields: h < 1 for the 12-hour field, and pm with an hour above 12.
- Fix: Accept 0 in the 12-hour field at level 9.1, and check only the hour field in use. Own cause.

```tcl
clock scan {0:40 PM} -format {%I:%M %p} -gmt 1 -base 0
```

### io-42: Legacy zone names are not valid for -timezone

- Level: 9.1. Confirmed.
- Tcl: 17:46:40
- ztcl: error time zone "PST" not found; also gmt, utc, est, CEST, BST, EDT, Z
- Cause: src/clock.zig:608-650 findZone: no table of the legacy names.
- Fix: Look up the legacy table of the free scan in findZone at level 9.1. Shares the table with 7.

```tcl
clock format 1000000000 -timezone PST -format %H:%M:%S
```

### io-43: clock scan -format accepts fields that are too short and separators that are absent

- Level: both. Confirmed.
- Tcl: error: input string does not match supplied format (each)
- ztcl: a time for each
- Cause: src/clock.zig num() (about 1518): no minimum of digits; 290-325 parseOffset takes 1 to 5 digits; 1608-1625 and 1697: white space of the format is optional.
- Fix: Require 4 digits for %Y and %G, 2 or 4 for an offset; at 8.6 one space for %n, %t, and a space. Own cause.

```tcl
clock scan 100 -format %Y -gmt 1; clock scan {05:00 +5} -format {%H:%M %z} -gmt 1; clock scan 1975-01-02x -format %Y-%m-%d%nx -gmt 1
```

### io-44: clock scan does not split digits between fields at level 8.6

- Level: 8.6. Confirmed.
- Tcl: 199958526
- ztcl: error input string does not match supplied format; also 197512 with %Y%m%d
- Cause: src/clock.zig:1651: lookAhead (1430) runs only for 9.1.
- Fix: Give each field its minimum of digits at level 8.6 too. Own cause.

```tcl
clock scan 0826 -format %H%M%S -base 200000000 -gmt 1
```

### io-45: clock scan does not take prefixes of AM, PM, day and month names

- Level: both. Confirmed.
- Tcl: a time
- ztcl: error input string does not match supplied format; 8.6 also Monda for %A and Febru for %B
- Cause: src/clock.zig:1751-1762 and word(): only the full text matches.
- Fix: Match a unique prefix as Tcl does (names: 8.6 only). Own cause.

```tcl
clock scan {12 P} -format {%I %p} -gmt 1 -base 0
```

### io-46: The free clock scan of 9.1 rejects and accepts other forms than Tcl

- Level: 9.1. Confirmed.
- Tcl: 157852800
- ztcl: syntax error. ztcl accepts day, a day, T03:04, {2 Jan last day}, {19750102 +0100}, which Tcl rejects; {+0100 12:00} gives 199969200 and Tcl 199936800. 8.6: +5 gives 199982000 and Tcl 199999700
- Cause: src/clockfree.zig Parser.item (about 366): not read line by line; the grammar differs from tclGetDate.y of 9.1.
- Fix: Compare the grammar with tclGetDate.y of 9.1 case by case. Several small causes in one file.

```tcl
clock scan {19750102 GMT} -gmt 1
```

### io-47: ztcl ends with exit status 0 and no message when it runs out of memory

- Level: both. Confirmed.
- Tcl: message 'unable to alloc' on stderr, and the script stops with a failure
- ztcl: no output, exit status 0, so a caller sees a success
- Cause: src/cli/main.zig:867-879 tclshError: an error other than TclError (OutOfMemory) falls to leave(it, 0) with no message; called from 860 and 864.
- Fix: In tclshError print the error name and leave with 1. Also the cause of the silent exit 0 of index 0.

```tcl
proc f {} {set l {}; while 1 {lappend l [string repeat x 100000000]}}; puts [catch f e]; puts after   ;# with ulimit -v 4000000
```

### io-48: utf-16 channel with -eofchar stops at a byte that is not on a unit border

- Level: 9.1. Confirmed.
- Tcl: 3 (all characters)
- ztcl: stops at the byte 0x61
- Cause: src/chan.zig:1024-1030 cutAtEof: indexOfScalarPos on the raw bytes.
- Fix: For utf-16 (and other multi-byte encodings) match the eof character on a unit border. Own cause.

```tcl
set f [open zz wb]; puts -nonewline $f \r\0a\nb\0; close $f; set f [open zz]; fconfigure $f -encoding utf-16le -eofchar a; puts [string length [read $f]]
```

### io-49: fblocked is 0 after a nonblocking read that took all the data

- Level: both. Confirmed.
- Tcl: 1
- ztcl: 0
- Cause: src/chan.zig:2396-2403 cmdRead: the loop stops at a short read and does not set c.blocked.
- Fix: Set c.blocked when a nonblocking read stops short of its count or of the end. Own cause.

```tcl
lassign [chan pipe] a b; fconfigure $a -blocking 0; puts -nonewline $b abc; flush $b; read $a; puts [fblocked $a]
```

### io-50: Small differences of glob and file names

- Level: both. Confirmed.
- Tcl: empty / a/b / native / empty
- ztcl: a.txt/.. / a//b / native root / ../ ./
- Cause: src/filecmd.zig globWalk (about 1570), nativename (about 1021), file system (about 1060); the glob a.txt/.. part is the fold of src/fsroot.zig:362 (index 10).
- Fix: Skip . and .. for a pattern with no leading dot, normalize in nativename, give `native` alone in host mode. One part shares the cause of 10.

```tcl
close [open a.txt w]; puts [glob -nocomplain a.txt/..]; puts [file nativename a//b]; puts [file system a.txt]; puts [glob -nocomplain -types hidden */]
```

### io-51: Small differences of clock format

- Level: both. Confirmed.
- Tcl: C.E. / Stardate -277306.0 / CET
- ztcl: AD / Stardate 00306.1 / CEST
- Cause: src/clock.zig:1170-1173 starDate: @max(d.year - 1946, 0).
- Fix: Print the signed year difference in %Q. Drop the other two parts. Own cause.

```tcl
clock format 0 -format %EE -gmt 1 -locale en; clock format -9487990085 -format %Q -gmt 1; clock format [expr {130*31556952+190*86400}] -timezone CET-1CEST -format %Z
```

### io-53: exec and open | give an error code of NONE where Tcl gives TCL OPERATION EXEC

- Level: both. Confirmed.
- Tcl: TCL OPERATION EXEC PIPESYNTAX
- ztcl: NONE; the same for a last word > < << 2>, a channel not open for writing, and zlib level and buffer size (TCL VALUE COMPRESSIONLEVEL, BUFFERSIZE)
- Cause: src/proc.zig cmdExec plan errors use it.fail; src/zlib.zig:226 and 232.
- Fix: Use failCode with the code of Tcl. Own cause.

```tcl
catch {exec echo |} m o; puts [dict get $o -errorcode]
```

## Numbers, lists, and dicts

### num-0: lsearch -stride with an empty -index list panics

- Level: 9.1. Confirmed.
- Tcl: 0
- ztcl: panic: index out of bounds: index 0, len 0 (process aborts)
- Cause: src/listcmd.zig:415-416: `if (stride > 1) if (path) |p| { index(it, p[0], stride)` reads p[0] of an empty -index path.
- Fix: Confirmed: take the group index only when p.len > 0 (treat an empty path as no path). Fault 17 has the same cause (an empty -index path is not null).

```tcl
lsearch -stride 2 -index {} {a b} a
```

### num-1: dict update does not unset the variable of a missing key, so an old value is written into the dict

- Level: both. Confirmed.
- Tcl: a 1
- ztcl: a 1 b 5
- Cause: src/dict.zig:983-985: `if (try lookup(...)) |at| try it.setVar(...)` has no else branch, so the variable keeps its old value and writeBack (989) stores it.
- Fix: Confirmed: unset the variable when the key is missing, before the body runs.

```tcl
set d {a 1}; set x 5; dict update d b x {}; set d
```

### num-2: scan wraps an integer out of range where Tcl 9.1 clamps it, and %u of a negative integer has 32 bits

- Level: 9.1. Confirmed.
- Tcl: -2147483648
- ztcl: 2147483647
- Cause: src/more.zig:1729-1732 (narrow: `fits` tests only the magnitude, then bit-casts the negated low 32 bits; %u widens from u32) and 1747-1752 (the 64-bit branch bit-casts u64 to i64 with no clamp).
- Fix: Corrected: at 9.x, a negative text with magnitude > 2^31 gives minInt(i32); a magnitude that fits u32 with no sign still wraps; for the 64-bit sizes clamp to the i64 range when n > maxInt(i64) (min for a sign); %u of a negative integer gives the 64-bit unsigned form. Keep 8.6 as it is.

```tcl
scan -2147483649 %d
```

### num-3: ldexp of zero gives a number that is not zero

- Level: 9.1. Confirmed.
- Tcl: 0.0
- ztcl: 1.56575653125701e-294
- Cause: src/math9.zig:272-276 cmdLdexp passes x = 0 to std.math.ldexp, which gives a wrong result for zero.
- Fix: Confirmed: return x for 0, an infinity, or NaN before std.math.ldexp.

```tcl
expr {ldexp(0,100)}
```

### num-4: acosh of a large negative number gives a value in place of a domain error

- Level: 9.1. Confirmed.
- Tcl: error: domain error: argument not in valid range
- ztcl: a number, -5.9748...
- Cause: src/math9.zig:150-152: acosh calls std.math.acosh with no test of x < 1.
- Fix: Confirmed: return NaN when x < 1, so the common check gives the domain error.

```tcl
expr {acosh(-29152.656918928333)}
```

### num-5: log10 of a subnormal number is wrong from about the 11th digit

- Level: both. Confirmed.
- Tcl: -310.0
- ztcl: -309.9999999626766
- Cause: src/libm/libm.zig:647-649 and 660: after `x *= 0x1.0p54` only hx is loaded again; line 660 `ix = (hx << 32) | (ix & 0xFFFFFFFF)` takes the low word of the number before the scaling.
- Fix: Confirmed: `ix = @bitCast(x)` after the scaling, and hx from it. Check log2 and log1p of the same file for the pattern.

```tcl
expr {log10(1e-310)}
```

### num-6: A list value with one element is accepted as a number when the text of the list is not a number

- Level: both. Confirmed.
- Tcl: error: cannot use a list as left operand of "+" (8.6: can't use non-numeric string as operand of "+")
- ztcl: 6
- Cause: src/expr.zig:586-589 numberOf: `while (cur == .list) { if (len != 1) return null; cur = items[0]; }` takes the element with no test that the text of the list equals the text of the element.
- Fix: Confirmed: unwrap only when the element needs no quoting as a list item (else parse the text of the list). Fault 7 uses the same function.

```tcl
expr {[list { 5}]+1}
```

### num-7: expr does not change a one-element list result to its number form

- Level: both. Confirmed.
- Tcl: 16
- ztcl: 0x10
- Cause: src/expr.zig:614-617 numberForm: only `.str` goes through numberOf; `else => v` gives a .list back as it is.
- Fix: Confirmed: send a .list of length 1 through numberOf too, with the quoting test of fault 6.

```tcl
expr {[list 0x10]}
```

### num-8: The text of a number literal is lost through ?:, ** and parentheses

- Level: both. Confirmed.
- Tcl: 1
- ztcl: 0
- Cause: src/expr.zig:289-296 literalText puts the text back only on a node that is the literal itself; a literal in parentheses or in a branch of ?: stays a number, and numberForm (618) then also refuses the NaN literal. pow (expr.zig:932) and the big % make a new integer.
- Fix: Corrected: keep the text for a literal in parentheses and in the branches of a ternary (the NaN case too); for x**1, and at 9.x for a % with the dividend as the result, return the operand value. One cause for the four scripts.

```tcl
expr {(1 ? 0x10 : 2) eq "0x10"}
```

### num-9: Unary plus on a NaN literal gives no error

- Level: both. Confirmed.
- Tcl: error: cannot use non-numeric floating-point value "NaN" as operand of "+"
- ztcl: 1
- Cause: src/expr.zig:355-365 unary(): `.double => ... else if (o == .pos) return a` (and the negation) folds the sign into a NaN literal, so the unary operator never runs.
- Fix: Confirmed: do not fold when the double literal is NaN, for + and for -.

```tcl
expr {(+(NaN)) ne 1}
```

### num-12: lsearch -subindices gives no index path with -bisect or with no match

- Level: both. Confirmed.
- Tcl: 1 1
- ztcl: 1
- Cause: src/listcmd.zig:547-552 (the return of -bisect) and 484-485, 554 (the returns of -1) do not use `subindices`; only the match path at about 530-543 does.
- Fix: Confirmed: build the result of -bisect and of no match with the code of a normal match (append the -index path; at 9.x the key for -inline).

```tcl
lsearch -bisect -subindices -index 1 {{a 1} {b 2}} 2
```

### num-13: linsert with the index e or en inserts before the last element

- Level: 8.6. Confirmed.
- Tcl: a b X
- ztcl: a X b
- Cause: src/listcmd.zig:251 spliceOf: `if (std.mem.startsWith(u8, str, "end")) i +|= 1` while the index parse (scalar.parseIndex through listcmd.zig:50) accepts the prefixes e and en at 8.6, also with an offset.
- Fix: Confirmed: take the from-end flag from the parse for the +1, and in the parse refuse a prefix of end that has an offset.

```tcl
linsert {a b} en X
```

### num-14: format has no %a and %A

- Level: 9.1. Confirmed.
- Tcl: 0x1.8p+0
- ztcl: error: bad field specifier "a"
- Cause: src/format.zig:213: the conversion set "diuxXobcsfeEgG" has no a and A.
- Fix: Confirmed: add %a and %A at level 9.x, or list it in 'What is not done' of docs/tcl91.md.

```tcl
format %a 1.5
```

### num-15: lsearch -regexp does not check the pattern when no element is compared

- Level: both. Confirmed.
- Tcl: error: cannot compile regular expression pattern: parentheses () not balanced
- ztcl: -1
- Cause: src/listcmd.zig:491-497: the pattern goes to regex.matches only in the loop over the elements, which does not run for an empty list or a start past the end.
- Fix: Confirmed: compile the pattern once before the loop and before each early return.

```tcl
lsearch -regexp {} (
```

### num-16: lsearch reads a typed pattern before it checks -start past the end

- Level: both. Confirmed.
- Tcl: -1
- ztcl: error: expected integer but got "abc"
- Cause: src/listcmd.zig:425-426 read want_i and want_f before the -start code at 427-433.
- Fix: Confirmed: compute the start first and return the no-match result when it is at or past the end, then read the typed pattern.

```tcl
lsearch -integer -exact -start 5 {1 2} abc
```

### num-17: lsearch -subindices accepts an empty -index

- Level: both. Confirmed.
- Tcl: error: -subindices cannot be used without -index option
- ztcl: -1
- Cause: src/listcmd.zig:408: `if (subindices and path == null)`; `-index {}` gives a path of length 0, not null. That line also has no error code.
- Fix: Confirmed: refuse a path of length 0 too. Same cause as fault 0: make an empty -index path null where the option is parsed, which fixes both.

```tcl
lsearch -subindices -index {} {{a 1} {b 2}} 3
```

### num-18: lsort -stride checks the group index of an empty list

- Level: both. Confirmed.
- Tcl: empty string
- ztcl: error: when used with "-stride", the leading "-index" value must be within the group
- Cause: src/more.zig:568-574: the check of idx[0] against the stride runs with no test that the list has elements.
- Fix: Confirmed: return the empty list (after the stride and length checks) before the check of the index.

```tcl
lsort -stride 2 -index 2 {}
```

### num-19: string range does not read a bad last index when the first is end+1

- Level: 9.1. Confirmed.
- Tcl: error: bad index "foo": must be integer?[+-]integer? or end?[+-]integer?
- ztcl: empty string
- Cause: src/stringcmd.zig:674-677: the early return for a first index of end+N has no test of the level.
- Fix: Confirmed: use the early return only when !it.tcl9().

```tcl
string range abcdef end+1 foo
```

### num-20: lgamma loses digits near 1 and 2

- Level: 9.1. Confirmed.
- Tcl: -5.334282684674405e-10
- ztcl: -5.334283016724095e-10
- Cause: src/math9.zig:196-198: lgamma calls std.math.lgamma(f64, x), which loses digits near the roots 1 and 2.
- Fix: Confirmed: an lgamma_r with the polynomials around 1 and 2 (the FreeBSD/musl form, MIT/BSD) in src/libm.

```tcl
expr {lgamma(1.0000000009241403)}
```

### num-21: dict remove, dict update, lremove, and lreverse rewrite the text of a value that they do not change

- Level: both. Confirmed.
- Tcl: a 1 a 2
- ztcl: a 2
- Cause: src/dict.zig:891-897 (dict remove always goes through applyEdits on pairs()), src/dict.zig:798-812 writeBack (dict update writes with no edit), src/tcl9.zig:641 cmdLremove, src/listcmd.zig:228 cmdLreverse: each makes a new list or dict when nothing changes.
- Fix: Confirmed, with the levels: return the argument itself when no key or element goes (dict remove, lremove, lreverse of 0 or 1 element at 9.x only); dict update writes nothing when no edit applies, at both levels.

```tcl
dict remove {a 1 a 2} c
```

### num-23: An integer above 64 bits in lsort -integer and lsearch -integer has another errorCode

- Level: 9.1. Confirmed.
- Tcl: ARITH IOVERFLOW {integer value too large to represent}
- ztcl: TCL VALUE NUMBER
- Cause: src/listcmd.zig:425 and 500 (lsearch) and the key parse of lsort in src/more.zig use it.int (src/interp/convert.zig:93-95, failInt), which at 9.1 gives one error for text that is no number and for an integer above 64 bits; cmds.zig:712 and int86 (convert.zig:102) have the IOVERFLOW form.
- Fix: Confirmed: in these two commands give ARITH IOVERFLOW with 'integer value too large to represent' when bigint.isIntegerText is true for the text, at both levels.

```tcl
catch {lsort -integer {18446744073709551616 3}}; set errorCode
```

## Interpreters, traces, namespaces, and TclOO

### dyn-0: A hidden command that deletes its own interpreter segfaults

- Level: both. Not checked.
- Tcl: 1 (errorcode TCL IDELETE)
- ztcl: Segmentation fault, src/child.zig:1218 in invokeHidden. Also `s hide A; interp invokehidden s A` (Tcl: 0 {}), and a hidden `set` whose write trace deletes s
- Cause: child.zig:1226-1249 invokeHidden: `defer target.capabilities = caps` (:1228) runs after `leave(it, target, s)`, which releases the doomed child. The defer writes into freed memory.
- Fix: Restore target.capabilities before leave(), not in a defer.

```tcl
interp create s; interp alias s A {} interp delete s; s eval {proc h {} {A; return R}}; s hide h; puts [catch {s invokehidden h} m]
```

### dyn-1: Calling an import of a finished coroutine segfaults

- Level: both. Not checked.
- Tcl: 1 / invalid command name "c"
- ztcl: Segmentation fault at address 0x0, coro.zig:168 swapAsm. The same crash comes from `interp hide {} c` followed by two `interp invokehidden {} c`
- Cause: coro.zig finish (~332-377, remove at :340) removes only the coroutine's own key. Import keys and hidden entries keep the Command with sp=0. resumeCmd (~:404) checks `running` but not `done`.
- Fix: At finish, drop the imports and the hidden entry of the command, and make resumeCmd fail with TCL LOOKUP COMMAND when c.done.

```tcl
namespace eval n {namespace export c; proc g {} {yield 1}; coroutine c g}; namespace import n::c; n::c; puts [catch c m]; puts $m
```

### dyn-2: Recursion through a TclOO forward overflows the native stack

- Level: both. Not checked.
- Tcl: 1 / too many nested evaluations (infinite loop?)
- ztcl: SEGV after about 20 s. `forward new A new` and `forward unknown my` ran past the time limit
- Cause: oo.zig ~1702-1716 (`run`, case .forward) calls it.callWords with no nesting count and no native-stack check. Path: myCmd ~:1940 -> invoke :1821.
- Fix: Count a nesting level and check the native stack in the forward case, as for other nested calls.

```tcl
oo::class create A {forward k my k}; A create a; puts [catch {a k} m]; puts $m
```

### dyn-3: A command that another command replaces is not deleted (object, class, child interp, suspended coroutine)

- Level: both. Not checked.
- Tcl: {} (the destructor runs)
- ztcl: ::a (no destructor). `interp create ch; proc g {} {yield}; coroutine ch g; interp children` gives {} in Tcl and `ch` in ztcl. 2000 rounds of `coroutine c g; interp alias {} c {} list; interp alias {} c {}` use 854 MB, against 67 MB with `rename c {}`
- Cause: interp/setup.zig:660 addCommand only puts the key. cmds.zig cmdProc (~:925) runs only old.on_delete, which objects and coroutines do not have. coro.zig:453 calls only its own commandGone. Alias (child.zig:1057), ensemble and import (ns.zig:484, :1413) also just put the key.
- Fix: Use one shared routine to delete the old command (delete traces, on_delete, oo.commandGone, coro.commandGone, imports) and call it at every place that replaces a key. The replacement matrix ran at 9.1 only.

```tcl
oo::class create A; A create a; proc a {} {}; puts [info class instances A]
```

### dyn-4: A proc defined with a relative name in a namespace that is being deleted revives the namespace

- Level: both. Not checked.
- Tcl: 0 {}
- ztcl: 1 {::n::p ::n::q}. In a loop memory grows from 47 MB (2000 rounds) to 81 MB (8000)
- Cause: cmds.zig:898 and coro.zig:450 call reviveNs (interp/resolve.zig:435) for every name. In Tcl a relative name goes into the dying namespace and ends with it.
- Fix: Revive only for an absolute name. Put a relative name in the dying namespace.

```tcl
namespace eval n {proc p {} {namespace delete ::n; proc q {} {return 1}; q}}; n::p; puts [list [namespace exists n] [info commands n::*]]
```

### dyn-5: `array unset name pattern` fires no unset traces

- Level: both. Not checked.
- Tcl: T a 1 unset
- ztcl: no output. A trace on the whole array is not fired either. An element that the trace sets again stays in Tcl and is lost in ztcl
- Cause: extra.zig:768-~787 (array .unset with a pattern): the matches go with m.orderedRemoveAtMany, with no call of trace.unset or fireElemUnset, also for a .traced cell.
- Fix: For a .traced cell, unset each match with trace.unset (one element at a time, matches collected first). Keep the fast path for untraced arrays.

```tcl
proc log args {puts $args}; array set a {1 x 2 y}; trace add variable a(1) unset {log T}; array unset a 1
```

### dyn-6: Deleting a parent interpreter does not stop a script that runs in its child

- Level: both. Not checked.
- Tcl: 1 with errorcode TCL IDELETE
- ztcl: 0 1: the script in the deleted grandchild runs on, including loops and procs
- Cause: child.zig doom (~:763) sets doomed and cancels only when x.active != 0, and only for x. The comment there says that a child runs on as in Tcl, but in Tcl an idle parent is deleted at once and takes the child with it.
- Fix: In doom, when x itself runs nothing, doom its children too (recursively).

```tcl
interp create s; interp create {s t}; interp alias {s t} A {} interp delete s; puts [list [catch {interp eval {s t} {A; set z 1}} m] $m]
```

### dyn-7: `interp cancel` of an interpreter does not cancel a script that runs in its child

- Level: 9.1. Not checked.
- Tcl: 1 (TCL CANCEL), also with -unwind
- ztcl: 0: the script completes
- Cause: interp/limits.zig:432 cancelEval sets the flags of `it` only. Tcl_CancelEval marks the child interpreters too (TclSetChildCancelFlags).
- Fix: Set the flags for the running children as well.

```tcl
interp create s; interp create {s t}; interp alias {s t} A {} interp cancel s; puts [catch {interp eval {s t} {A; set z 1}} m]
```

### dyn-8: Command delete traces fire only for rename, proc, namespace delete, and coroutine end

- Level: both. Not checked.
- Tcl: ::a {} delete
- ztcl: no output. Same for a class destroy, `interp alias {} q {}`, `interp delete`, replacement by an alias, coroutine, ensemble or import, and an object command under `namespace delete`
- Cause: it.commands.remove runs without trace.commandEvent in oo.zig:~1295 (removeCommand), child.zig:~774-783 (destroy), child.zig:1132 (deleteAlias), child.zig:1052/:1057, coro.zig:453 and the ensemble and import creation in ns.zig.
- Fix: The shared delete routine of the entry on replaced commands should also call trace.commandEvent.

```tcl
proc log args {puts $args}; oo::class create A; A create a; trace add command a delete log; a destroy
```

### dyn-9: Imports do not follow a replaced or deleted source command

- Level: both. Not checked.
- Tcl: 1 / wrong # args for the new ensemble
- ztcl: 0 / S. The import of a destroyed object also stays
- Cause: Only cmdProc (cmds.zig ~:930) and makeAlias (child.zig ~:1060) move the imports to the new command. The coroutine, ensemble and import paths and the object delete do not move or drop them.
- Fix: Move the imports on a replacement and call ns.dropImportsOf on a delete, in the shared routine.

```tcl
proc x {} {return S}; namespace export x; namespace eval im {namespace import ::x}; namespace ensemble create -command x -map {a list}; puts [catch im::x m]; puts $m
```

### dyn-10: Deleting an alias or a child that has an import removes the wrong key

- Level: both. Not checked.
- Tcl: {} {}
- ztcl: ::n::x {}: the alias still runs
- Cause: child.zig findAlias (:1114) and destroy (~:774) scan src.commands for a value and take the first key that has it. An import key holds the same Command, so the hash order picks it.
- Fix: Remove by the name of the command (c.name), then drop its imports.

```tcl
namespace eval n {namespace export x}; interp alias {} n::x {} list A; namespace eval im {namespace import ::n::x}; interp alias {} n::x {}; puts [list [info commands n::x] [info commands im::x]]
```

### dyn-11: `info vars` and `info commands` with a relative qualified pattern use the global namespace

- Level: both. Not checked.
- Tcl: {} {}
- ztcl: ::a::p ::a::v. If ::b::a exists, Tcl lists ::b::a::* for commands and procs and ztcl lists ::a::*
- Cause: cmds.zig ~2344: `space = std.mem.trim(u8, ns.qualifiers(pattern), ":")` never puts the current namespace in front of a relative qualifier. infoVars (cmds.zig:2114) falls back to the global one when the namespace is missing.
- Fix: Resolve the qualifier against it.ns as `namespace` commands do. Give {} when it does not exist.

```tcl
namespace eval a {proc p {} {}; variable v 1}; namespace eval b {puts [list [info commands a::*] [info vars a::*]]}
```

### dyn-12: `info exists` fires no read trace

- Level: both. Not checked.
- Tcl: 1
- ztcl: 0, also for array elements
- Cause: cmds.zig:2320-2336 reads the cell and fires a trace only for tcl_precision. The inline form in vm.zig:156 and :1213 does the same.
- Fix: For a .traced cell with a read trace, run trace.read first and ignore its error, then test the cell.

```tcl
proc p {} {trace add variable v read {apply {args {upvar 1 v v; set v 1}}}; info exists v}; puts [p]
```

### dyn-13: lset, ledit, and the dict commands that write return the value from before the write trace

- Level: both. Not checked.
- Tcl: T
- ztcl: 9 2. Same for ledit (9.1), dict set, unset, append, lappend and incr. set, append, lappend, incr and lassign are right. The dict and ledit forms were run at 9.1
- Cause: more.zig:163 (cmdLset), tcl9.zig:664 (cmdLedit), and dict.zig:1106, :1123 and :1235 call it.setVar and return their own value.
- Fix: Use it.setVarResult there, as cmdSet does.

```tcl
set L {1 2}; trace add variable L write {set ::L T;#}; puts [lset L 0 9]
```

### dyn-14: A write trace that removes itself and changes the variable: the command returns the old value

- Level: both. Not checked.
- Tcl: T
- ztcl: 2, also for incr, append and lappend
- Cause: interp/vars.zig:455 setVarResult reads the variable again only `if (it.traces.vars != 0)`, tested after the trace ran. The trace took the count to 0.
- Fix: Take the count before setVar, or let trace.write set a flag that a trace ran.

```tcl
proc t args {trace remove variable ::v write t; set ::v T}; set v 0; trace add variable v write t; puts [set v 2]
```

### dyn-15: No unset trace at the end of a proc for an array element or a variable with no value

- Level: both. Not checked.
- Tcl: a 1 unset
- ztcl: no output. `proc q {} {trace add variable v unset log; return}` gives `v {} unset` in Tcl and nothing in ztcl
- Cause: trace.zig:640 frameGone fires only when t.inner != .undef, and only once with idx null, so entries with an element (tr.elem) never match.
- Fix: Fire the entries of each traced element first, then the whole-variable traces, also for an undefined variable with traces.

```tcl
proc log args {puts $args}; proc p {} {set a(1) x; trace add variable a(1) unset log; return}; p
```

### dyn-16: While one execution trace of a command runs, all execution traces of that command are off

- Level: both. Not checked.
- Tcl: T2 T1 body body T1 T2 body body body
- ztcl: T2 body T1 body body
- Cause: trace.zig execCallNamed (~:1100): `if (t.busy) return it.call(...)` is one flag for the command. Tcl marks only the running trace.
- Fix: Keep the busy mark in each ExecTrace entry.

```tcl
proc log x {lappend ::L $x}; proc p args {log body}; trace add execution p enter {apply {args {log T1; p x}}}; trace add execution p enter {apply {args {log T2; p y}}}; p a; puts $L
```

### dyn-17: Leave and step traces of a proc enclose its tailcall

- Level: both. Not checked.
- Tcl: p 0 {} leave (before q runs)
- ztcl: p 0 Q leave (after q). enterstep and leavestep of p also step into q in ztcl
- Cause: trace.zig execCallNamed: it.call(&inner) returns only after the tailcall ran, and the leave traces follow it.
- Fix: Take the pending tailcall out of the inner call, run the leave traces and end the step hooks, then run the tailcall.

```tcl
proc log args {puts $args}; proc p {} {tailcall q}; proc q {} {return Q}; trace add execution p leave log; p
```

### dyn-18: break, continue, return and other codes of a trace script are ignored

- Level: both. Not checked.
- Tcl: 1 {can't set "v": X}
- ztcl: 0 1. Read traces are the same. Execution traces too: `proc f {} {return ok}; trace add execution f leave {apply {args {return -code break B}}}; catch f` gives 3 in Tcl and 0 in ztcl
- Cause: trace.zig runHook (~:245), `else => {}`: only TclError counts. In Tcl every code but TCL_OK from a variable trace is an error, and an execution trace passes its code on.
- Fix: Give the code back from runHook. Variable traces make any code but ok an error, and execution traces return it as the result of the command.

```tcl
set v 0; trace add variable v write {return -code break X;#}; puts [list [catch {set v 1} m] $m]
```

### dyn-19: In the delete trace of `rename c {}` the command is already gone

- Level: both. Not checked.
- Tcl: 0 (c still runs)
- ztcl: 1
- Cause: cmds.zig:~1037-1042 cmdRename does fetchRemove before trace.commandEvent.
- Fix: Run the traces while the command is in the table, then remove it if it is still the same command.

```tcl
proc c {} {return OLD}; trace add command c delete {apply {args {puts [catch {c}]}}}; rename c {}
```

### dyn-20: `upvar` or `global`-style links with a qualified local name from a proc have no effect

- Level: both. Not checked.
- Tcl: 1. If ::u already exists: error `variable "::u" already exists`. If the source is a proc local: a TCL UPVAR error
- ztcl: 0. No error in any of the three cases
- Cause: interp/vars.zig linkVar (~:304-335): outside `namespace eval` the name goes to it.frame.find and it.frame.vars as it is, so a local called `::u` is made that nothing can read.
- Fix: When the name has `::`, link the namespace entry (it.globalEntry), with the exists and traces checks, and refuse a target in a proc frame.

```tcl
array set a {1 x}; proc t {} {upvar 0 ::a ::u}; t; puts [array exists u]
```

### dyn-21: `const` on an existing variable succeeds

- Level: 9.1. Not checked.
- Tcl: 1 {can't make constant "y": variable already exists}, then 4
- ztcl: 0 {}, then an error because y is a constant now with the value 3. In a proc it is the same, also for a parameter
- Cause: tcl9.zig:306-329 cmdConst checks only element, array and constant. A plain variable that has a value is written and made constant.
- Fix: When the cell has a value and is no constant, fail with TCL LOOKUP CONST.

```tcl
set y 1; puts [list [catch {const y 3} m] $m]; set y 4
```

### dyn-22: `namespace inscope ::` runs without a frame of its own

- Level: both. Not checked.
- Tcl: 2 2
- ztcl: 1 1. `tailcall uplevel 1 {set loc}` in a command called by `namespace inscope ::` then reads the wrong frame (error in place of the value)
- Cause: ns.zig:842-848 evalIn: for the global namespace it uses &it.global and pushes no frame.
- Fix: Push a namespace frame that resolves in the global variables, as for other namespaces.

```tcl
proc l {} {info level}; puts [list [namespace inscope :: l] [namespace eval :: l]]
```

### dyn-23: A constructor that ends with return -level 2, break or continue does not fail

- Level: both. Not checked.
- Tcl: 1 L
- ztcl: 4 L. With `return -level 2 L` or `-code return L`, `proc p {} {A create a; return P}` errors in Tcl, and ends p with L in ztcl. The object is deleted in both
- Cause: oo.zig ~2423-2478 (the end of the object creation): only the object is deleted and the code of the constructor goes on to the caller. TclNRNewObjectInstance makes each code but ok an error.
- Fix: Turn every code but ok from the constructor chain into a Tcl error that keeps the result.

```tcl
oo::class create A {constructor {} {return -code continue L}}; puts [list [catch {A create a} m] $m]
```

### dyn-24: A replaced or self-destroyed object still runs its methods, self and next in calls in progress

- Level: both. Not checked.
- Tcl: {}
- ztcl: ::a. After `destroy` inside a destructor, `my m` still works in ztcl and is an error in Tcl. `self class` of a deleted class gives ::A (Tcl 9.1: error, 8.6: {})
- Cause: oo.zig cmdSelf (:2044) returns fullV(c.obj) with no check of o.dead. myCmd and invoke (:1821) run on an object whose destroy was already requested.
- Fix: Check dead (and a second destroy inside the destructor) in self, my and next.

```tcl
oo::class create A {method m {} {[self] destroy; self}}; puts [[A create a] m]
```

### dyn-25: `info class instances` and `info class subclasses` leave out users by mixin

- Level: both. Not checked.
- Tcl: ::a
- ztcl: {}. With `oo::define A mixin M`, `info class subclasses M` is ::A in Tcl and {} in ztcl
- Cause: oo.zig:3407-3418 reads only cls.instances and cls.subs. Mixin users are not in them.
- Fix: Add the objects and the classes that have the class in their mixins.

```tcl
oo::class create M; oo::class create A; A create a; oo::objdefine a mixin M; puts [info class instances M]
```

### dyn-26: export or unexport in a mixin of a method that the mixin does not define applies to the method

- Level: both. Not checked.
- Tcl: 0 / Ak
- ztcl: 1 / unknown method "k". The other way round, `export` in a mixin makes an unexported method callable in ztcl and not in Tcl
- Cause: oo.zig:2887-2898 makes a Method with kind .none and exported set. isPublic (called at :1848) takes the first entry in the chain order, which is the entry of the mixin.
- Fix: In isPublic, let an entry with no body of a mixin class not decide over the entry that has the implementation.

```tcl
oo::class create A {method k {} {return Ak}}; oo::class create B {unexport k}; A create a; oo::objdefine a mixin B; puts [catch {a k} m]; puts $m
```

### dyn-27: `info level 0` in a coroutine gives the qualified command name

- Level: both. Not checked.
- Tcl: g
- ztcl: ::g. errorInfo and `wrong # args` messages have the full name too
- Cause: coro.zig ~:507 (end of cmdCoroutine): `@constCast(c.words)[0] = try qualified(it, c.words[0])`.
- Fix: Keep the qualified name for the lookup only, and give the frame the original words.

```tcl
proc g {} {info level 0}; puts [coroutine c g]
```

### dyn-28: `return -options` / -code with level 0 drops the other options

- Level: both. Not checked.
- Tcl: -zz 1 -code 3 -level 0
- ztcl: -code 3 -level 0. Also `proc p {} {return -code 7 -zz 1 x}; catch p m o`, and `try ... on 5 {m o}`
- Cause: cmds.zig ~1240-1262 (cmdReturn): only the .ok case keeps `extra` (it.ok_opts). The break, continue and custom cases return the error with no options, and so does the end of a proc for a code of its own.
- Fix: Keep extra.items for each code that is not ok, and add it in the options of catch and try.

```tcl
catch {return -level 0 -code 3 -zz 1 x} m o; puts $o
```

### dyn-29: A last parameter `args` with a default is not the rest parameter

- Level: both. Not checked.
- Tcl: {} / 1 2
- ztcl: d / error wrong # args
- Cause: cmds.zig:880 makeProc: `eql(name, "args") and parts.len == 1`.
- Fix: Drop the test of parts.len. The default is ignored, as in Tcl.

```tcl
proc x {{args d}} {set args}; puts [x]; puts [x 1 2]
```

### dyn-30: Constructor or destructor `next` with no next implementation gives no error

- Level: both. Not checked.
- Tcl: 1 / no next constructor implementation (TCL OO NOTHING_NEXT)
- ztcl: 0 / the object
- Cause: oo.zig:1983-1985: `if (c.kind != .method) return Value.empty`.
- Fix: Fail with TCL OO NOTHING_NEXT and the name `constructor` or `destructor`.

```tcl
oo::class create A {constructor {} {next}}; puts [catch {A new} m]; puts $m
```

### dyn-31: Links and traces to a variable in a namespace that does not exist succeed

- Level: both. Not checked.
- Tcl: 1 / 1 (parent namespace doesn't exist)
- ztcl: 0 / 0. `set nosuch::v 1` then works
- Cause: trace.zig:719 targetOf calls findVar with make=true and no parentNsExists. upvar makes the target through globalVar / globalEntry (interp/vars.zig:228), also with no check. vars.zig:303 checks only the name of the link.
- Fix: Check parentNsExists on the target name before the cell is made.

```tcl
puts [catch {trace add variable nosuch::v read x} m]; puts [catch {apply {{} {upvar #0 ::x::y z; set z 1}}} m]
```

### dyn-32: `namespace upvar` or `upvar` of a namespace variable to itself in a namespace eval gives no error

- Level: both. Not checked.
- Tcl: 1 (can't upvar from variable to itself)
- ztcl: 0 (run at 9.1)
- Cause: interp/vars.zig linkVar, branch it.frame.ns != null (~:312): `if (cell == target) return;`.
- Fix: Fail there as the frame branch does (TCL UPVAR SELF in 9.1).

```tcl
namespace eval n::k {puts [catch {namespace upvar ::n::k v v} m]}
```

### dyn-33: errorCode is NONE where Tcl sets a code, so `try ... trap` does not match

- Level: both. Not checked.
- Tcl: 2 (the trap runs)
- ztcl: 1 (not trapped). Other cases: nesting limit TCL LIMIT STACK, calls in an interp over its command limit, upvar TCL UPVAR, enter trace that removes the command TCL LOOKUP, namespace import and export, ensemble map, yield through C code TCL OPERATION, set of an array TCL WRITE
- Cause: it.fail in place of failCode: trace.zig traceFail (~:655), :674, :684, execCallNamed :1096; interp/procs.zig:76; interp/eval.zig:282, :348; interp/call.zig:223; vm.zig:2520, :2556; ns.zig:580, :814, :1369; child.zig:959; cmds.zig:339, :1756; interp/vars.zig:303-325; jit/call.zig:69.
- Fix: Use failCode with the codes of Tcl at these sites. Where the read trace unsets the variable, the code is TCL READ VARNAME, not TCL LOOKUP.

```tcl
set v 1; trace add variable v write {error q}; puts [catch {try {set v 2} trap {TCL WRITE} {} {return T}}]
```

### dyn-34: An empty variable trace command is run as a command

- Level: both. Not checked.
- Tcl: 0: an empty command does nothing
- ztcl: 1: the words of the trace are run as a command
- Cause: trace.zig fire (~:360) calls runHook with an empty tr.cmd, and runHook appends the words to it.
- Fix: In fire, skip an entry with an empty command text and no target (variable traces only).

```tcl
set g 1; trace add variable g {read write} {}; puts [catch {set g} m]
```

### dyn-35: -errorstack differs from Tcl

- Level: both. Not checked.
- Tcl: INNER {returnImm x {}} CALL p
- ztcl: INNER {error x}
- Cause: The stack is not closed with the CALL of the frame where catch takes the error (err.stack in cmds.zig catch options). INNER has the source words and not the compiled form. execute-8.5 in docs/dev/suite.md is already marked `bug` for the INNER part.
- Fix: Add the CALL words of the catching frame when catch or try makes the options.

```tcl
proc p {} {catch {error x} m o; dict get $o -errorstack}; puts [p]
```

### dyn-36: `export f` of an undefined method cannot be deleted or renamed

- Level: both. Not checked.
- Tcl: 0
- ztcl: 1 (method f does not exist). renamemethod is the same
- Cause: oo.zig ~2906 and ~2917: `m == null or m.?.kind == .none` counts as no method.
- Fix: Test only m == null.

```tcl
oo::class create A {export f}; puts [catch {oo::define A deletemethod f}]
```

### dyn-37: `obj destroy` does not return the result of the destructor

- Level: both. Not checked.
- Tcl: 7
- ztcl: {}
- Cause: oo.zig destroyMode (~:1213): `if (failure == null) it.result = saved`.
- Fix: For an explicit `destroy`, return the result of the destructor chain.

```tcl
oo::class create A {destructor {return 7}}; puts [[A new] destroy]
```

### dyn-38: Introspection of methods in a call differs: info call of an unexported method, self caller, info frame

- Level: both. Not checked.
- Tcl: the chain of `unknown`
- ztcl: {method k ::M method}. `self caller` in a method reached by a forward or tailcall is an error in Tcl and gives data in ztcl. `info frame 0` in a method has type `proc` where Tcl has `source` with the file and line
- Cause: oo.zig info class/object call builds the chain with no public check. cmdSelf `caller` (~:2055) does not test that the calling frame is a method. The method frames get no source place for info frame. These were read in the code and not traced to one line.
- Fix: Use the public chain, test the caller frame, and give the method body its source place.

```tcl
oo::class create M {method k {} {}; unexport k}; puts [info class call M k]
```

### dyn-39: Step traces do not see the target command of an alias or an ensemble

- Level: both. Not checked.
- Tcl: al enterstep, then `set zz 1` enterstep
- ztcl: only al enterstep
- Cause: child.zig aliasRun (:957) and the ensemble dispatch in ns.zig call the target directly, with no step hook (trace.zig ExecHook).
- Fix: Run the step hooks for the rewritten words when it.traces.strict != 0.

```tcl
proc log args {puts $args}; interp alias {} al {} set zz 1; proc p {} {al}; trace add execution p enterstep log; p
```

### dyn-40: `info coroutine` after its namespace is deleted still gives the name; `coroprobe c yield 1` gives the previous value

- Level: both. Not checked.
- Tcl: {}
- ztcl: ::n::c. `coroprobe c yield 1` (9.1) returns the last transfer value and not 1
- Cause: coro.zig: info coroutine returns the stored name with no check that the command is still there. coroprobe keeps the transfer value of the coroutine. The exact lines were not traced.
- Fix: Give {} when the command of the coroutine is gone, and pass the probe's own yield value.

```tcl
namespace eval n {}; proc g {} {namespace delete n; info coroutine}; puts [coroutine n::c g]
```
