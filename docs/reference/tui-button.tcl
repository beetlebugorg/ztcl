# The command reference: tui::button. The format is in
# docs/dev/reference-format.md.

command tui::button {
    area ztcl
    since 1.0.0-beta.7
    capability tui
    flags {--allow tui}
    synopsis {tui::button PATH ?-option value ...?}
    summary {Makes a button that runs -command at Return, space, or a click.}
    description {
        A button takes the focus, which Tab moves; the focused button shows `▶ TEXT ◀`. Its options are those of `tui::label` and `-command` and `-state` (`normal` or `disabled`). The command PATH has `invoke`, which runs `-command` and gives its result.
    }
    returns {PATH.}
    page modules/tui/
    see {tui::pack tui::bind}
    example {tui::button .b -text Go -command {set ::n 1}; tui::pack .b; tui::focus .b; tui::send Return; set ::n} {1}
    example {.b invoke} {1}
    error {tui::button .b} {window name "b" already exists in parent} {TK LOOKUP WINDOW}
}
