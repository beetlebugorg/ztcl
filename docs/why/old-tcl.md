# Why ztcl: run the Tcl that you have

Most scripts of Tcl 8.6 and Tcl 9.1 run in ztcl with no change, so a team can change the interpreter and keep its code.

## Who has this problem

Your team has Tcl scripts that work: a build, a test bench, or a tool of many years. You want a faster interpreter, a sandbox, or one program file, and you do not want to write the code again. Or you have a C program that links libtcl8.6.

## What people use today

- tclsh 8.6 and tclsh 9.0 from tcl-lang.org, with their C extensions.

## What ztcl gives

| Claim | Proof |
|---|---|
| On 2026-12-16, at commit `0ef9be42`, 99.3 % of the tests of the Tcl 8.6.16 suite that apply to ztcl passed: 41,052 of 41,328. For the Tcl 9.1.0 suite it was 98.8 %: 47,737 of 48,314. | [Compatibility](../compatibility.md): `41,052` and `47,737`, with the open tests of each file |
| A link with the name `tclsh`, `tclsh9.1`, or `tclsh8.6` runs a script with the release and the capabilities of tclsh. | [`tools/dev/checks/core-cli.tcl`](../../tools/dev/checks/core-cli.tcl): `check tclsh-names` |
| `ztcl --tcl 8.6` follows Tcl 8.6. The default is Tcl 9.1. | The example below, and [Tcl 9.1 and Tcl 8.6](../tcl91.md) |
| A C program that links libtcl8.6 can run on libztcl. | [`tools/libztcl/tclsh.tcl`](../../tools/libztcl/tclsh.tcl) runs the same scripts on libtcl8.6 and on libztcl, and compares the output. |
| On an Intel Core i7-6700K, ztcl 1.0.0-beta.22 ran 13 of the 14 programs of Are We Fast Yet in less time than tclsh 8.6.16. | [Performance](../performance.md#are-we-fast-yet) has the time of each program. |

[ztk](https://beetlebug.org/ztk/) runs Tk programs on ztcl. Its docs tell which programs run.

## Example

An integer with a leading zero is octal in Tcl 8.6 and decimal in Tcl 9.1. With `--tcl 8.6`, an old script gets the result that it had:

<!-- run: --tcl 8.6 -->
```tcl
puts "Tcl [info tclversion]: 010 + 1 = [expr {010 + 1}]"
```

```text
Tcl 8.6: 010 + 1 = 9
```

<!-- run: --tcl 9.1 -->
```tcl
puts "Tcl [info tclversion]: 010 + 1 = [expr {010 + 1}]"
```

```text
Tcl 9.1: 010 + 1 = 11
```

## The limits of this claim

- Not each test passes. [Coming from tclsh](../language.md) lists the differences.
- C extensions load only in a build with `-Dcext`, and their code is not sandboxed.
- libztcl is experimental. A call of a function that it does not have stops the program ([What is different](../libztcl.md#what-is-different)).
- Tk is not part of ztcl.
- The name `ztcl` is a sandbox. A script that needs files or sockets needs `--allow`, or a name of tclsh. A name of tclsh is no sandbox.

## Next

- [Run as tclsh](../install.md#run-as-tclsh)
- [Coming from tclsh](../language.md)
- [Tcl 9.1 and Tcl 8.6](../tcl91.md)
- [The C library (libztcl)](../libztcl.md)
- [Performance](../performance.md)
