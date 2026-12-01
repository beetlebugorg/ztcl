# The command reference: tui::destroy. The format is in
# docs/dev/reference-format.md.

command tui::destroy {
    area ztcl
    since 1.0.0-beta.7
    capability tui
    flags {--allow tui}
    synopsis {tui::destroy ?PATH ...?}
    summary {Destroys widgets, each one with the widgets below it.}
    description {
        The commands of the widgets and their bindings go too. A path with no widget is no error. `tui::destroy .` removes each widget.
    }
    returns {An empty string.}
    page modules/tui/
    see {tui::pack tui::bind}
    example {tui::label .x; tui::destroy .x; tui::winfo exists .x} {0}
    noerrors {A path with no widget is no error, so each call works.}
}
