# Test drivers

Tests that drive the `ztcl` program from the outside: on a pseudo-terminal, against OpenSSL, against outside spec files, or with a fresh cache. Most drivers print one line for each case, `ok` or `FAIL`. Each one exits with 1 when a case fails. A check of `./dev check` with the same name runs the tool, where one exists.

## shell-tui.tcl, allow-tui.tcl, and observe-tui.tcl

Each tool starts the `ztcl` program on a pseudo-terminal, sends keys, and checks the cells of the screen through `ztcl::vt`.

| Tool | What it tests |
|---|---|
| `shell-tui.tcl` | The fixed region under the prompt and the editor of commands of many lines of the shell. |
| `allow-tui.tcl` | The question of the capability lines of a script (`src/cli/scriptallow.zig`), each answer, and the stored answer. |
| `observe-tui.tcl` | The panel of `ztcl top` against a program that runs with `--observe`. |

```sh
ztcl --allow exec,channels,file,clock,env,event --tclsh tools/test/shell-tui.tcl RUNNER
ztcl --allow exec,channels,file,clock,env,event --tclsh tools/test/allow-tui.tcl RUNNER
ztcl --allow file,channels,exec,event,clock --tclsh tools/test/observe-tui.tcl RUNNER
```

RUNNER is a full path. The first lines of `allow-tui.tcl`:

```text
ok   the question names the script, each capability, and the root
ok   no: the script does not run
ok   yes: the script runs with the capabilities
```

## shell-pty.tcl

Tests the interactive shell of the `ztcl` program in a pseudo-terminal. Each case starts the `ztcl` program with a new HOME, sends keys, and checks the text of the screen with the escape sequences removed.

```sh
zig-out/bin/ztcl --allow exec,channels,file,clock,env,event --tclsh tools/test/shell-pty.tcl [runner]
```

```text
ok   a result prints
...
ok   the rc file sets the prompt
```

The last line is `failed: N` when a case fails.

## markdown-spec.tcl and markdown-spec.zig

Runs the examples of the CommonMark spec and of the GFM spec on the Markdown reader. The tool fetches each spec file at a pinned version into a cache folder and checks its SHA-256. `markdown-spec.zig` is the `ztcl` program of the examples (`zig build markdown-spec`).

```sh
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/test/markdown-spec.tcl [-v]
```

```text
CommonMark 0.31.2:
652 passed, 0 failed
GFM 0.29.0.gfm.14:
24 passed, 0 failed
```

## json-test.zig

Runs the files of JSONTestSuite (`test_parsing/`) through both forms of the JSON parser and through `std.json.Scanner`. Each `y_` file must parse, and each `n_` file must fail.

```sh
zig build json-test -- path/to/JSONTestSuite/test_parsing
```

Not run here: it needs a copy of JSONTestSuite.

## tls-interop.tcl

Runs the TLS client of ztcl against `openssl s_server` on 127.0.0.1, with a CA and a leaf for each key kind. `socket` runs the same checks with `ztcl::tls socket`, and `server` connects to the ztcl server with `openssl s_client` and `curl`. Run it in the root folder of the project.

```sh
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/test/tls-interop.tcl [--quick] client
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/test/tls-interop.tcl socket
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/test/tls-interop.tcl [--quick] server
```

Not run here: the check `tls-interop` of `./dev check` runs it.

## sqlite-fresh.tcl

Builds and runs the smoke test of the module sqlite with a new global cache of Zig and a new folder of packages, as a machine with no copy of the SQLite package does (ztcl#1247).

```sh
zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/test/sqlite-fresh.tcl
```

Not run here: it downloads the packages and builds from an empty cache, which lasts several minutes.

## agent-llm.tcl

Runs `tests/llm/agent.tcl` against a local model with an OpenAI-compatible API, for example llama-server. The endpoint must be a loopback address. CI does not run it.

```sh
ZTCL_TEST_LLM=http://127.0.0.1:8090/v1 [ZTCL_TEST_MODEL=name] \
  zig-out/bin/ztcl --allow file,channels,exec,env --tclsh tools/test/agent-llm.tcl
```

With no `ZTCL_TEST_LLM`:

```text
skip: no ZTCL_TEST_LLM
```

## pdf-text.tcl

Compares the words of `ztcl::pdf extract` with those of `pdftotext` of Poppler, page by page. For each file it prints the recall and the precision of the words, counted as multisets on each page. With `-v` it also prints the words that differ on the pages under 95% recall. With no `pdftotext` it prints `skip` and exits with 0.

```sh
zig-out/bin/ztcl --allow file,channels,exec,package --tclsh tools/test/pdf-text.tcl ?-v? FILE ...
```
