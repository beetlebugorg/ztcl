# ztcl lsp

`ztcl lsp` is a language server for Tcl. It speaks the Language Server Protocol (JSON-RPC 2.0 with `Content-Length` headers) on standard input and standard output. An editor starts it and talks to it. You do not run it by hand.

The server never runs the code of a file. It has no network listener. It logs to standard error only. It reads files only below the workspace folders that the editor names.

## What it does

- **Completion.** At the start of a command, the list has the built-in commands and the procs and classes of the open files and of the workspace. In a `namespace eval` block, a proc of that namespace has its short name. After a built-in command, the list has its subcommands, and for a word with `-`, its options. After `$`, it has the parameters of the proc around the cursor and the variables that the proc names before the cursor. Outside a proc, it has the variables of the file that are in no proc. Each entry shows its syntax and one sentence of help.
- **Signature help.** Inside a command, the editor shows the synopsis of a built-in command or subcommand, or the parameters of a proc, and marks the argument at the cursor. For a command with more than one synopsis, the server picks the one with the options that you wrote. A word after the last argument marks nothing.
- **Diagnostics.** On open and on change, the server parses the text. A missing brace, bracket, or quote gives an error with a line and a column. The server also parses the body of each `proc` and `method`. A file with no such error gets the checks of `ztcl vet`:

  | Check | What the editor shows | How |
  |---|---|---|
  | `args` | a call of a built-in command, or of a proc of the same file, with a wrong count of arguments | an error |
  | `unset` | a read of a variable that nothing in the proc can set | a warning |
  | `expr` | an expression with no braces | a warning |
  | `return` | a `return` in the script of `catch` | a warning |
  | `unused` | a variable that the proc sets and never uses | a hint, in gray |

  The server does not look for unknown commands, as one file does not show what the other files of the program define. Run `ztcl vet` on the folder for that. A file over 1 MiB gets the errors of the parser only.
- **Document symbols.** `proc` is a function. `namespace eval` is a namespace, with its procs inside it. `oo::class create` is a class, with its `method` commands inside it.
- **Go to definition.** A proc name under the cursor goes to its `proc`, in the open files and in the `*.tcl`, `*.tm`, and `*.test` files below the workspace folders. A relative name resolves against the `namespace eval` blocks around the cursor, from the inner one out, and then against the global namespace.
- **Find references.** The server lists each call site of a proc: the command word of a command, also inside `proc` and `method` bodies, inside the braced scripts of `if`, `while`, `for`, `foreach`, `lmap`, `catch`, `try`, `switch`, `eval`, `uplevel`, `time`, `dict for`, and `namespace eval`, and inside `[...]`. Names resolve as for definition. With `includeDeclaration` the list has the `proc` line too. For a method, a call is `my NAME` or `$obj NAME` with the same method name. The server cannot tell which class `$obj` has, so it lists the calls by name.
- **Go to implementation.** On the name of an oo method, or on a method name after `my` or `$obj`, the server lists the `method` definitions of that name in all classes. On other names it gives the same answer as go to definition.
- **Call hierarchy.** `prepareCallHierarchy` gives an item for a proc or a method. `incomingCalls` lists the procs and methods that call it, with the ranges of the calls. `outgoingCalls` lists the procs and methods that its body calls. A call at the top level of a file has no caller item, so `incomingCalls` leaves it out.
- **Hover.** A built-in command shows its synopsis and the first sentence of its reference entry. A proc shows its `proc NAME ARGS` line and the comment lines just above it.
- **Workspace symbols.** The editor finds the procs and classes of the workspace by a part of the name.

Completion and signature help read the text up to the cursor, so they work in a file with an open brace or bracket. The list has at most 500 entries. When more match, the editor asks again after the next letter.

Diagnostics from the bytecode compiler and formatting are not in the server.

### Fresh files

