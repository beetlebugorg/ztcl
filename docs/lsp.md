# ztcl lsp

`ztcl lsp` is a language server for Tcl. It speaks the Language Server Protocol (JSON-RPC 2.0 with `Content-Length` headers) on standard input and standard output. An editor starts it and talks to it. You do not run it by hand.

The server never runs the code of a file. It has no network listener. It logs to standard error only. It reads files only below the workspace folders that the editor names.

## What it does

Stage 1 gives these features:

- **Diagnostics.** On open and on change, the server parses the text. A missing brace, bracket, or quote gives an error with a line and a column. The server also parses the body of each `proc` and `method`.
- **Document symbols.** `proc` is a function. `namespace eval` is a namespace, with its procs inside it. `oo::class create` is a class, with its `method` commands inside it.
- **Go to definition.** A proc name under the cursor goes to its `proc`, in the open files and in the `*.tcl`, `*.tm`, and `*.test` files below the workspace folders. A relative name resolves against the `namespace eval` blocks around the cursor, from the inner one out, and then against the global namespace.
- **Hover.** A built-in command shows its synopsis and the first sentence of its reference entry. A proc shows its `proc NAME ARGS` line and the comment lines just above it.
- **Workspace symbols.** The editor finds the procs and classes of the workspace by a part of the name.

Completion, signature help, diagnostics from the bytecode compiler, and formatting are not in stage 1.

## Limits

| Limit | Value |
|---|---|
| Size of one message | 16 MiB (a larger message is dropped) |
| Nesting of JSON | 64 levels |
| Open documents | 1,000 |
| Text of all open documents | 256 MiB |
| Files scanned in the workspace | 20,000 |
| Size of one scanned file | 4 MiB |

A broken or huge message gets an error answer or is dropped. It does not stop the server. The server does not scan folders whose name starts with a dot, `node_modules`, or `zig-out`.

Columns are in UTF-16 code units, as the protocol says. The server converts them to and from the UTF-8 text.

## Claude Code

Add a plugin with a file `.lsp.json`:

```json
{
  "ztcl": {
    "command": "ztcl",
    "args": ["lsp"],
    "extensionToLanguage": {".tcl": "tcl", ".tm": "tcl", ".test": "tcl"}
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
