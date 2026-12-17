# TclOS drivers: one small interface for each kind of device

Status: design. The owner reviews this page before step 1.

TclOS is the ztcl and ztk image that runs with no operating system (`docs/dev/tclos-plan.md`). Each device of a board needs a driver: the screen, the GPU, the disk, the network, the touch panel, the sound. This page sets the shape of all of them. The goals:

- A new driver is one file that fills one small interface. It needs no change in the kernel or in ztk.
- The interface does not cost speed: the data moves in batches and in shared memory, not in a call for each item.
- The same driver runs on the host against a fake device, so each driver has tests with no board.
- A driver can be written in a typed subset of Tcl that compiles to machine code (the second half of this page).

## The drivers today

| File | Lines | Kind | Notes |
|---|---|---|---|
| `src/uk/pi/pl011.zig` | 191 | console | Queue for the Wi-Fi core, direct write for a panic |
| `src/uk/pi/fb.zig` | 140 | display | Framebuffer from the mailbox |
| `src/uk/pi/v3d.zig`, `qpu.zig` | 642 | GPU | Fills of one color only |
| `src/uk/pi/sdio.zig` | 332 | bus | SDIO for the Wi-Fi chip |
| `src/uk/pi/wifi.zig` | 760 | network | CYW43438, its own core |
| `src/uk/pi/net.zig` | 818 | stack | ARP, DHCP, UDP, and the push protocols |
| `src/uk/pi/pwm.zig` | 66 | sound | PWM pins |
| `src/uk/pi/watchdog.zig` | 102 | system | Reset of a hung board |

Each file has its own shape: global variables, a `send` pointer in `net.zig`, a `VTable` in the GPU device of ztk (`src/render/gpu/device.zig`). Each one reaches the registers, the timer, and the memory of the firmware by its own code. A new board or a new chip means new code in several of these places. The design below gives them one shape.

## The parts

```
 app (Tcl)       ztcl, ztk: file, socket, the renderer, the event loop
                 ---------------------------------------------------
 classes         Block   Fs   Net   Gpu   Display   Input   Audio   Console
                 ---------------------------------------------------
 drivers         sdhost  fat  wifi  v3d   fb        usbhid  pwm     pl011
                 ---------------------------------------------------
 services        Bus: registers, DMA memory, caches, time, waits, log, cores
```

1. **The services (`Bus`).** The kernel gives each driver one value with all that a driver may touch. A driver does not import the MMU, the heap, or the timer.
2. **The classes.** One Zig interface for each kind of device: a few functions and a few fields. Optional features are fields that can be null, as in the GPU `VTable` of ztk now.
3. **The drivers.** One file for each chip. It fills one class from the services.
4. **The board file.** A list of the drivers of the board, known at compile time. The kernel calls `probe` on each, in order, and gives each found device to its class.

## The services

```zig
pub const Bus = struct {
    // Registers: a read or a write of 32 bits at a physical address,
    // with the barrier of device memory.
    read32: fn (addr: usize) u32,
    write32: fn (addr: usize, v: u32) void,
    // Memory that a device reads and writes: the CPU address, the bus
    // address for the device, and no cache, or a cache the driver cleans.
    dma: fn (bytes: usize, align: usize) ?Dma,
    clean: fn (mem: []const u8) void,      // CPU writes go to RAM
    drop: fn (mem: []u8) void,             // RAM is read again
    // Time, and a wait for a condition with a limit. A wait that times
    // out gives false; no wait of a driver can hang the board.
    now_us: fn () i64,
    wait_until: fn (ctx: *anyopaque, done: fn (*anyopaque) bool, limit_us: u32) bool,
    // A line for the log and the status of the device.
    log: fn (text: []const u8) void,
};
```

On the board, `Bus` maps to MMIO and the mailbox. On the host, the fake `Bus` of a test records each register access and answers from a script of the device (`tests/drivers/`). That is how each driver gets tests with no board: the review found that the Wi-Fi and SDIO code has none now.

## The life of a driver

Each driver has the same four functions, whatever its class:

| Function | What it does |
|---|---|
| `probe(bus) ?Self` | Checks the id of the chip and turns it on. Null when the chip is absent or fails; the reason goes in `status`. |
| `poll(self) bool` | Does the pending work: takes received frames, finishes jobs. True when it did some work. |
| `status(self) []const u8` | One line for the stats and the probe. |
| `stop(self)` | Turns the chip off, for a hand-over to the next kernel. |

