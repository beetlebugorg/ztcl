# Command `ztcl::lineedit`

`ztcl::lineedit` asks a person for one input in a terminal, with the line editor of the [ztcl shell](../shell.md): the keys of Emacs, a history, a menu of candidates at Tab, and paste. With `-async` the input line stays at the bottom while the program prints above it, as in a chat.

```tcl
set history {}
while {![catch {ztcl::lineedit -prompt "> " -history $history} line]} {
    lappend history $line
    puts "You wrote [string length $line] characters."
}
```

The command exists with the capability `tui` (`--allow tui`). It reads the keys and writes the terminal of the process, so the capability is off by default. It is on each native target, and not on WebAssembly. It has no test on a console of Windows yet.

[//]: # (commands ztcl::lineedit)
[//]: # (end commands)

## Options

| Option | Description |
|---|---|
| `-prompt TEXT` | The text before the input. |
| `-history LIST` | The earlier inputs, the oldest first. Up and Down go through them, and Ctrl-R searches them. The script keeps the list. |
| `-complete COMMAND` | The command that gives the candidates at Tab. |
| `-multiline BOOLEAN` | With 1, Alt-Enter adds a line, and so does Shift-Enter in a terminal that reports it. With 0, the default, a newline of a paste becomes a space. |
| `-async COMMAND` | Returns at once. The event loop reads the keys, and Enter calls COMMAND with the text. |
| `-cancel COMMAND` | With `-async`: Ctrl-C and Ctrl-D on an empty line call COMMAND with `interrupt` or `eof`. |

Enter ends the input and gives its text. Ctrl-C gives an error with the code `ZTCL LINEEDIT INTERRUPT`, and Ctrl-D on an empty line gives `ZTCL LINEEDIT EOF`.

## Candidates

Tab calls the command of `-complete` with two more arguments, the text and the place of the cursor. It returns a list of three elements: the first character to replace, the character after the last one, and the candidates.

<!-- run -->
```tcl
proc files {text at} {
    set start [expr {[string last " " [string range $text 0 $at-1]] + 1}]
    set word [string range $text $start $at-1]
    set found {}
    foreach name {notes.md notes.txt todo.md} {
        if {[string match $word* $name]} { lappend found $name }
    }
    list $start $at $found
}
puts [files "open no" 7]
```

```text
5 7 {notes.md notes.txt}
```

One candidate goes into the text. More open a menu: Tab and Shift-Tab go through it, Enter takes one, and Escape puts the text back. An empty list does nothing.

## A line with output above it

With `-async`, `puts` to the standard output and the standard error writes above the input line. A text with no newline at its end stays open, and the next `puts` goes on after it, so an answer can come in pieces.

```tcl
proc ask {} { ztcl::lineedit -prompt "> " -async answer -cancel stop }
proc answer {text} {
    ask
    foreach word [split $text] { puts -nonewline "$word "; update; after 100 }
    puts ""
}
proc stop {why} { set ::done $why }
ask
vwait done
```

- One input goes to the command, and then the line is closed. The command opens the next one.
- `ztcl::lineedit -async {}` closes the line with no call.
- One line at a time is open in a process. A second one gives an error with the code `ZTCL LINEEDIT BUSY`.
- An error of the command of `-complete` is a background error, and the line stays.
- The text goes to the terminal, and not through a transform that `chan push` put on the standard output.
- Output of a program that `exec` starts goes straight to the terminal, not above the line.

The keys that a person types after Enter wait for the next `ztcl::lineedit`. A `gets stdin` does not see them.

## With no terminal

When the standard input or output is no terminal, the command reads one line of the standard input, with no prompt. So the same script works in a pipe. `-async` gives an error with the code `ZTCL LINEEDIT NOTTY` then.
