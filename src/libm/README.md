# Math functions of doubles

This folder has `sin`, `exp`, `log`, `pow`, and the other math functions of `expr`. A system math library can round the last digit in its own way, so the same script could print different numbers on macOS and in a browser. With these functions, each host and WebAssembly give the same bits.

## How it works

Take `expr {sin(100.0)}`:

1. `src/expr.zig` calls `libm.sin`, which is `sin_f64` in `libm.zig`.
2. 100 is far from zero, so `rem_pio2.zig` subtracts multiples of pi/2. It gives the small remainder as two doubles, and the quadrant. A very large argument uses `rem_pio2_large.zig`, which has the bits of 2/pi in a table.
3. The quadrant selects the sine or the cosine polynomial of `trig.zig`, which gives the result.

`src/math9.zig` (the math functions of Tcl 9) and `src/point.zig` (point procs) call the same functions.

## Where to look

| To change | Open |
|---|---|
| Which functions other files can use | The list of `pub const` names at the top of `libm.zig` |
| `exp`, `log`, `log10`, `pow`, `cosh`, `sinh` | `libm.zig` |
| `sin`, `cos`, `tan` | `libm.zig` for the cases, `trig.zig` for the polynomials |
| `gamma` | `gamma.zig` |
| Which Tcl function calls which of these | `../expr.zig` and `../math9.zig` |

## What to watch out for

- Do not call `@sin`, `@exp`, `@log`, or `@cos` of Zig in code that must agree between hosts. In a program that links libc, they call the libm of the host.
- The fast path and the slow path of a point proc must be equal, bit for bit. Both use this folder for that reason.
- A multiply-add (`@mulAdd`) rounds one time. A plain multiply and add rounds two times, so that change gives other last bits.
- Most of the code is a port of musl through the Zig standard library, under the MIT license. Keep the headers and the texts of `NOTICE`. `gamma.zig` is our own code, with the BSD license.

## How to test it

```sh
zig build test
```

The tests at the end of `libm.zig` and `gamma.zig` run 20,000 inputs through each function and compare a hash of the results with a fixed hash. A failure means that some bits changed. Find the reason before you change the expected hash.

## Read more

- [The credits of the ported code](../../docs/references/tcl.md)
- [Point procs](../../docs/dev/wasm-compile.md)
