# Install the tooling and view environment information {#ch:tooling}

ztcl is one program. The same `ztcl` binary runs a script, starts an interactive shell, builds a native program from your scripts, compiles procs to WebAssembly, and runs a debugger. This part of the book shows each of these tools in turn, and this chapter starts at the beginning: it installs ztcl, checks the install, gives an overview of the subcommands of `ztcl`, and shows how to see the version and the settings that change how your scripts run.

The examples of this part use a shell. Each line that starts with `$` is a command, and the text after `#` on that line is a comment that explains it. Lines with no `$` are the output of the command before them. The build of this book runs each of these examples with the `ztcl` of the same commit and compares the output, so the output that you see here is the real output.{^run-checked examples}

## Install ztcl {#sec:install}

The quickest way to install ztcl{^installation} is a package manager. The Homebrew formula works on macOS and on Linux, and the Arch Linux package builds the `main` branch from source:

```sh
$ brew install beetlebugorg/tap/ztcl     # macOS or Linux
$ git clone https://github.com/beetlebugorg/ztcl
$ cd ztcl/packaging/arch/ztcl-git
$ makepkg -si                            # Arch Linux
```

Each release also has an archive for Linux on x86-64 and arm64, macOS on x86-64 and arm64, and Windows on x86-64, with a `SHA256SUMS` file that has the checksum of each archive.{^release archives} The Linux binaries are static: they link with musl and need no shared library.

```sh
$ R=https://github.com/beetlebugorg/ztcl/releases/download
$ A=ztcl-1.0.0-beta.18-x86_64-linux-musl.tar.gz
$ curl -LO $R/v1.0.0-beta.18/$A             # the archive
$ curl -LO $R/v1.0.0-beta.18/SHA256SUMS     # the checksums
$ sha256sum -c SHA256SUMS --ignore-missing
$ tar xzf $A
```

To get the features that are on `main` and not in a release yet, build ztcl from source.{^build from source} The build needs only Zig 0.17.0. It needs no other tool and no C library:

```sh
$ git clone https://github.com/beetlebugorg/ztcl
$ cd ztcl
$ zig build -Doptimize=ReleaseFast    # makes zig-out/bin/ztcl
$ zig build test                      # runs the unit tests
$ zig build wasm                      # makes zig-out/lib/ztcl.wasm
```

> [!HINT]
> A build with no `-Doptimize` flag is a debug build. It has the safety checks of Zig and runs much more slowly. Use it to work on ztcl itself, and use `-Doptimize=ReleaseFast` for the binary that runs your scripts.

> [!NOTE]
> Add `-Dtarget=aarch64-macos`, `-Dtarget=x86_64-windows`, or another target to the `zig build` command to cross-compile ztcl. One host builds the binary of each platform.

## Check the install {#sec:check}

Run a script to check the install. The file `sum.tcl` has a proc that adds the numbers below ten million:

```tcl
proc sum {n} {
    set total 0
    for {set i 0} {$i < $n} {incr i} {
        incr total $i
    }
    return $total
}
puts [sum 10000000]
```

Give the name of the file to `ztcl`. By default, ztcl compiles a hot proc to machine code with its JIT{^JIT}. The flag `--no-jit` turns the JIT off, and the result stays the same:

```sh run
$ ztcl sum.tcl                 # with the JIT
49999995000000
$ ztcl --no-jit sum.tcl        # in the interpreter only
49999995000000
```

ztcl follows Tcl 9.1 by default, and Tcl 8.6.16 with `--tcl 8.6`. A script can read the level with `info patchlevel`, as in tclsh:

```tcl run
puts "Tcl [info patchlevel], version [info tclversion]"
```

```output
Tcl 9.1.0, version 9.1
```

Run `ztcl` with no file to start the interactive shell.{^shell} The shell has a line editor, a history, and the completion of command names. Type `exit`, or press Ctrl-D on an empty line, to leave it.

## The ztcl command {#sec:command}

The first word after `ztcl` is a file or a subcommand. These forms work today:

- `ztcl FILE ARG...` runs a script with the arguments in `argv`, and `ztcl` with no file starts the shell.
- `ztcl build` makes one native binary from a Tcl program. The binary has the scripts and the files of the program in it, and it runs on a machine with no ztcl install. Chapter 17 covers it.
- `ztcl compile --wasm` compiles the procs of a script into a WebAssembly module.
- `ztcl debug` runs a script with probes and writes a report of the error, the stack, and the locals of each frame. With `--dap` it is a debugger for an editor, and with `--mcp` it gives the same tools to an agent.
- `ztcl bug` opens the page of a new issue in the browser, with the output of `ztcl env` in its text. `ztcl bug --print` prints the text and the address and opens no page. The text has no file and no variable of the environment.
- `ztcl doc NAME` prints the synopsis, the subcommands, and the options of a command from a table in the program, so it works with no network. `ztcl doc -all` lists each command. The full page of a command, with its description and its examples, is on the site.

