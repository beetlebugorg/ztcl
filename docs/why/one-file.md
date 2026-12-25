# Why ztcl: ship one file

`ztcl build` writes one program file with the scripts and the data of a tool in it, and the file runs with no install step.

## Who has this problem

You wrote a tool, and other people want it. They have Linux, macOS, or Windows, and they do not have your language or its packages. You want to give them one file that runs.

## What people use today

- Shell scripts.
- Python with a bundler.
- Go.
- A JavaScript runtime that writes one file: `deno compile` or `bun build --compile`.

## What ztcl gives

| Claim | Proof |
|---|---|
| `ztcl build` writes one program from scripts and data files. | [`tools/dev/checks/targets.tcl`](../../tools/dev/checks/targets.tcl): `check build-native` |
| One host builds the program for 6 targets: Linux, macOS, and Windows, on x86-64 and arm64. | [`tools/dev/checks/targets.tcl`](../../tools/dev/checks/targets.tcl): `x86_64-linux aarch64-linux x86_64-macos aarch64-macos x86_64-windows aarch64-windows` |
| `ztcl build --strip` leaves out the parts that the scripts do not use. | [`tests/strip.tcl`](../../tests/strip.tcl), and the table `onefile-size` of [`tools/bench/why-numbers.tcl`](../../tools/bench/why-numbers.tcl) in [The numbers](#the-numbers) |
| `ztcl build --aot` puts compiled code in the program, and the output is the output of a program with no compiled code. | [`tools/jit/aot-build.tcl`](../../tools/jit/aot-build.tcl) |
| The program starts in milliseconds. | The table `edge-start` of [`tools/bench/why-numbers.tcl`](../../tools/bench/why-numbers.tcl), in [The numbers](#the-numbers) |

## Example

`count.tcl` is the whole tool. It counts the words of its input text:

<!-- run -->
```tcl
proc count {text} {
    set seen {}
    foreach word [regexp -all -inline {\w+} [string tolower $text]] {dict incr seen $word}
    return [lsort -stride 2 -index 1 -integer -decreasing $seen]
}

foreach {word n} [count "One file, one tool, and one step: copy the file."] {
    if {$n > 1} {puts "$word $n"}
}
```

```text
one 3
file 2
```

These commands make the program for this computer and for Windows:

```sh
ztcl build -o count count.tcl
ztcl build --target x86_64-windows -o count.exe count.tcl
```

## The numbers

The size of a program that prints `hi`, from each tool that was on the `PATH`:

[//]: # (numbers onefile-size)

| Tool | Version | Bytes |
|---|---|---:|
| `ztcl build --strip` | ztcl 1.0.0-beta.26 | 6,573,660 |
| `ztcl build` | ztcl 1.0.0-beta.26 | 19,392,764 |
| `go build -ldflags "-s -w"` | Go 1.26.3 | 1,585,314 |
| `bun build --compile` | Bun 1.3.13 | 101,824,832 |

Programs for Linux on x86_64, 2026-12-22.

[//]: # (end numbers)

The time and the memory of a run that prints `hi`:

[//]: # (numbers edge-start)

| Program | First byte, ms | Exit, ms | Peak memory, MiB |
|---|---:|---:|---:|
| A program of `ztcl build`, 1.0.0-beta.26 | 4.0 | 7.0 | 5.2 |
| `ztcl hi.tcl`, 1.0.0-beta.26 | 3.7 | 4.5 | 5.6 |
| Lua 5.5.1 | 3.0 | 4.5 | 2.4 |
| LuaJIT 2.1.1795877850 | 2.9 | 6.1 | 2.8 |
| Python 3.14.10 | 34.6 | 42.0 | 9.6 |
| Node.js 26.13.0 | 71.9 | 83.4 | 46.6 |
| Bun 1.3.13 | 62.3 | 68.2 | 32.3 |
| Wasmtime 51.0.0, a module of 1 function | 15.9 | 20.0 | 16.3 |

Intel Core i7-6700K @ 4.00GHz, Linux 7.3.6, 2026-12-22. Load average at the start: 18.28. Each number is the median of 20 runs.

[//]: # (end numbers)

`tools/bench/why-numbers.tcl` makes both tables. The time to the first byte is the time from the start of the process to its first byte of output. The peak memory is the peak resident memory of the process. The computer did other work during the runs, as the load average shows, so compare the rows with each other.

## The limits of this claim

- `--strip` needs the source of ztcl and Zig on the build host.
- A script with a computed command name keeps more parts in a stripped program ([Dynamic sites](../strip.md#dynamic-sites)).
- A program for another platform needs the runtime of that platform. `ztcl build` asks before it downloads one.
- `--aot` needs a runtime of a build with `-Daot-region` for the system and the CPU of the build host.
- A macOS program has an ad hoc signature. A notarized program needs a Developer ID and the tools of Apple. A Windows program has no signature.

## Next

- [Build a program](../build.md)
- [Strip a program](../strip.md)
- [Targets](../targets.md)
- [Scripts and personal tools](../usecases/personal-tools.md)
