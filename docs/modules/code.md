# Module ztcl::code

`ztcl::code` has tools to read, search, edit, and test a source tree. The output of each tool is short, so a coding agent that calls the tools from a shell reads few tokens. `ztcl code` runs the tools from the command line.

```sh
ztcl code 'grep evalScript src -glob *.zig -n 5'
ztcl code 'def runScript
show src/modules.zig runScript'
ztcl code replace src/modules.zig 'try runScript(it, m.script);' 'try runScript(it, m.script); // the module'
ztcl code 'run -ask "Which tests failed?" {zig build test}'
```

## The program

```sh
ztcl code 'SCRIPT'       # runs the script and prints the result of each command
ztcl code CMD ARG ...    # runs one command with the words as the shell gives them
ztcl code < script.tcl   # runs the script of stdin
```

`ztcl code` turns on `file`, channels, `exec`, `clock`, `socket`, and `env`, with the files of the host. Each program of `exec` gets the environment of the runner. The network policy of `socket` allows the loopback addresses and the host and the port of `ZTCL_CODE_LLM`.

> [!WARNING]
> `ztcl code` has `exec`, so a script has the full power of the user. It is a tool for a trusted script on your own tree. It is not a sandbox.

A script runs one command at a time. The program prints the result of each command at once, unless the result is empty or the command sets a variable, defines a proc, or is a loop. An error prints `error: MESSAGE` after the output of the commands before it and ends the program with the exit code 1. A script is Tcl, so put a shell command line or a text with `$` or `[` in braces.

In a script of `package require ztcl::code`, call the tools as `ztcl::code grep ...`. The module needs the capabilities `file` and `channels`. `run`, the file list of git, and the backends `claude` and `codex` also need `exec`. The backend `http` needs `socket` and the module `ztcl::json`.

## The output

- A line of a file is `N<tab>TEXT`.
- A change is `FILE:A-B +ADDED -REMOVED`. A-B is the range of the new lines. A change that only removes lines is `FILE:A -REMOVED`.
- A long list stops at a limit. Its last line gives the count of the rest and the option that shows them.
- An error gives the lines for the next try: the places of a text that is not unique, the lines that have the text with other white space, or the first line that differs.

## Commands

| Command | What it does |
|---|---|
| `grep PATTERN ?PATH ...? ?-re? ?-w? ?-i? ?-glob G? ?-c N? ?-n MAX? ?-files?` | Searches the files. PATTERN is literal unless `-re`. `-w` matches whole words, `-i` ignores case, `-c N` shows N lines of context, `-n MAX` shows at most MAX hits (60), and `-files` gives the count of each file. |
| `def NAME ?PATH ...? ?-glob G? ?-show?` | Gives each definition of NAME in the tree, with its line range. `A.b` is a definition `b` inside `A`. `-show` gives the lines. |
| `outline FILE ?FILE ...? ?-full?` | Gives the definitions of each file with their line ranges, indented by nesting. |
| `show FILE ?SPEC ...? ?-n MAX?` | Gives lines with numbers. A SPEC is `A-B`, `A+N`, `A` (40 lines), `-N` (the last N lines), `A-` (to the end), or the name of a definition. At most MAX lines (300) show. |
| `files ?PATH ...? ?-glob G? ?-n MAX?` | Gives the files of the tree. |
| `tree ?PATH? ?-depth N?` | Gives the folders to the depth N (2), with the count of files of each one. |
| `replace FILE OLD NEW ?-all?` | Changes the one place of the text OLD to NEW. `-all` changes each place. |
| `edit FILE {OLD NEW ?OLD NEW ...?}` | Makes several changes in one file. Each OLD must be at one place of the file before the changes. One bad OLD stops all changes. |
| `lines FILE A B TEXT ?-expect T?` | Replaces lines A to B with TEXT. An empty TEXT removes the lines. With `-expect`, the lines must have the text T. |
| `insert FILE LINE TEXT` | Puts TEXT before line LINE. LINE `end` adds TEXT at the end. |
| `write FILE TEXT` | Makes or replaces a file, and its folders. |
| `sub OLD NEW ?PATH ...? ?-re? ?-w? ?-i? ?-glob G? ?-dry?` | Changes OLD to NEW in each file. `-dry` gives the changes and writes no file. |
| `run ?-keep RE? ?-c N? ?-tail N? ?-all? ?-ask Q? ?-cd DIR? COMMAND ?ARG ...?` | Runs a program and gives short output. |
| `digest ?-q QUESTION? ?-words N? TEXT` | Gives the answer of a model to QUESTION about TEXT. |
| `help` | Gives a list of the commands, in 15 lines. |
| `script TEXT` | Runs TEXT as `ztcl code` runs it. |