The Go toolchain made a set of subcommands familiar: `test`, `fmt`, `vet`, `doc`, `bench`, `version`, `env`, `upgrade`, and `bug`. ztcl has `test`, `fmt`, `vet`, `doc`, `bench`, `version`, `env`, and `bug`. It does not have `upgrade` yet.{^subcommands} The rest of this part of the book describes each one at the place where it fits, with a note like this one:

> [!MISSING]
> `ztcl upgrade` (issue #570). The issue has the design of the command. The chapter and the command go in together.

## Set limits on the command line {#sec:limits}

The flags before the file name configure the interpreter. A script from a user or from the network can loop forever or use all of the memory, so the most important flags are the limits.{^limits} The compute limit counts compute units, a measure of the work of the interpreter, and the memory limit counts bytes:{^compute limit}

```sh run
$ ztcl --compute 1000 sum.tcl  # stop after 1,000 units
sum.tcl:8: compute limit reached
    while executing
"for {set i 0} {$i < $n} {incr i} {
        incr total $i
    }"
    (procedure "sum" line 3)
    invoked from within
"sum 10000000"
    invoked from within
"puts [sum 10000000]"
    (file "sum.tcl" line 8)
```

The script stops at the command that used the last unit, and the lines below the error show where that is. `catch` and `try` cannot catch the limit. The default memory limit of the `ztcl` program is 2 GiB, and `--mem` changes it.

A script also has no access to the host by default: no files, sockets, clock, or processes. The flag `--allow` turns on each capability{^capabilities} by name, and `--root DIR` keeps the file commands inside one folder:

```sh
$ ztcl --mem 67108864 hog.tcl         # at most 64 MiB
$ ztcl --allow channels,file --root . files.tcl
```

Part III explains the capabilities in full. The rest of this chapter uses them only to explain what a script can see of its host.

## View the version {#sec:version}

The version of the Tcl language is the only version that a script can read. `ztcl version` prints the facts of the program itself on one line: its version, the Tcl release that a script gets by default, the target, the build mode, and the commit of a release build.{^version}

```sh
$ ztcl version
ztcl 1.0.0-beta.18 (9.1.0) x86_64-linux-musl fast abc1234
```

`ztcl --version` prints the same line. A build with no `-Dcommit` has no commit at the end of the line.

`ztcl version -m PROGRAM` reads a binary that `ztcl build` made and prints its manifest: the Tcl release, the capabilities, the state of the JIT, and the scripts. It does not run the program.

```sh
$ ztcl build -o myapp --allow file,channels main.tcl
$ ztcl version -m ./myapp
./myapp: a program of ztcl build
tcl 9.1
allow file,channels
jit on
script main.tcl
```

## View environment information {#sec:env}

A script in ztcl runs in a sandbox, so the values that tclsh reads from the host are different. The array `tcl_platform`{^tcl_platform} has the same keys as in tclsh, but the operating system and the machine stay hidden from the script:

```tcl run
foreach key {engine os machine platform pointerSize} {
    puts [format "%-12s %s" $key $tcl_platform($key)]
}
```

```output
engine       ztcl
os           ztcl
machine      generic
platform     unix
pointerSize  8
```

This is on purpose. With no capability on, the output of a script depends only on the script, the seed, and the inputs of the embedder, so a script gives the same result on each host. See [](#sec:limits) for the flags that change this.

You still need the facts of the host and of the build when you report a bug or compare a benchmark: the target, the state of the JIT, the default limits, and the modules in the binary. The command for this is `ztcl env`.{^environment}

`ztcl env` prints each setting as a line `NAME=value`:

```sh
$ ztcl env
ZTCL_VERSION=1.0.0-beta.18
ZTCL_COMMIT=abc1234
ZTCL_TARGET=x86_64-linux-musl
ZTCL_MODE=fast
ZTCL_TCL=9.1.0
ZTCL_JIT=on
ZTCL_JIT_THRESHOLD=2
ZTCL_COMPUTE=unlimited
ZTCL_MEM=2147483648
ZTCL_ALLOW=
ZTCL_MODULES=ztcl::json ztcl::vt ztcl::text
```

`ZTCL_TCL` and `ZTCL_JIT` follow the variables of the same names in the environment, and the other values come from the build. The list of `ZTCL_MODULES` depends on the build. With names, the command prints only their values, one on each line, and `-json` prints one JSON object for tools and agents:

```sh
$ ztcl env ZTCL_TARGET ZTCL_JIT
x86_64-linux-musl
on
$ ztcl env -json
{"ZTCL_VERSION":"1.0.0-beta.18","ZTCL_COMMIT":"abc1234", ...}
```

> [!HINT]
> Give the output of `ztcl env` in a bug report.

## Write code in one format {#sec:fmt}

`ztcl fmt` writes Tcl source in one format, as `gofmt` does for Go, so nobody has to talk about blanks in a review.{^fmt} It has no options for the style: four spaces for each level, one space between words, and at most one empty line in a row. The file `ragged.tcl` needs some help:

```tcl
proc  total {prices} {
  set sum 0
  foreach p   $prices {
      incr sum $p }
  return $sum
}
puts [total {3  4 5}]
```

With `-d` the command prints what would change, and writes nothing:

```sh run
$ ztcl fmt -d ragged.tcl
--- ragged.tcl
+++ ragged.tcl
@@ -1,7 +1,8 @@
-proc  total {prices} {
-  set sum 0
-  foreach p   $prices {
-      incr sum $p }
-  return $sum
+proc total {prices} {
+    set sum 0
+    foreach p $prices {
+        incr sum $p
+    }
+    return $sum
 }
 puts [total {3  4 5}]
```

The list `{3  4 5}` keeps its two blanks. Blanks in a text or in data can matter, so the command leaves them alone. It changes a block in braces only when it knows that the command takes a script there, as `proc` and `foreach` do. A command of your own with a known name, such as `time` or `test`, counts as that one. Before it writes a file, it compares the words of the old and of the new text, and a difference stops it.

`ztcl fmt FILE` writes the file, and `ztcl fmt .` each `*.tcl`, `*.tm`, and `*.test` file below the current folder. `-l` prints only the names of the files that would change. Its status is then 1, so a line in your CI is enough. `ztcl fmt -` reads the standard input, for an editor.

## Find mistakes before a run {#sec:vet}

Tcl looks up a command when it runs the line, so a wrong name in a branch that seldom runs can wait for months. `ztcl vet` reads the code and runs none of it, as `go vet` does.{^vet} The file `greet.tcl` has four mistakes:

```tcl
proc greet {name {mark !}} {
    if {$name eq ""} {
        retrun "Hello$mark"
    }
    return "Hello, $nam$mark"
}
puts [greet]
puts [expr $argc + 1]
```

```sh run
$ ztcl vet greet.tcl
greet.tcl:3: unknown command retrun
greet.tcl:5: nothing in this proc sets the variable nam
greet.tcl:7: greet takes 1 to 2 arguments, and this call has 0
greet.tcl:8: put braces around the expression of expr: with none, Tcl puts in the values before it reads the expression
```

The last one is more than a matter of style. `expr` runs a `[command]` in its text, so an expression with no braces and a value from the network lets a stranger run code in your program.{^expr with no braces}

The other checks find a brace or a quote with no end, a variable that a proc sets and never reads, and a `return` in the script of `catch`, which ends the script and not the proc.

With no name, the command checks each `*.tcl`, `*.tm`, and `*.test` file below the current folder. Give the files of one program together, because a proc of one file is known in all of them. The status is 1 when there is a finding, so a line in your CI is enough. `-json` prints the findings as a list for an editor or an agent.

> [!NOTE]
> Tcl can make a command from any text at run time, so the checks stay silent when the code does not show the answer. A package that ztcl does not know, or a `source` with its path in a variable, can define any name: the check for unknown commands is then off, and the last line on stderr names the commands that it did not check. When the files are your whole program, `-whole` keeps the check on. `-known NAME,NAME` names the commands that your own program adds.

## Run benchmarks {#sec:bench}

`ztcl bench` runs the benchmarks of a program, as `go test -bench` does.{^benchmarks} A benchmark is a proc with no arguments whose name starts with `bench`, in a file whose name ends with `_bench.tcl`:

```tcl
# math_bench.tcl
proc fib {n} {
    if {$n < 2} {return $n}
    expr {[fib [expr {$n - 1}]] + [fib [expr {$n - 2}]]}
}
proc benchFib15 {} {fib 15}
```

With no file, the command runs each `*_bench.tcl` file of the working folder. It calls each proc in a loop, finds a count of calls that fills 1 second, and prints the count, the time of one call, and the compute units of one call:

```sh
$ ztcl bench
benchFib15               7250    165201.4 ns/op    5921.0 units/op
```

The time depends on the machine and on the build. The compute units depend only on the script, so they are the same on each host.

`-run PATTERN` keeps the procs whose names match a regular expression, `-time 200ms` sets the time of one run, and `-count N` gives N runs of each proc. The flags of `ztcl FILE`, such as `--allow` and `--mem`, come before the files.

`-json` writes the runs as one JSON array. `-compare OLD.json` reads such a file and prints the change of the mean time of each proc. With 2 or more runs on each side, the line has a 95 % interval of the change:

```sh
$ ztcl bench -count 5 -json > old.json
$ ztcl bench -count 5 -compare old.json
name                        old ns/op    new ns/op     change
benchFib15                   165201.4     158730.2      -3.9% ±1.2%
```

The interval comes from the normal quantile 1.96, so it is too narrow for a small count of runs.
