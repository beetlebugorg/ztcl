# Why ztcl

Each page of this section gives one reason to choose ztcl, the proof of each claim, and the limits of the claim.

| Why | In one line |
|---|---|
| [Run code that you do not trust](untrusted-code.md) | A script starts with no access to the host, and it stops at its limits. |
| [Run the Tcl that you have](old-tcl.md) | Most Tcl 8.6 scripts run unchanged, and most programs that we measured run faster. |
| [Scripts in the browser](browser.md) | One WebAssembly file runs Tcl in a web page, with the same limits as on a server. |
| [Tools for agents](agents.md) | A coding agent gets search, edit, and debug tools with short output. |
| [Programs with windows](guis.md) | ztk is Tk on ztcl. |

The [use cases](../usecases/README.md) show whole programs.

## When not to choose ztcl

- **You need C extensions in a sandbox.** A build with `-Dcext=true` loads C packages of Tcl, and no limit applies to their code. See [Security](../../SECURITY.md).
- **You need Tk itself.** ztcl has no windows. [ztk](https://beetlebug.org/ztk/) is Tk on ztcl.
- **You need each test of the Tcl suite to pass.** ztcl passes 99.3 % of the tests of Tcl 8.6.16 that apply to it. [Compatibility](../compatibility.md) has the open tests.
- **You need the fastest code for numbers or text.** Go and Zig run most tasks of the [comparison benchmarks](../../bench/compare/results.tsv) in less time than ztcl. Python is faster on five of them: `base64`, `csv`, `weblog`, `wordfreq`, and `nbody`.
- **You need an API that does not change.** ztcl is in beta, and a release can change the API of Zig and C.
- **You need a sandbox for programs that a script starts.** The capability `exec` starts a program with the full power of the user. See [Limits and capabilities](../limits.md).
- **You need a large set of ready packages.** The [modules](../modules/README.md) are the packages that come with ztcl. Much of tcllib runs too.
