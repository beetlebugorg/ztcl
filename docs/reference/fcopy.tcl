# The command reference: fcopy. The format is in
# docs/dev/reference-format.md.

command fcopy {
    area io
    since 1.0.0-beta.1
    capability channels
    flags {--root . --allow channels,file,event}
    synopsis {fcopy INPUT OUTPUT ?-size SIZE? ?-command CALLBACK?}
    summary {Copies data from one channel to another.}
    description {
        Reads INPUT and writes what it read to OUTPUT, to the end of the input or for SIZE characters. The data goes through the encoding and the translation of each channel, so a copy between two channels of `-translation binary` copies the bytes as they are.

        With no `-command`, `fcopy` copies all of the data before it returns, and gives the count of characters that it read. With `-command`, `fcopy` returns at once, the copy runs in the event loop, and at its end the loop calls CALLBACK with the count, and an error message when the copy had an error. The script must then run the event loop, such as with `vwait`.

        A new interpreter has no `fcopy`: the host turns on the capability `channels`, and a copy with `-command` also needs `event`.
    }
    returns {The count of characters that it read, or an empty string with `-command`.}
    see {read puts fconfigure {chan copy} {file copy}}
    argument INPUT {
        type channel
        summary {The channel to read, open for reading.}
    }
    argument OUTPUT {
        type channel
        summary {The channel to write, open for writing.}
    }
    example {set f [open a.txt w]; fconfigure $f -translation lf; puts $f "hello world"; close $f} {}
    example {
        set in [open a.txt]
        set out [open b.txt w]
        set n [fcopy $in $out]
        close $in; close $out
        set n
    } 12
    example {
        set in [open a.txt]; set out [open b.txt w]
        fconfigure $in -translation binary; fconfigure $out -translation binary
        fcopy $in $out
        close $in; close $out
        file size b.txt
    } 12 -note {With binary channels, the copy is the same bytes.}
    error {fcopy nochan stdout} {can not find channel named "nochan"} {TCL LOOKUP CHANNEL nochan}
    error {set in [open a.txt]; catch {fcopy $in stdout -bogus 1} m; close $in; error $m} {bad option "-bogus": should be -size or -command} NONE
    error {
        set w [open c.txt w]
        catch {fcopy $w stdout} m o
        close $w
        return -options $o [regsub {file\d+} $m fileN]
    } {error reading "fileN": permission denied} {POSIX EACCES {permission denied}} -note {The input is open only for writing.}
    error {fcopy stdin} {wrong # args: should be "fcopy input output ?-size size? ?-command callback?"} {TCL WRONGARGS}

    option -size {
        value SIZE
        type integer
        summary {Copies at most SIZE characters.}
        description {Stops the copy after SIZE characters, or at the end of the input when it comes first. A negative SIZE copies all of the data. The option has no prefix form.}
        example {
            set in [open a.txt]; set out [open b.txt w]
            set n [fcopy $in $out -size 5]
            close $in; close $out
            list $n [file size b.txt]
        } {5 5}
        example {
            set in [open a.txt]; set out [open b.txt w]
            fcopy $in $out -size 5
            set rest [read $in]
            close $in; close $out
            set rest
        } " world\n" -note {The input stays at the place where the copy stopped.}
        error {set in [open a.txt]; catch {fcopy $in stdout -size x} m o; close $in; return -options $o $m} {expected integer but got "x"} {TCL VALUE NUMBER}
        error {set in [open a.txt]; catch {fcopy $in stdout -s 3} m; close $in; error $m} {bad option "-s": should be -size or -command} NONE
    }
    option -command {
        value CALLBACK
        type {command prefix}
        summary {Runs the copy in the event loop, and calls CALLBACK at its end.}
        description {`fcopy` returns at once with an empty string. The event loop runs the copy, and at its end calls CALLBACK at the top level with one more word, the count of characters, or with two more words, the count and the message of an error. The channels must stay open until CALLBACK runs.}
        example {
            set in [open a.txt]; set out [open b.txt w]
            fcopy $in $out -command {apply {{n args} {set ::done [list $n $args]}}}
            vwait done
            close $in; close $out
            set done
        } {12 {}}
        example {
            set in [open a.txt]; set out [open b.txt w]
            set r [fcopy $in $out -command {set ::x}]
            vwait x
            close $in; close $out
            list $r $x
        } {{} 12}
        noerrors {CALLBACK can be any text: an error of CALLBACK is a background error of the event loop.}
    }
}