**Polling, not interrupts, first.** The board has four cores and the film uses three. A driver that needs a fast answer gets a core of its own and polls in a loop: Wi-Fi does this now on core 3, and it is the fastest path on this board. A driver with little work is polled by the loop of core 0. A driver states `.core = .own` or `.core = .shared`. Interrupts come later, as an option of the class, with no change to the drivers that poll.

## The classes

Each class is a struct with a pointer and a table of functions, as the GPU device of ztk is now. The tables are small on purpose.

**Block** (SD card, USB disk):
`info() {block_size, count}`, `read(lba, blocks: []u8) bool`, `write(lba, blocks: []const u8) bool`, `flush() bool`. A request is whole blocks. A driver with DMA reads straight into the buffer of the caller.

**Fs** (FAT32, a file system in memory, a file system over the network): the nine operations of the 9P protocol, which is a small and complete model of files:
`walk(dir, name) ?Node`, `open(node, mode)`, `read(node, offset, buf) usize`, `write(node, offset, data) usize`, `create(dir, name, kind) ?Node`, `remove(node)`, `stat(node) Stat`, `list(dir, index) ?Entry`, `close(node)`.
A `Node` is a number that the driver chooses. The `file` command and the channels of ztcl call this through `fsroot`, so a new file system needs no change above it. An Fs driver gets a Block device, or nothing for a file system in memory.

**Net** (Wi-Fi chip, Ethernet chip, USB network adapter): a link that moves whole Ethernet frames.
`mac: [6]u8`, `mtu: u16`, `link() bool`, `send(frame) bool`, and frames in through `poll`, into a ring of buffers that the stack gives.
Optional: `join(ssid, key)` and `scan()` for Wi-Fi. The stack of `net.zig` (ARP, DHCP, UDP) sits above it once, for all chips. The `send` pointer of `net.zig` is this interface now, in its smallest form.

**Gpu**: see the next section.

**Display** (the framebuffer of the firmware, HDMI, a SPI panel):
`mode() {width, height, stride, format}`, `buffer(i) []u8`, `show(i)` (flip at the next frame), `wait_frame()`. A panel with no flip has one buffer and `show` copies the changed areas.

**Input** (USB HID, a touch chip on I2C, buttons on GPIO): the driver writes events into a ring: `{time_us, kind, code, x, y, value}`. ztk reads the ring in its event loop. Nothing more.

**Audio** (PWM, I2S, HDMI): `start(rate, channels, ring) bool`, `position() u64`, `stop()`. The audio engine of ztcl fills the ring ahead of `position`.

**Console** (UART): `write(bytes)`, `read(buf) usize`. The panic path keeps its direct write, which needs no lock and no other core.

## The GPU class

The renderer of ztk already makes one list for each frame: the quads of `raster.Quad` (boxes, glyphs, images, meshes, gradients, shadows) and the pages of the glyph atlas and the images. The CPU renderer draws exactly this list. So that list is the language between ztk and any GPU, and the class is small:

```zig
pub const Gpu = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        name: []const u8,
        // The kinds of quad that the device draws with the same bytes as
        // the CPU renderer, as a bit set of `raster.Kind`.
        exact: u32,
        // Copies a page of the atlas or of the images, or a part of it,
        // into the memory of the device. The device keeps it between
        // frames, so each glyph and image goes up once.
        upload: fn (ptr: *anyopaque, page: u16, rect: [4]u16, pixels: []const u8) bool,
        // Starts the draw of the quads into the areas of the target, and
        // returns at once. Null for a quad kind outside `exact`: the
        // caller splits the frame first (below).
        submit: fn (ptr: *anyopaque, target: Image, quads: []const Quad, areas: []const [4]u16) ?Fence,
        // Waits for a job, with a limit. False when the job failed: the
        // CPU then draws those areas.
        wait: fn (ptr: *anyopaque, f: Fence, limit_us: u32) bool,
    };
};
```

Four entries: a name, a set of kinds, `upload`, `submit`, and `wait`. How the class gives speed:

