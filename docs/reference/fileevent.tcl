# The command reference: fileevent. The format is in
# docs/dev/reference-format.md.

command fileevent {
    area io
    since 1.0.0-beta.1
    capability event
    flags {--root . --allow event,channels,file}
    synopsis {fileevent CHAN EVENT ?SCRIPT?}
    summary {Runs a script from the event loop when a channel is ready to read or to write.}
    description {
        Sets the handler of a channel for one event. EVENT is `readable` or `writable`. The event loop runs SCRIPT at the top level each time the channel is ready: `readable` when a read can get data or the end of the input, and `writable` when a write does not block. A file is always ready. A socket or a pipe is ready when its data is there.

        An empty SCRIPT removes the handler. With no SCRIPT, `fileevent` gives the script of the handler, or an empty string. A channel has one handler for each event, so a second `fileevent` replaces the first. A handler goes away when its channel closes.

        A `readable` handler must read the data or close the channel at the end of the input. Else the channel stays ready and the handler runs again and again. Check `eof` or the result -1 of `gets`.

        The handlers run only in the event loop: in `vwait` or `update`. `chan event` is the same command. A new interpreter has no `fileevent`: the host turns on the capabilities `event` and `channels`.
    }
    returns {An empty string, or the script of the handler with no SCRIPT.}
    see {{chan event} vwait socket gets fconfigure}
    argument CHAN {
        type channel
        summary {The channel to watch.}
    }
    argument EVENT {
        type keyword
        values {readable writable}
        summary {The event: the channel can be read, or written.}
        choice readable {The channel has data or the end of its input.}
        choice writable {A write to the channel does not block.}
    }
    argument SCRIPT {
        type script
        optional
        summary {The handler, or an empty string to remove it.}
    }
    example {
        set f [open a.txt w]; puts $f "one\ntwo"; close $f
        set f [open a.txt]
        set ::lines {}
        fileevent $f readable {
            if {[gets $::f line] < 0} { close $::f; set ::done 1 } else { lappend ::lines $line }
        }
        vwait done
        set lines
    } {one two}
    example {
        set f [open b.txt w]
        fileevent $f writable {set ::w 1; fileevent $::f writable {}}
        vwait w
        set r [fileevent $f writable]
        close $f
        set r
    } {} -note {The handler removes itself, so the query gives an empty string.}
    example {
        set f [open a.txt]
        fileevent $f readable {set x 1}
        set r [fileevent $f readable]
        close $f
        set r
    } {set x 1}
    error {
        set f [open a.txt]
        catch {fileevent $f writable {set x 1}} m
        close $f
        error $m
    } {channel is not writable} NONE
    error {fileevent stdin bogus} {bad event name "bogus": must be readable or writable} {TCL LOOKUP INDEX {event name}}
    error {fileevent stdin r} {bad event name "r": must be readable or writable} {TCL LOOKUP INDEX {event name}} -note {EVENT has no prefix form.}
    error {fileevent nochan readable} {can not find channel named "nochan"} {TCL LOOKUP CHANNEL nochan}
    error {fileevent stdin} {wrong # args: should be "fileevent channelId event ?script?"} {TCL WRONGARGS}
}
