# The command reference: tui::label. The format is in
# docs/dev/reference-format.md.

command tui::label {
    area ztcl
    since 1.0.0-beta.7
    capability tui
    flags {--allow tui}
    synopsis {tui::label PATH ?-option value ...?}
    summary {Makes a label: one line of text, from -text or a variable of -textvariable.}
    description {
        Its options: `-text`, `-textvariable` (the text of a global variable at each draw), `-anchor`, `-width` and `-height` in cells, `-foreground`, `-background`, `-style` (a list of `bold`, `dim`, and `reverse`), `-padx`, and `-pady`. An option that only changes the look in Tk, such as `-font` or `-relief`, is accepted and has no effect; `-image` is an error, since a terminal has no image.
    }
    returns {PATH.}
    page modules/tui/
    see {tui::pack tui::bind}
    example {tui::label .l -text Hello; tui::pack .l; tui::configure -size {5 1}; tui::snapshot} {Hello
}
    example {.l cget -text} {Hello}
    error {tui::label .m -image logo} {tui: the option -image of label is not in the terminal subset} {ZTCL TUI SUBSET -image}
    error {tui::label .m -bogus 1} {unknown option "-bogus"} {TK LOOKUP OPTION -bogus}
}