The server keeps the mtime and size of each file that it read from the workspace. Before a request it checks them. A file that changed is read again. A file that is gone leaves the index. An edit by a tool outside the editor is seen with no message from the editor. The server also handles `textDocument/didSave` and `workspace/didChangeWatchedFiles`. If the client accepts dynamic registration, the server asks for `**/*.{tcl,tm,test}`. A new file under a workspace folder enters the index by that message. The server does not look for new files at other times. An open document always has priority over the file on the disk.

### Time budget

A request works for at most 2 seconds. Then it stops the scan of the files and returns what it found. A result is partial in that case. A request that touches a few files is not affected.

## Limits

| Limit | Value |
|---|---|
| Size of one message | 16 MiB (a larger message is dropped) |
| Nesting of JSON | 64 levels |
| Open documents | 1,000 |
| Text of all open documents | 256 MiB |
| Files scanned in the workspace | 20,000 |
| Size of one scanned file | 4 MiB |
| Work of one request | 2 seconds |
| Results of one list, and entries of a completion | 500 |
| Call sites kept for each file | 200,000 |

A broken or huge message gets an error answer or is dropped. It does not stop the server. The server does not scan folders whose name starts with a dot, `node_modules`, or `zig-out`.

The scanner does not run code, so it does not see a name that a script builds at run time, a proc that `interp alias` or `rename` makes, or a command that `eval` builds from a string. The server skips calls of the most common built-in commands (`set`, `puts`, `if`, and so on) in the call index. A proc with one of those names has no call sites.

Columns are in UTF-16 code units, as the protocol says. The server converts them to and from the UTF-8 text.

## Claude Code

Claude Code calls `goToDefinition`, `findReferences`, `hover`, `documentSymbol`, `workspaceSymbol`, `goToImplementation`, and the three call hierarchy operations. It also shows the diagnostics after an edit. The repo has a plugin for this: `tools/claude/plugins/ztcl-lsp`, with the marketplace file `.claude-plugin/marketplace.json` at the root of the repo.

The wrapper `bin/ztcl-lsp` of the plugin starts the first of these that exists: `$CLAUDE_PROJECT_DIR/zig-out/bin/ztcl`, `./zig-out/bin/ztcl`, and `ztcl` on the PATH. It passes `lsp` and its own arguments to that program. If none exists, it writes one line to standard error and exits with status 1.

To install the plugin from a checkout of the repo, run these commands in Claude Code:

```
/plugin marketplace add /path/to/ztcl
/plugin install ztcl-lsp@ztcl
```

To turn it on for each user of a project, put this in `.claude/settings.json`:

```json
{
  "extraKnownMarketplaces": {
    "ztcl": {
      "source": { "source": "directory", "path": "." }
    }
  },
  "enabledPlugins": {
    "ztcl-lsp@ztcl": true
  }
}
```

Without the plugin, a plugin with this `.lsp.json` also works:

```json
{
  "ztcl": {
    "command": "ztcl",
    "args": ["lsp"],
    "extensionToLanguage": {".tcl": "tcl", ".tm": "tcl", ".test": "tcl"},
    "restartOnCrash": true
  }
}
```

## VS Code

VS Code has no setting for a generic server. Use an extension that starts a server from a command, such as "Generic LSP Client", and give it the command `ztcl` with the argument `lsp` for the language `tcl`.

## Neovim

```lua
vim.lsp.config('ztcl', {
  cmd = { 'ztcl', 'lsp' },
  filetypes = { 'tcl' },
  root_markers = { '.git' },
})
vim.lsp.enable('ztcl')
```

Neovim 0.11 or later reads this form. Files with the extensions `.tm` and `.test` need `vim.filetype.add({ extension = { tm = 'tcl', test = 'tcl' } })`.

## Helix

Add this to `languages.toml`:

```toml
[language-server.ztcl]
command = "ztcl"
args = ["lsp"]

[[language]]
name = "tcl"
language-servers = ["ztcl"]
```

## Test

`zig-out/bin/ztcl --allow file,channels,exec --tclsh tests/lsp/lsp.tcl` starts the server through a pipe and checks each feature. `zig build test` runs the unit tests of `src/lsp.zig`, which include a fuzz of the message handler.