- **The GPU and the CPU work at the same time.** `submit` returns at once. The cores draw the areas with quads that the device cannot draw, while the GPU draws the others. `wait` joins them before the copy to the screen.
- **The split is by area, not by frame.** The renderer already cuts each frame into tiles of the changed areas (`cpu.renderAreas`). An area whose quads are all in `exact` goes to the GPU, and the other areas go to the cores. A frame never waits for the slowest kind of quad.
- **Each glyph and image goes up once.** The atlas pages stay in the memory of the device; a frame sends only the quads, a few hundred bytes for each.
- **Exact pixels.** A device states a kind in `exact` only when a test shows the same bytes as the CPU renderer on the random scenes of the raster comparison. So the frames stay the same on each board, and the tests of ztk stay valid. The V3D starts with boxes of one color (today) and adds the kinds one at a time: glyphs, images, meshes.

A new GPU driver fills these four functions. The first version can state no kind in `exact`: it then draws nothing, and the board works as before.

## A driver language: Tcl that compiles to machine code

Most of the code of a driver is control: set a field of a register, wait for a bit, build a command packet in memory, check a status. That code is small and full of numbers, and Tcl reads well for it. The hot loops that move pixels and samples stay in Zig, or on the GPU.

ztcl has the parts for this already:

- The plan for a typed subset of Tcl, compiled ahead of time (`docs/dev/avr-aot.md`): the subset check, the type inference, and a small typed IR.
- The encoders of AArch64 and x86-64 machine code of the JIT (`src/jit/a64.zig`, `src/jit/x64.zig`), and the AOT target (`src/jit/aot.zig`).

The driver language is that subset, with four additions for devices:

```tcl
driver v3d gpu

# The registers of the chip, from its reference guide: an offset, and
# fields with their bits.
registers 0x3fc00000 {
    IDENT0  0x0000
    CT0CS   0x0100 {RUN 5 RESET 15}
    CT0EA   0x0108
    CT0CA   0x0110
    BFC     0x0134 {COUNT 0:7}
}

# A command packet of a control list: its code, then its fields.
packet tile_coords 120 {column u8  row u8}
packet branch_sub  17  {address u32}

proc probe {} {
    if {([read IDENT0] & 0xffffff) != 0x443356} { return [fail "no V3D"] }
    write CT0CS RESET 1
    return ok
}

proc run_binner {list end} {
    write CT0CA $list
    write CT0EA $end
    # A wait with a limit; it gives false at the limit.
    if {![wait-until {[read BFC COUNT] > 0} 100000]} { return [fail "binner timeout"] }
    write BFC COUNT 1
    return ok
}
```

- **`registers`** declares the registers and their fields. `read REG`, `read REG FIELD`, `write REG value`, and `write REG FIELD value` compile to one load or store with the mask and the shift, and the barrier of device memory.
- **`packet`** declares a record of a control list, a command, or a frame. `emit buf tile_coords $c $r` compiles to the stores of its bytes.
- **`wait-until expr limit_us`** compiles to a loop with the timer. There is no wait with no limit.
- **`driver NAME CLASS`** binds the procs to the entries of the class: `probe`, `poll`, `submit`, and the others. The compiled code has the C calling convention of the class table, so the kernel calls a Tcl driver and a Zig driver the same way.

The rest is the AVR subset: integers of 8, 16, 32, and 64 bits, `proc`, `set`, `if`, `while`, `for`, `expr`, fixed arrays. It has no strings other than constants, no `eval`, and no allocation other than `dma` from the `Bus`.

**One source, two runs.** On the host, the full interpreter of ztcl runs the same file: `read` and `write` go to the fake `Bus` of the tests. So a driver in this language gets its tests from the start, and a bug can be found with the debugger of ztcl (`ztcl debug`) before the board sees the code. On the board, the AOT compiler writes the machine code into the image, and no interpreter runs in the driver.

**Speed.** A register access in the language compiles to the same instructions as in Zig: a load or a store, and a barrier. A packet compiles to stores of constants and of variables. The driver language is for the control path; the data path stays in Zig and on the GPU, so the speed of a frame does not depend on it.

## A shader language: the same Tcl for the GPU

The owner's goal: each shader of the GPU is written in the same typed Tcl subset, and nothing is written as hand-encoded words. Today the V3D has one shader of 4 hand-encoded instructions (`qpu.shaders.fill`) and the test shaders of the blend (`qpu.blendTest`). They become the first programs of the language, and the encoder of `qpu.zig` becomes its back end.