### Search

A search reads the files of `git ls-files -co --exclude-standard`: the tracked files and the new files that git does not ignore. Outside a git tree, or with no `exec`, it walks the folders and skips each folder whose name starts with a dot, and `zig-out`, `zig-cache`, `node_modules`, `target`, `build`, `dist`, and `__pycache__`. A file with a NUL byte in its first 8,000 bytes is binary, and a search skips it. A search also skips a file larger than 4 MB unless a PATH names it.

A pattern of `-glob` with no `/` matches the name of the file, and a pattern with a `/` matches the full path. `-glob` can come more than once, and a value can have several patterns with commas: `-glob *.zig,*.tcl`.

A line of a result loses the white space at its ends. A line longer than 160 characters shows as a part around the match.

### Outline

The outline has rules for Zig, Tcl, Python, JavaScript and TypeScript, C, Go, Rust, shell, and Markdown, by the extension of the file. The end of a definition comes from its braces, from the indent in Python, and from the next heading in Markdown. A brace in a string or a comment does not count. The rules are regular expressions, so a definition in an unusual form can be missing.

### Edits

A file is read and written as UTF-8 with no change of its line ends, so a CRLF file keeps its CRs. A binary file gives an error. A text of `lines`, `insert`, and `write` is whole lines: `lines` and `insert` add a line end to a TEXT that has none.

### run

`run` runs COMMAND with the error output in the output. One word with a space is a shell command line for `sh -c`. The first line is `exit STATUS, N lines, T s`. The output loses the escapes of the terminal, and a line with a CR keeps only its text after the last CR, so a progress line shows once. A run of equal lines is one line with a count, such as `ok (x40)`.

The other lines are:

- after a status of 0: the last 5 lines;
- after another status: the lines that match `-keep RE`, with 1 line before and `-c N` lines (2) after, and the last 20 lines. With no `-keep`, the lines with words such as `error`, `failed`, `panic`, and `expected` match.

`-tail N` sets the count of last lines, and `-all` gives each line. At most 120 lines show. A run of more than 25 lines writes the full output to a log and gives its path on the first line. The log folder is `ztcl-code` in the git folder, which git does not track, or `/tmp/ztcl-code`. It keeps the 20 newest logs. Search a log with `grep PATTERN .git/ztcl-code/run-3.log`.

### The model

`digest` and `run -ask QUESTION` send a text to a model and give its answer. `run -ask` sends the output of a run of more than 25 lines. It gives the first line of the run, with the log, the backend, and the time of the model, and then the answer. A shorter output shows as it is.

The backend is the CLI of the agent that runs the tool, with a cheaper model than the model of the agent:

| Backend | When | Call | Model |
|---|---|---|---|
| `claude` | `CLAUDECODE` is set, or `claude` is on the PATH | `claude -p` with its own system text, no tools, no MCP servers, and no saved session | `claude-sonnet-5-5` |
| `codex` | `codex` is on the PATH and `claude` is not | `codex exec` in a read-only sandbox, with no saved session | the default of codex |
| `http` | `ZTCL_CODE_LLM` is set, or no CLI is on the PATH | a POST to a chat endpoint of the OpenAI API, such as [llama-server](https://github.com/ggml-org/llama.cpp) | the default of the server |

| Variable | Value |
|---|---|
| `ZTCL_CODE_AGENT` | `claude`, `codex`, or `http`: the backend. |
| `ZTCL_CODE_MODEL` | The model of the backend. |
| `ZTCL_CODE_LLM` | The URL of the chat endpoint of `http`, `http://` only. The default is `http://127.0.0.1:8080/v1/chat/completions`. |

A CLI runs in `/tmp`, so it reads no `CLAUDE.md` or `AGENTS.md` of the tree. The backend `http` turns the thinking of a Qwen model off, and the module removes `<think>` blocks from each answer.

The system text tells the model to answer with facts of the text only, to copy paths, line numbers, and messages exactly, and to answer "not in the text" when the text has no answer. A model can still make an error, so check a fact in the log before you act on it. A text of more than 240,000 characters goes as its start and its end, with a mark between them. `-words N` sets the length of the answer (60 words).

## Errors

Each error has a code that starts with `ZTCL CODE`: `USAGE`, `NOFILE`, `NOTFILE`, `BINARY`, `NOMATCH`, `AMBIGUOUS`, `OVERLAP`, `RANGE`, `EXPECT`, `NONAME`, `LANG`, `PATTERN`, `CAPABILITY`, and `LLM`.
