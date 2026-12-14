# The command reference: ztcl::code. The format is in
# docs/dev/reference-format.md.

command ztcl::code {
    area ztcl
    since 1.0.0-beta.2
    capability file
    flags {--allow file,channels,exec,socket}
    setup {
        package require ztcl::code
        # A folder with three files. It is in the folder of the example,
        # which the `ztcl` program deletes. That folder is in zig-out/, which git
        # ignores, so the folder is a git tree of its own; with no git, the
        # tools walk the folder, with the same files.
        set dir [file join [pwd] code-ref]
        file delete -force $dir
        file mkdir $dir
        cd $dir
        catch {exec git init -q .}
        proc put {path text} {
            set ch [open $path w]
            puts -nonewline $ch $text
            close $ch
        }
        put a.zig "const std = @import(\"std\");\n\npub const Point = struct {\n    x: i32,\n\n    pub fn len(p: Point) i32 {\n        return p.x;\n    }\n};\n"
        put b.txt "one\ntwo\ntwo\n"
        put c.md "# Title\n\n## Part\n\ntext\n"
        # The tests use no model.
        set ::ztcl::code::backend {http ""}
        set ::ztcl::code::llm_url http://127.0.0.1:9/v1/chat/completions
    }
    synopsis {ztcl::code SUBCOMMAND ?ARG ...?}
    summary {Reads, searches, edits, and tests a source tree with short output for a coding agent.}
    description {
        The tools of a coding agent. Each result is short: a line of a file is `N<tab>TEXT`, a change is `FILE:A-B +ADDED -REMOVED`, a long list ends with the count of the rest, and an error gives the lines for the next try. [ztcl::code](modules/code/) is the guide, with the program `ztcl code` that runs the tools from a shell.

        Load the module with `package require ztcl::code`. It needs the capabilities `file` and `channels`. `run`, the file list of git, and the model backends `claude` and `codex` also need `exec`, and the backend `http` needs `socket` and the module `ztcl::json`.

        An error of the module has a code that starts with `ZTCL CODE`: `USAGE`, `NOFILE`, `NOTFILE`, `BINARY`, `NOMATCH`, `AMBIGUOUS`, `OVERLAP`, `RANGE`, `EXPECT`, `NONAME`, `LANG`, `PATTERN`, `CAPABILITY`, and `LLM`.

        The examples of this page run with `--allow file,channels,exec,socket` in a new folder with the files `a.zig`, `b.txt`, and `c.md`. They use no model.
    }
    returns {The result of the subcommand.}
    page modules/code/
    see {{ztcl::code grep} regexp file}
    example {ztcl::code show b.txt 2-3} "2\ttwo\n3\ttwo"
    error {ztcl::code bogus} {unknown or ambiguous subcommand "bogus": must be def, digest, edit, files, grep, help, insert, lines, outline, replace, run, script, show, sub, tree, or write} {TCL LOOKUP SUBCOMMAND bogus}
    error {ztcl::code} {wrong # args: should be "ztcl::code subcommand ?arg ...?"} {TCL WRONGARGS}

    subcommand grep {
        synopsis {ztcl::code grep PATTERN ?PATH ...? ?-re? ?-w? ?-i? ?-glob G? ?-c N? ?-n MAX? ?-files?}
        summary {Searches the files of the tree and gives the hits by file.}
        description {
            PATTERN is literal unless `-re`, which makes it a regular expression. `-w` matches whole words and `-i` ignores case. `-glob G` keeps the files that match G: a pattern with no `/` matches the name of the file, and a pattern with a `/` matches the full path. G can have several patterns with commas, and `-glob` can come more than once. `-c N` shows N lines before and after each hit, with `-` after the number of a line of context. `-n MAX` shows at most MAX hits (60). `-files` gives the count of hits of each file in place of the lines.

            With no PATH, the search is in the current folder. The files are the files of `git ls-files -co --exclude-standard` in a git tree. Otherwise a walk of the folders skips the folders whose names start with a dot and the build folders. A search skips a binary file, and a file larger than 4 MB that no PATH names. A line of a result loses the white space at its ends. The last line gives the counts.
        }
        returns {The hits, or `no match`.}
        example {ztcl::code grep two b.txt} "b.txt\n  2: two\n  3: two\n2 hits in 1 file"
        example {ztcl::code grep {fn \w+} . -re -files} "a.zig 1\n1 hit in 1 file"
        example {ztcl::code grep zzz .} {no match}
        error {ztcl::code grep} {grep PATTERN ?PATH ...? ?-re? ?-w? ?-i? ?-glob G? ?-c N? ?-n MAX? ?-files?} {ZTCL CODE USAGE}
        error {ztcl::code grep x nope} {no file or folder nope} {ZTCL CODE NOFILE}

        option -re {
            type {flag}
            summary {Makes PATTERN a regular expression.}
            description {With no `-re`, PATTERN is literal.}
            example {ztcl::code grep {tw.} b.txt -re} {b.txt
  2: two
  3: two
2 hits in 1 file}
            error {ztcl::code grep {(} . -re} {bad pattern: couldn't compile regular expression pattern: parentheses () not balanced} {ZTCL CODE PATTERN} -tcl 8.6
            error {ztcl::code grep {(} . -re} {bad pattern: cannot compile regular expression pattern: parentheses () not balanced} {ZTCL CODE PATTERN} -tcl 9.1
        }

        option -w {
            type {flag}
            summary {Matches whole words only.}
            description {A hit must have no letter, digit, or underscore next to it.}
            example {ztcl::code grep tw b.txt -w} {no match}
            noerrors {A flag has no value to check.}
        }

        option -i {
            type {flag}
            summary {Ignores the case of the letters.}
            description {The case of PATTERN and of the text does not matter.}
            example {ztcl::code grep TWO b.txt -i} {b.txt
  2: two
  3: two
2 hits in 1 file}
            noerrors {A flag has no value to check.}
        }

        option -glob {
            value G
            type {pattern}
            summary {Keeps the files whose names match G.}
            description {A pattern with no `/` matches the name of the file, and a pattern with a `/` matches the full path. G can have several patterns with commas, and `-glob` can come more than once.}
            example {ztcl::code grep two . -glob *.txt} {b.txt
  2: two
  3: two
2 hits in 1 file}
            error {ztcl::code grep two . -glob} {-glob needs a value: grep PATTERN ?PATH ...? ?-re? ?-w? ?-i? ?-glob G? ?-c N? ?-n MAX? ?-files?} {ZTCL CODE USAGE}
        }

        option -c {
            value N
            type {integer}
            summary {Shows N lines of context around each hit.}
            description {A line of context has `-` after its number.}
            example {ztcl::code grep one b.txt -c 1} {b.txt
  1: one
  2- two
1 hit in 1 file}
            error {ztcl::code grep two . -c} {-c needs a value: grep PATTERN ?PATH ...? ?-re? ?-w? ?-i? ?-glob G? ?-c N? ?-n MAX? ?-files?} {ZTCL CODE USAGE}
        }

        option -n {
            value MAX
            type {integer}
            default {60}
            summary {Shows at most MAX hits.}
            description {The last line gives the count of the hits that it does not show.}
            example {ztcl::code grep two b.txt -n 1} {b.txt
  2: two
2 hits in 1 file, 1 shown: -n for more, -files for the counts}
            error {ztcl::code grep two . -n} {-n needs a value: grep PATTERN ?PATH ...? ?-re? ?-w? ?-i? ?-glob G? ?-c N? ?-n MAX? ?-files?} {ZTCL CODE USAGE}
        }

        option -files {
            type {flag}
            summary {Gives the count of hits of each file in place of the lines.}
            description {The count of a file is the count of its hits, with no line of text.}
            example {ztcl::code grep two . -files} {b.txt 2
2 hits in 1 file}
            noerrors {A flag has no value to check.}
        }
    }

    subcommand def {
        synopsis {ztcl::code def NAME ?PATH ...? ?-glob G? ?-show?}
        summary {Gives each definition of a name in the tree, with its line range.}
        description {
            Looks for NAME in the outline of each file of the tree that has NAME as a word. A NAME `A.b` is a definition `b` inside a definition `A`. `-show` gives the lines of each definition. The files and `-glob` are those of `grep`.
        }
        returns {A line `FILE:A-B TEXT` for each definition, or `no definition of NAME`.}
        example {ztcl::code def Point.len} {a.zig:6-8 pub fn len(p: Point) i32}
        example {ztcl::code def nope} {no definition of nope}
        error {ztcl::code def} {def NAME ?PATH ...? ?-glob G?} {ZTCL CODE USAGE}
        option -glob {
            type {pattern}
            summary {Keeps the files whose names match the pattern.}
        }
        option -show {
            type {flag}
            summary {Gives the lines of each definition.}
        }
    }

    subcommand outline {
        synopsis {ztcl::code outline FILE ?FILE ...? ?-full?}
        summary {Gives the definitions of each file with their line ranges.}
        description {
            The first line gives the file and its count of lines. Each other line is the range of a definition and its first line, indented two spaces for each outer definition. A first line longer than 110 characters is cut, and `-full` keeps it.

            The rules are for Zig, Tcl, Python, JavaScript and TypeScript, C, Go, Rust, shell, and Markdown, by the extension of the file. The end of a definition comes from its braces, from the indent in Python, and from the next heading in Markdown. A brace in a string or a comment does not count.
        }
        returns {The outline.}
        example {ztcl::code outline a.zig} "a.zig 9 lines\n3-9 pub const Point = struct\n  6-8 pub fn len(p: Point) i32"
        example {ztcl::code outline c.md} "c.md 5 lines\n1-5 # Title\n  3-5 ## Part"
        error {ztcl::code outline b.txt} {no outline rules for b.txt: the languages are zig, tcl, py, js, c, go, rs, sh, and md} {ZTCL CODE LANG}
        option -full {
            type {flag}
            summary {Keeps the first line of a definition whole.}
        }
    }

    subcommand show {
        synopsis {ztcl::code show FILE ?SPEC ...? ?-n MAX?}
        summary {Gives lines of a file with their numbers.}
        description {
            A SPEC is `A-B`, `A+N` (N lines from A), `A` (40 lines from A), `-N` (the last N lines), `A-` (to the end), or the name of a definition, as in `def`. With no SPEC, the full file shows. At most MAX lines (300) of each SPEC show, and a last line gives the command for the rest. A name that is not in the outline gives the error `NONAME` with the names that have the text of NAME.
        }
        returns {The lines as `N<tab>TEXT`.}
        example {ztcl::code show a.zig len} "6\t    pub fn len(p: Point) i32 \{\n7\t        return p.x;\n8\t    \}"
        example {ztcl::code show b.txt -1} "3\ttwo"
        error {ztcl::code show a.zig Pt} {no entry Pt in the outline of a.zig} {ZTCL CODE NONAME}
        error {ztcl::code show nope.txt} {no file nope.txt} {ZTCL CODE NOFILE}
        option -n {
            type {integer}
            summary {Sets the most lines to show for each SPEC.}
        }
    }

    subcommand files {
        synopsis {ztcl::code files ?PATH ...? ?-glob G? ?-n MAX?}
        summary {Gives the files of the tree.}
        description {
            The files and `-glob` are those of `grep`. At most MAX files (200) show, and a last line gives the count of the rest.
        }
        returns {One path on each line.}
        example {ztcl::code files . -glob *.zig,*.md} "a.zig\nc.md"
        error {ztcl::code files nope} {no file or folder nope} {ZTCL CODE NOFILE}
        option -glob {
            type {pattern}
            summary {Keeps the files whose names match the pattern.}
        }
        option -n {
            type {integer}
            summary {Sets the most files to show.}
        }
    }

    subcommand tree {
        synopsis {ztcl::code tree ?PATH? ?-depth N?}
        summary {Gives the folders of the tree with the count of files of each one.}
        description {
            The first line gives PATH and the count of its own files. Each other line is a folder to the depth N (2), indented by its depth, with the count of the files in it and its subfolders.
        }
        returns {The folders.}
        example {ztcl::code tree} {. 3 files here}
        error {ztcl::code tree a b} {tree ?PATH? ?-depth N?} {ZTCL CODE USAGE}
        option -depth {
            type {integer}
            summary {Sets the depth of the folders to show.}
        }
    }

    subcommand replace {
        synopsis {ztcl::code replace FILE OLD NEW ?-all?}
        summary {Changes the one place of a text in a file.}
        description {
            OLD must be at exactly one place of FILE, unless `-all`, which changes each place. A text at more than one place gives the error `AMBIGUOUS` with the lines of the places. A text that is not in the file gives the error `NOMATCH` with the lines that have the text with other white space, or with the first line of OLD that differs from the file.

            The file is read and written as UTF-8 with no change of its line ends. A binary file gives the error `BINARY`.
        }
        returns {A line `FILE:A-B +ADDED -REMOVED` for each change.}
        example {ztcl::code replace a.zig "x: i32," "x: i64,"} {a.zig:4 +1 -1}
        example {ztcl::code replace b.txt two 2 -all} "b.txt:2 +1 -1\nb.txt:3 +1 -1"
        error {
            put d.txt "a\na\n"
            ztcl::code replace d.txt a b
        } {the text is at 2 places of d.txt: lines 1, 2. Give more text, or use -all.} {ZTCL CODE AMBIGUOUS}
        error {ztcl::code replace a.zig "y: i32," x} {the text is not in a.zig, and no line of it is in a.zig} {ZTCL CODE NOMATCH}
        option -all {
            type {flag}
            summary {Changes each place of OLD.}
        }
    }

    subcommand edit {
        synopsis {ztcl::code edit FILE {OLD NEW ?OLD NEW ...?}}
        summary {Makes several changes in one file, all of them or none.}
        description {
            Each OLD must be at one place of the file before the changes, as in `replace`, and two OLD texts must not overlap. One bad OLD stops all changes. `-all` changes each place of each OLD.
        }
        returns {A line `FILE:A-B +ADDED -REMOVED` for each change, in the order of the file.}
        example {ztcl::code edit a.zig {"const std" "const s" "return p.x;" "return p.x * 2;"}} "a.zig:1 +1 -1\na.zig:7 +1 -1"
        error {ztcl::code edit a.zig {"fn len" x "len(p" y}} {two old texts overlap at line 6 of a.zig} {ZTCL CODE OVERLAP}
        error {ztcl::code edit a.zig {x}} {edit FILE {OLD NEW ?OLD NEW ...?}} {ZTCL CODE USAGE}
    }

    subcommand lines {
        synopsis {ztcl::code lines FILE A B TEXT ?-expect T?}
        summary {Replaces a range of lines of a file.}
        description {
            Replaces lines A to B with TEXT, as whole lines: a TEXT with no line end at its end gets one. An empty TEXT removes the lines. B is A - 1 to put TEXT before line A. With `-expect T`, the lines must have the text T, or the error `EXPECT` gives the lines.
        }
        returns {`FILE:A-B +ADDED -REMOVED`.}
        example {ztcl::code lines b.txt 2 3 "2\n3\n4"} {b.txt:2-4 +3 -2}
        example {ztcl::code lines b.txt 1 1 ""} {b.txt:1 -1}
        error {ztcl::code lines b.txt 5 6 x} {bad range 5-6: b.txt has 3 lines} {ZTCL CODE RANGE}
        error {ztcl::code lines b.txt 1 1 x -expect zero} "lines 1-1 of b.txt do not have the text of -expect:\n1\t2" {ZTCL CODE EXPECT}
        option -expect {
            type {string}
            summary {Sets the text that the old lines must have.}
        }
    }

    subcommand insert {
        synopsis {ztcl::code insert FILE LINE TEXT}
        summary {Puts lines before a line of a file.}
        description {
            Puts TEXT, as whole lines, before line LINE. LINE `end` adds TEXT after the last line.
        }
        returns {`FILE:A-B +ADDED -0`.}
        example {ztcl::code insert b.txt end three} {b.txt:4 +1 -0}
        error {ztcl::code insert b.txt 9 x} {bad line 9: b.txt has 4 lines} {ZTCL CODE RANGE}
    }

    subcommand write {
        synopsis {ztcl::code write FILE TEXT}
        summary {Makes or replaces a file.}
        description {
            Writes TEXT to FILE as UTF-8, and makes its folders.
        }
        returns {`FILE: new, N lines`, or `FILE: N lines, was M`.}
        example {ztcl::code write sub/e.txt "x\ny\n"} {sub/e.txt: new, 2 lines}
        example {ztcl::code write b.txt "x"} {b.txt: 1 line, was 3}
        error {ztcl::code write b.txt} {write FILE TEXT} {ZTCL CODE USAGE}
    }

    subcommand sub {
        synopsis {ztcl::code sub OLD NEW ?PATH ...? ?-re? ?-w? ?-i? ?-glob G? ?-dry?}
        summary {Changes a text in each file of the tree.}
        description {
            OLD is literal unless `-re`, and NEW is literal unless `-re`, which gives NEW the `&` and `\N` of `regsub`. The files and the options `-w`, `-i`, and `-glob` are those of `grep`. The changes stay inside lines. `-dry` gives the changed lines and writes no file.
        }
        returns {A line for each changed file with the count and the lines, and a last line with the counts.}
        example {ztcl::code sub two 2 . -dry} "b.txt 2\n  2: 2\n  3: 2\n2 changes in 1 file, no file written: -dry"
        example {ztcl::code sub two 2 .} "b.txt 2: lines 2, 3\n2 changes in 1 file"
        error {ztcl::code sub x} {sub OLD NEW ?PATH ...? ?-re? ?-w? ?-i? ?-glob G? ?-dry?} {ZTCL CODE USAGE}
        option -re {
            type {flag}
            summary {Reads OLD and NEW as a regular expression and its replacement.}
        }
        option -w {
            type {flag}
            summary {Matches whole words only.}
        }
        option -i {
            type {flag}
            summary {Ignores the case of the letters.}
        }
        option -glob {
            type {pattern}
            summary {Keeps the files whose names match the pattern.}
        }
        option -dry {
            type {flag}
            summary {Gives the changed lines and writes no file.}
        }
    }

    subcommand run {
        synopsis {ztcl::code run ?-keep RE? ?-c N? ?-tail N? ?-all? ?-ask QUESTION? ?-cd DIR? COMMAND ?ARG ...?}
        summary {Runs a program and gives short output.}
        description {
            Runs COMMAND with the error output in the output. One word with a space is a shell command line for `sh -c`. The options end at the first word that is not an option. `-cd DIR` runs the program in DIR.

            The first line is `exit STATUS, N lines`, and the time with the capability `clock`. The output loses the escapes of the terminal, a line with a CR keeps only its text after the last CR, and a run of equal lines is one line with a count. After a status of 0, the last 5 lines show. After another status, the lines that match `-keep RE` show, with 1 line before and `-c N` lines (2) after, and then the last 20 lines. With no `-keep`, the lines with words such as `error`, `failed`, `panic`, and `expected` match. `-tail N` sets the count of last lines, and `-all` gives each line. At most 120 lines show.

            A run of more than 25 lines writes the full output to a log, and the first line gives its path. The log folder is `ztcl-code` in the git folder, or `/tmp/ztcl-code`, with the 20 newest logs. `-ask QUESTION` sends a longer output to the model of `digest` and gives its answer in place of the lines.
        }
        returns {The first line and the lines of the output.}
        example {regsub {, [0-9.]+s} [ztcl::code run {echo a; echo b}] ""} "exit 0, 2 lines\na\nb"
        example {regsub {, [0-9.]+s} [ztcl::code run -tail 1 {echo x; echo "error: y"; exit 2}] ""} "exit 2, 2 lines\nx\nerror: y"
        error {ztcl::code run -bogus x} {unknown option "-bogus": run ?-keep RE? ?-c N? ?-tail N? ?-all? ?-ask QUESTION? ?-cd DIR? COMMAND ?ARG ...?} {ZTCL CODE USAGE}
        option -keep {
            type {pattern}
            summary {Sets the regular expression of the lines to keep after an error.}
        }
        option -c {
            type {integer}
            summary {Sets the count of lines to show after each kept line.}
        }
        option -tail {
            type {integer}
            summary {Sets the count of last lines to show.}
        }
        option -all {
            type {flag}
            summary {Shows each line of the output.}
        }
        option -ask {
            type {string}
            summary {Sends a longer output to the model of `digest` and gives its answer in place of the lines.}
        }
        option -cd {
            type {path}
            summary {Runs the program in that folder.}
        }
    }

    subcommand digest {
        synopsis {ztcl::code digest ?-q QUESTION? ?-words N? TEXT}
        summary {Gives the answer of a cheap model to a question about a text.}
        description {
            Sends TEXT and QUESTION to a model and gives its answer in N words (60) or fewer. With no `-q`, the question asks what ran, what failed, and where. The system text tells the model to use only the facts of the text, to copy paths, line numbers, and messages exactly, and to answer "not in the text" when the text has no answer.

            The backend is `claude` (`claude -p` with the model `claude-sonnet-5-5`) when the environment has `CLAUDECODE` or `claude` is on the PATH, then `codex` (`codex exec`), and then `http`, a chat endpoint of the OpenAI API such as llama-server. `ZTCL_CODE_AGENT` names the backend, `ZTCL_CODE_MODEL` sets its model, and `ZTCL_CODE_LLM` sets the URL of `http` and picks it. A text of more than 240,000 characters goes as its start and its end.
        }
        returns {The answer.}
        example {catch {ztcl::code digest x}} 1
        error {ztcl::code digest x} {no model server at 127.0.0.1:9 (couldn't open socket: connection refused). Start llama-server, or set ZTCL_CODE_LLM.} {ZTCL CODE LLM}
        error {ztcl::code digest} {digest ?-q QUESTION? ?-words N? TEXT} {ZTCL CODE USAGE}
        option -q {
            type {string}
            summary {Sets the question for the model.}
        }
        option -words {
            type {integer}
            summary {Sets the most words of the answer.}
        }
    }

    subcommand help {
        synopsis {ztcl::code help}
        summary {Gives a list of the subcommands with their options.}
        description {
            One line for each subcommand, in 15 lines.
        }
        returns {The list.}
        example {llength [split [ztcl::code help] \n]} 15
        error {ztcl::code help x} {wrong # args: should be "ztcl::code help"} {TCL WRONGARGS}
    }

    subcommand script {
        synopsis {ztcl::code script TEXT}
        summary {Runs a script one command at a time and prints the result of each command.}
        description {
            Runs each command of TEXT at the global level, with the subcommands on the path of the global namespace, so `grep x` calls `ztcl::code grep x`. Prints the result of each command at once, unless the result is empty or the command sets a variable, defines a proc, prints, or is a loop or an `if`. An error stops the script. `ztcl code` runs its script with this subcommand.
        }
        returns {An empty string.}
        example {ztcl::code script "set n 2\nshow b.txt \$n+1"} {} -output "2\ttwo\n"
        error {ztcl::code script "set x \{"} {the script has an open brace, quote, or bracket} {ZTCL CODE USAGE}
    }
}
