# The command reference: update. The format is in
# docs/dev/reference-format.md.

command update {
    area time
    since 1.0.0-beta.1
    capability event
    flags {--allow event}
    synopsis {update ?idletasks?}
    summary {Runs each event that is ready, and returns.}
    description {
        Runs the scripts of the event loop that are ready now: the timers whose time has come, the handlers of `fileevent` for channels that are ready, and the idle scripts of `after idle`. Then `update` returns. It does not wait for a timer whose time is later.

        With `idletasks`, `update` runs only the idle scripts. A prefix of the word, such as `idle`, is the word.

        A new interpreter has no `update`: the host turns on the capability `event`.
    }
    returns {An empty string.}
    see {after vwait}
    argument idletasks {
        type keyword
        optional
        summary {Runs only the scripts of `after idle`.}
    }
    example {after 0 {set ::t 1}; update; set t} 1
    example {after 5000 {set ::v 1}; update; info exists v} 0 -note {The timer is not ready, and update does not wait.}
    example {after idle {set ::z 3}; update idletasks; set z} 3
    example {after 0 {set ::w 1}; update idletasks; info exists w} 0 -note {update idletasks does not run the timers.}
    example {after idle {set ::p 1}; update idle; set p} 1 -note {A prefix of idletasks is idletasks.}
    error {update bogus} {bad option "bogus": must be idletasks} {TCL LOOKUP INDEX option}
    error {update a b} {wrong # args: should be "update ?idletasks?"} {TCL WRONGARGS}
}
