# Why ztcl

Each page of this section gives one reason to choose ztcl, the proof of each claim, and the limits of the claim.

| Why | In one line |
|---|---|
| [Run code that you do not trust](untrusted-code.md) | A script reaches no file, network, or program until the host turns it on, and it stops at its limits. |
| [Embed a script language](embed.md) | A program in Zig, C, or JavaScript gets a script language that reaches only what the program gives it. |
| [Run the Tcl that you have](old-tcl.md) | Most scripts of Tcl 8.6 and 9.1 run with no change, and `tclsh` can be a link to `ztcl`. |
| [Ship one file](one-file.md) | `ztcl build` writes one program file with the scripts and the data in it, for 6 targets. |
| [Scripts in the browser](browser.md) | The interpreter of the native program runs in a web page as WebAssembly. |
| [Tools for agents](agents.md) | A coding agent gets tools with short output, a debugger over MCP, and a sandbox for its code. |
| [GUIs on each platform](guis.md) | ztcl has no GUI. ztk is Tk on ztcl. |

The [use cases](../usecases/README.md) show a longer program for most of these reasons.

## When not to choose ztcl

| You need | The state of ztcl |
|---|---|
| C extensions of Tcl in a sandbox | `load` of C packages is a build option, `-Dcext`. The code of a package runs outside the sandbox ([Limits and capabilities](../limits.md#capabilities)). |
| Tk itself | Tk is out of scope. [ztk](https://beetlebug.org/ztk/) is a Tk on ztcl. |
| Each test of the Tcl test suite to pass | On 2026-12-16, 41,052 of the 41,328 tests of the 8.6.16 suite that apply to ztcl passed, and 47,737 of the 48,314 tests of the 9.1.0 suite. [Compatibility](../compatibility.md) lists the open tests. |
| The fastest code for the CPU | On 2026-11-29, recursive `fib 30` ran in 89 ms in ztcl and in 5.5 ms in Go. The task `weblog`, which matches 200,000 lines with a regular expression, ran in 994 ms in ztcl, in 231 ms in Python 3.14, and in 20 ms in Zig. The rows are in [`bench/compare/results.tsv`](../../bench/compare/results.tsv). |
| A stable API | ztcl is in beta, and the API can change ([Security model](../../SECURITY.md)). |
| A sandbox for the programs that `exec` starts | `exec` is not sandboxed. A program that it starts has the full power of the user ([The rules of `exec`](../../SECURITY.md#the-rules-of-exec)). |
| A large set of ready packages | ztcl has the modules of the [module list](../modules/README.md). |