A shader is a proc that runs for each pixel. A value is a vector of 16 lanes, one for each pixel of a batch of the QPU, but the source reads as code for one pixel:

```tcl
shader fragment glyph {
    uniform u32 page        ;# the bus address of the atlas page
    uniform u32 stride      ;# the bytes of a row of the page
    uniform i32 dx dy       ;# the page position minus the screen position
    uniform u32 table       ;# 256 floats: the alpha of each coverage
    uniform f32 r255 g255 b255
} {
    set cov [load u8 [expr {$page + ([pixel y] + $dy) * $stride + [pixel x] + $dx}]]
    if {$cov == 0} { discard }
    set a [load f32 [expr {$table + $cov * 4}]]
    set dst [tile color]
    set ia [expr {1.0 - $a}]
    tile write [rgba \
        [round [expr {$r255 * $a + [byte $dst 0] * $ia}]] \
        [round [expr {$g255 * $a + [byte $dst 1] * $ia}]] \
        [round [expr {$b255 * $a + [byte $dst 2] * $ia}]] \
        [byte $dst 3]]
}
```

- **Types:** `i32`, `u32`, `f32`, and `u8x4` (a packed color). Each operation of `expr` maps to one operation of the QPU, with no reorder of float operations, because the bytes must equal the CPU raster.
- **The GPU commands:** `pixel x|y`, `uniform`, `load TYPE ADDR` (a general load of the texture unit), `tile color` and `tile write` (the tile buffer, with the waits of the scoreboard), `discard`, `byte`, `rgba`, and `round`. `round` compiles to the form that the board test shows to be equal to `@round` of the CPU.
- **Control:** `if` on a vector compiles to conditions for each lane, not to a branch. A loop needs a uniform count.
- **The compiler:** the front end of the driver language (parse, subset check, types), then a back end for the QPU. The back end allocates the accumulators r0 to r3 and the two register files with their read latency, puts an add and a multiply in one instruction when it can, and uses the small immediates.
- **One source, two runs.** On the host, an emulator of the QPU runs the compiled code with the float rules that the board test measured. A unit test then compares each shader with the CPU raster on the random scenes of the raster comparison, with no board. On the board, the compiler runs at the start, or the build puts the code into the image.

The order: the board test of the float math (in progress), then the compiler and the emulator with `fill` and the test shaders of the blend in the language, then the glyph shader, then the split of a frame by tile between the GPU and the cores.

## Steps

Each step lands on its own with its tests.

1. **`Bus` and the fake `Bus`.** The services as one struct; a fake `Bus` for tests that records the accesses and answers from a list. Move `watchdog.zig` and `pwm.zig` to it (the two smallest drivers), with tests on the fake `Bus`.
2. **The classes in Zig.** Console, Display, Net, and Gpu, with the current drivers moved to them: `pl011`, `fb`, `wifi`, and `v3d`. The board file lists them. No change of behavior: the film runs at the same speed, and the Pi suite of `cycle` passes.
3. **The GPU split by area.** `submit` and `wait` in place of the fill of today; areas with only boxes of one color go to the V3D while the cores draw the rest. The board recording shows the change in frames a second.
4. **Block and Fs.** The SD host of the board and FAT32, through the classes, as step 5 of the TclOS plan.
5. **The driver language, part 1.** `registers`, `read`, `write`, and `wait-until` in the interpreter, on the fake `Bus`. `watchdog` as a Tcl driver, with the same tests as its Zig form.
6. **The driver language, part 2.** The AOT back end for AArch64, from the AVR front end and the encoder of the JIT. `watchdog` in the image as machine code; a test compares its register trace with the Zig driver.
7. **A real driver in the language.** The SDIO bus or the V3D control lists (`packet`), with the speed of its Zig form or better.

## Decisions for the owner

- **Polling first, interrupts later.** Recommended: polling on a core of the driver's own, as Wi-Fi does now. It is the simplest form to write a driver for, and the fastest on this board.
- **The GPU draws exact pixels only.** Recommended: yes. A kind that the device cannot draw with the same bytes stays on the CPU. The other choice, a tolerance, makes the tests of ztk depend on the board.
- **The order.** Recommended: steps 1 to 3 first, because they help the speed of the film now. The driver language (steps 5 to 7) after the Pi work lands.
