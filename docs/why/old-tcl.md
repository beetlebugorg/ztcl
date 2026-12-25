# Why ztcl: run the Tcl that you have

Most scripts for Tcl 8.6 run on ztcl unchanged, and most programs that we measured run faster.

## Who has this problem

Your team has Tcl 8.6 scripts, a `tclsh` in its build, or a C program that links `libtcl8.6`. The code works, and nobody wants to write it again. You want a faster interpreter, a program in one file, or limits for each script.

## What people use today

The `tclsh` 8.6, 9.0, and 9.1 of [tcl-lang.org](https://www.tcl-lang.org/), with their C extensions.

## What ztcl gives

| Claim | Proof |
|---|---|
| ztcl passes 41,052 of the 41,328 tests of the Tcl 8.6.16 suite that apply to it. | [Compatibility](../compatibility.md), with the date and the commit of the run |
| `ztcl --tcl 8.6` follows Tcl 8.6. The default is Tcl 9.1. | [Tcl 9.1 and Tcl 8.6](../tcl91.md), and the example below |
| A link with the name `tclsh`, `tclsh9.1`, or `tclsh8.6` runs a script with the release and the capabilities of that `tclsh`. | The check `tclsh-names` in [`core-cli.tcl`](../../tools/dev/checks/core-cli.tcl) |
| A C program for `libtcl8.6` runs on libztcl. | The programs in [`tests/libztcl`](../../tests/libztcl) |
| ztcl runs 13 of the 14 programs of Are We Fast Yet in less time than tclsh 8.6.16. | [Performance](../performance.md), with the machine and the date |

## Example

In Tcl 8.6 a number with a leading zero is octal. This script needs `--tcl 8.6`:

<!-- run: --tcl 8.6 -->
```tcl
puts [info tclversion]
puts [expr {010 + 1}]
```

```text
8.6
9
```

With Tcl 9.1, the same sum is 11:

<!-- run -->
```tcl
puts [info tclversion]
puts [expr {010 + 1}]
```

```text
9.1
11
```

## The limits of this claim

- 276 tests that apply do not pass yet. [Compatibility](../compatibility.md) lists them by area, and [Coming from tclsh](../language.md) lists the differences.
- The program with the name `ztcl` is a sandbox. A script that opens a socket or starts a program needs `--allow`, or a link with the name `tclsh`.
- C extensions load only in a build with `-Dcext=true`, and no limit applies to them.
- libztcl does not have each function of the C API yet. [The C library](../libztcl.md) lists what is missing.
- Tk is not a part of ztcl. [ztk](https://beetlebug.org/ztk/) is Tk on ztcl.

## Next

- [Coming from tclsh](../language.md)
- [Tcl 9.1 and Tcl 8.6](../tcl91.md)
- [The C library (libztcl)](../libztcl.md)
- [Performance](../performance.md)
