# The shader compiler of the Raspberry Pi GPU

The QPU is the processor in the GPU of the older Raspberry Pi boards (VideoCore IV) that computes the color of each pixel. This folder compiles a small Tcl script, a shader, to QPU instructions. The Tcl OS in `src/uk/` uses it to draw on boards such as the Pi Zero 2 W.

A shader runs once for each pixel, and the hardware does 16 pixels at a time. The same source can also become a Zig function for the CPU, with the same bits in the result.

## How it works

The smallest shader is `shaders/fill.tcl`. It fills a box with one color:

```tcl
qpu write [qpu uniform]
```

A uniform is a number that the driver gives to the shader for one drawing. The path of this script:

1. `src/uk/pi/v3d.zig` calls `compile` in `gen.zig` with the text.
2. The front end in `src/subset/front.zig` parses the script and checks it. It gives a typed tree, or an error with the line. The AVR compiler uses the same front end.
3. `lowerProg` turns the tree into a list of operations on values.
4. `emit` gives each value a register, and writes one 64-bit instruction for each operation with the functions of `enc.zig`.
5. The driver copies the words into the memory of the GPU.

`compileZig` stops after step 3 and writes Zig text. That text calls the 16-lane functions of `lanes.zig`.

## Where to look

| To change | Open |
|---|---|
| The commands and functions that a shader can use | `gen.zig`: `Cmd`, `builtin`, and `func` |
| The code for a tile buffer with 4 samples for each pixel | `gen.zig`: `compileFor` and `meanOfSamples` |
| How `if` and loops work | `gen.zig`: `ifStmt` and `loopStmt` |
| The bits of an instruction | `enc.zig` |
| The CPU form of an operation | `lanes.zig` |
| The rules of the hardware that the tests check | `sim.zig` |
| Tcl syntax that all compiled subsets share | `../subset/front.zig` |

## What to watch out for

- A new operation goes in four places: the encoder, the compiler, the simulator, and `lanes.zig`. The CPU form and the QPU form must give the same bits.
- An `if` has no branch. Both arms run on all 16 pixels, and a condition selects which writes count.
- An integer has 32 bits and wraps. `*` of two integers uses only the low 24 bits of each. There is no `/`, `%`, or `sqrt`.
- The hardware has rules for the order of instructions, such as no read of a register right after its write. `sim.zig` stops with an error when the code breaks one.
- `lanes.zig` is copied as text into each generated Zig file, so it can import only `std`.

## How to test it

```sh
zig build test
```

The tests in `gen.zig` compile the shaders of `shaders/`, run them in the simulator, and compare the pixels with the CPU. `v3d.blendTest` in `src/uk/pi/v3d.zig` checks the float rules on a real board.

## Read more

- [The Tcl OS](../uk/README.md)
- [Drivers of the Tcl OS](../../docs/dev/tclos-drivers.md), with the section on the shader language
