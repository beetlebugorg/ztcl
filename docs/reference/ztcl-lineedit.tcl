# The command reference: ztcl::lineedit. The format is in
# docs/dev/reference-format.md.

command ztcl::lineedit {
    area ztcl
    since 1.0.0-beta.28
    capability tui
    flags {--allow tui}
    synopsis {ztcl::lineedit ?-prompt TEXT? ?-history LIST? ?-complete COMMAND? ?-multiline BOOLEAN? ?-async COMMAND? ?-cancel COMMAND?}
    summary {Asks a person for one input in the terminal, with the line editor of the shell.}
    description {
        Edits one input with the keys of the ztcl shell and returns its text at Enter. The terminal is in raw mode only while the command waits. Keys that a person types before the prompt is there are not lost.

        Ctrl-C gives an error with the code `ZTCL LINEEDIT INTERRUPT`, and Ctrl-D on an empty line gives `ZTCL LINEEDIT EOF`. An input has 1 MiB at most.

        When the standard input or output is no terminal, the command reads one line of the standard input and shows no prompt.
    }
    returns {The text of the input, or an empty string with `-async`.}
    page modules/lineedit/
    see {gets ztcl::keys vwait}
    example {
        # A bad option gives an error before the terminal changes.
        catch {ztcl::lineedit -color red} msg opts
        dict get $opts -errorcode
    } {ZTCL LINEEDIT OPTION}
    option -prompt {
        type string
        summary {The text before the input.}
        example {catch {ztcl::lineedit -prompt} msg; string range $msg 0 11} {wrong # args}
        description {A terminal shows the prompt in a color of its own. The escape sequences of a color in the text do not show.}
        noerrors {Each string is a prompt.}
    }
    option -history {
        type list
        summary {The earlier inputs, the oldest first, for Up, Down, and Ctrl-R.}
        example {catch {ztcl::lineedit -history "a \{b"} msg; set msg} {unmatched open brace in list}
        description {The script keeps the list, and the command changes nothing in it.}
        error {ztcl::lineedit -history "a \{b"} {unmatched open brace in list} {TCL VALUE LIST BRACE}
    }
    option -complete {
        type {command prefix}
        summary {The command that gives the candidates at Tab.}
        description {Tab calls the command with two more arguments: the text, and the place of the cursor in characters. It returns a list of a start, an end, and a list of candidates, or an empty list. One candidate replaces the characters from the start to the one before the end, and more open a menu.}
        example {catch {ztcl::lineedit -complete "a \{b"} msg; set msg} {unmatched open brace in list}
        error {ztcl::lineedit -complete "a \{b"} {unmatched open brace in list} {TCL VALUE LIST BRACE}
    }
    option -multiline {
        type boolean
        default 0
        summary {With 1, Alt-Enter and Shift-Enter add a line.}
        example {catch {ztcl::lineedit -multiline maybe} msg; set msg} {expected boolean value but got "maybe"}
        description {With 0, the default, Enter with any other key ends the input, and a newline of a paste becomes a space.}
        error {ztcl::lineedit -multiline maybe} {expected boolean value but got "maybe"} {TCL VALUE NUMBER}
    }
    option -async {
        type {command prefix}
        summary {Returns at once, and Enter calls the command with the text.}
        description {The event loop reads the keys. While the line is open, `puts` to the standard output and the standard error writes above it. The line is closed before the call, so the command can open the next one. An empty string closes the open line.}
        example {ztcl::lineedit -async {}} {}
        error {ztcl::lineedit -async "a \{b"} {unmatched open brace in list} {TCL VALUE LIST BRACE}
    }
    option -cancel {
        type {command prefix}
        summary {With -async, Ctrl-C and Ctrl-D call the command with interrupt or eof.}
        description {With no `-cancel`, the end of the input is a background error with the code of the error of the command.}
        example {ztcl::lineedit -cancel stop -async {}} {}
        error {ztcl::lineedit -cancel "a \{b"} {unmatched open brace in list} {TCL VALUE LIST BRACE}
    }
    error {ztcl::lineedit -bogus 1} {bad option "-bogus": must be -async, -cancel, -complete, -history, -multiline, or -prompt} {ZTCL LINEEDIT OPTION}
}
