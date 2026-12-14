# The command reference: ztcl::tensor. The format is in
# docs/dev/reference-format.md.

command ztcl::tensor {
    area ztcl
    since 1.0.0-beta.4
    setup {package require ztcl::tensor}
    synopsis {ztcl::tensor SUBCOMMAND ?ARG ...?}
    summary {Makes and computes typed tensors of f32, f64, or i32 with bit-exact kernels.}
    description {
        A tensor is a kind of value of ztcl: a typed buffer of numbers with a shape of at most 8 dimensions, in row-major order. Each command gets the buffer of a tensor argument with no conversion and gives a new tensor. No command changes a tensor that it gets.

        The string form is the list `tensor DTYPE SHAPE VALUES`, with each element as the shortest decimal text that reads back to the same bits. A NaN that a command computes is the plain NaN, so its bits do not depend on the CPU. A string in that form is a tensor for each command.

        Load the module with `package require ztcl::tensor`. It needs no capability. Each subcommand is also the command `ztcl::tensor::NAME`, such as `ztcl::tensor::add`.
    }
    returns {The result of the subcommand.}
    cost {A cost for each element operation by its kind (a copy, an add, a division, a math function, a multiply-add of a matmul), set so that one compute unit takes about the time of one unit of plain Tcl. docs/modules/tensor.md has the table.}
    page modules/tensor/
    names {ztcl::tensor::of ztcl::tensor::full ztcl::tensor::zeros ztcl::tensor::ones ztcl::tensor::scalar ztcl::tensor::arange ztcl::tensor::rand ztcl::tensor::randn ztcl::tensor::perm ztcl::tensor::frombytes ztcl::tensor::dequant ztcl::tensor::raw ztcl::tensor::bytes ztcl::tensor::shape ztcl::tensor::dtype ztcl::tensor::rank ztcl::tensor::size ztcl::tensor::item ztcl::tensor::flat ztcl::tensor::tolist ztcl::tensor::equal ztcl::tensor::check ztcl::tensor::reshape ztcl::tensor::slice ztcl::tensor::rows ztcl::tensor::gather ztcl::tensor::concat ztcl::tensor::cast ztcl::tensor::transpose ztcl::tensor::rowbytes ztcl::tensor::fromrows ztcl::tensor::read ztcl::tensor::reserve ztcl::tensor::matmul ztcl::tensor::linear ztcl::tensor::tmatmul ztcl::tensor::ungather ztcl::tensor::scatter ztcl::tensor::window ztcl::tensor::unwindow ztcl::tensor::tape ztcl::tensor::graph ztcl::tensor::adam ztcl::tensor::sgd ztcl::tensor::optimizer ztcl::tensor::update ztcl::tensor::clip ztcl::tensor::init ztcl::tensor::attention ztcl::tensor::causal ztcl::tensor::causalgrad ztcl::tensor::rmsnorm ztcl::tensor::layernorm ztcl::tensor::l2norm ztcl::tensor::rope ztcl::tensor::argsort ztcl::tensor::topk ztcl::tensor::cumsum ztcl::tensor::where ztcl::tensor::above ztcl::tensor::softmax ztcl::tensor::logsoftmax ztcl::tensor::gelu ztcl::tensor::gelugrad ztcl::tensor::pick ztcl::tensor::unpick ztcl::tensor::onehot ztcl::tensor::sumto ztcl::tensor::expand ztcl::tensor::axpby ztcl::tensor::map ztcl::tensor::kernel ztcl::tensor::add ztcl::tensor::sub ztcl::tensor::mul ztcl::tensor::div ztcl::tensor::pow ztcl::tensor::maximum ztcl::tensor::minimum ztcl::tensor::gt ztcl::tensor::lt ztcl::tensor::ge ztcl::tensor::le ztcl::tensor::eq ztcl::tensor::neg ztcl::tensor::abs ztcl::tensor::exp ztcl::tensor::log ztcl::tensor::sqrt ztcl::tensor::tanh ztcl::tensor::sigmoid ztcl::tensor::relu ztcl::tensor::step ztcl::tensor::square ztcl::tensor::sign ztcl::tensor::sin ztcl::tensor::cos ztcl::tensor::recip ztcl::tensor::sum ztcl::tensor::mean ztcl::tensor::max ztcl::tensor::min ztcl::tensor::argmax ztcl::tensor::prod ztcl::tensor::to ztcl::tensor::device ztcl::tensor::gpu}
    example {ztcl::tensor of {{1 2} {3 4}}} {tensor f32 {2 2} {1.0 2.0 3.0 4.0}}
    example {ztcl::tensor add [ztcl::tensor of {1 2}] 0.5} {tensor f32 2 {1.5 2.5}}
    error {ztcl::tensor bogus} {unknown or ambiguous subcommand "bogus": must be above, abs, adam, add, arange, argmax, argsort, attention, axpby, bytes, cast, causal, causalgrad, check, clip, concat, cos, cumsum, dequant, device, div, dtype, eq, equal, exp, expand, flat, frombytes, fromrows, full, gather, ge, gelu, gelugrad, graph, gt, init, item, kernel, l2norm, layernorm, le, linear, log, logsoftmax, lt, map, matmul, max, maximum, mean, min, minimum, mul, neg, of, onehot, ones, optimizer, perm, pick, pow, prod, rand, randn, rank, raw, read, recip, relu, reserve, reshape, rmsnorm, rope, rowbytes, rows, scalar, scatter, sgd, shape, sigmoid, sign, sin, size, slice, softmax, sqrt, square, step, sub, sum, sumto, tanh, tape, tmatmul, to, tolist, topk, transpose, ungather, unpick, unwindow, update, where, window, or zeros} {TCL LOOKUP SUBCOMMAND bogus}

    subcommand of {
        synopsis {ztcl::tensor of LIST ?-dtype DTYPE? ?-shape SHAPE?}
        summary {Makes a tensor of a list of numbers.}
        description {Makes a tensor of the numbers of LIST. With no `-shape`, the shape is the nesting of the list: the length of the list, then the length of its first element, down to a number. With `-shape`, a flat list or a nested list with that count of numbers is read in row-major order. The default dtype is `f32`. A float rounds once to the dtype, and an `i32` element must be an integer in its range.}
        returns {A tensor.}
        example {ztcl::tensor of {{1 2} {3 4}}} {tensor f32 {2 2} {1.0 2.0 3.0 4.0}}
        example {ztcl::tensor of {1 2 3 4} -shape {2 2} -dtype i32} {tensor i32 {2 2} {1 2 3 4}}
        example {ztcl::tensor of 2.5} {tensor f32 {} 2.5}
        error {ztcl::tensor of {1 2 3} -shape {2 2}} {tensor of: the shape {2 2} needs 4 values, and the list has 3} {ZTCL TENSOR}
        error {ztcl::tensor of {1 x}} {tensor: expected a number but got "x"} {ZTCL TENSOR}

        option -dtype {
            value DTYPE
            type {f32, f64, or i32}
            default {f32}
            summary {Sets the type of the elements.}
            description {A float rounds once to the dtype, and an `i32` element must be an integer in its range.}
            example {ztcl::tensor of {1 2 3} -dtype i32} {tensor i32 3 {1 2 3}}
            error {ztcl::tensor of {1 2.5} -dtype i32} {tensor: expected an integer but got "2.5"} {ZTCL TENSOR}
        }
        option -shape {
            value SHAPE
            type {list of integers}
            summary {Sets the shape of the tensor.}
            description {A flat list or a nested list with that count of numbers is read in row-major order. With no `-shape`, the shape is the nesting of the list.}
            example {ztcl::tensor of {1 2 3 4} -shape {2 2}} {tensor f32 {2 2} {1.0 2.0 3.0 4.0}}
            error {ztcl::tensor of {1 2} -shape x} {tensor: bad shape "x"} {ZTCL TENSOR}
        }
    }

    subcommand full {
        synopsis {ztcl::tensor full SHAPE VALUE ?DTYPE?}
        summary {Makes a tensor with one value in each element.}
        description {Makes a tensor of SHAPE with VALUE in each element. The default dtype is `f32`. For `i32`, VALUE goes toward zero to an integer, and a value out of the range of i32 becomes its nearest end.}
        returns {A tensor.}
        example {ztcl::tensor full {2 2} 7} {tensor f32 {2 2} {7.0 7.0 7.0 7.0}}
        example {ztcl::tensor full 3 2.9 i32} {tensor i32 3 {2 2 2}}
        error {ztcl::tensor full {2 2} x} {tensor: expected a number but got "x"} {ZTCL TENSOR}
    }

    subcommand zeros {
        synopsis {ztcl::tensor zeros SHAPE ?DTYPE?}
        summary {Makes a tensor of zeros.}
        description {Makes a tensor of SHAPE with 0 in each element. The default dtype is `f32`.}
        returns {A tensor.}
        example {ztcl::tensor zeros {2 3} i32} {tensor i32 {2 3} {0 0 0 0 0 0}}
        error {ztcl::tensor zeros {-1}} {tensor: bad shape "-1"} {ZTCL TENSOR}
    }

    subcommand ones {
        synopsis {ztcl::tensor ones SHAPE ?DTYPE?}
        summary {Makes a tensor of ones.}
        description {Makes a tensor of SHAPE with 1 in each element. The default dtype is `f32`.}
        returns {A tensor.}
        example {ztcl::tensor ones 3 f64} {tensor f64 3 {1.0 1.0 1.0}}
        error {ztcl::tensor ones {2 2} q8} {tensor: unknown dtype "q8": use f32, f64, or i32} {ZTCL TENSOR}
    }

    subcommand scalar {
        synopsis {ztcl::tensor scalar VALUE ?DTYPE?}
        summary {Makes a tensor of rank 0.}
        description {Makes a tensor with the shape `{}` and the one element VALUE. The default dtype is `f32`.}
        returns {A tensor.}
        example {ztcl::tensor scalar 0.1} {tensor f32 {} 0.1}
        example {ztcl::tensor scalar -3 i32} {tensor i32 {} -3}
        error {ztcl::tensor scalar 1.5 i32} {tensor: expected an integer but got "1.5"} {ZTCL TENSOR}
    }

    subcommand arange {
        synopsis {ztcl::tensor arange N ?DTYPE?}
        summary {Makes the tensor 0, 1, and up to N - 1.}
        description {Makes a tensor of rank 1 with the elements 0 to N - 1. The default dtype is `i32`.}
        returns {A tensor.}
        example {ztcl::tensor arange 4} {tensor i32 4 {0 1 2 3}}
        example {ztcl::tensor arange 3 f32} {tensor f32 3 {0.0 1.0 2.0}}
        error {ztcl::tensor arange -1} {tensor arange: the count -1 is out of range} {ZTCL TENSOR}
    }

    subcommand rand {
        synopsis {ztcl::tensor rand SHAPE ?-seed N? ?-dtype DTYPE? ?-lo A? ?-hi B?}
        summary {Makes a tensor of uniform random numbers from a seed.}
        description {Makes a tensor of SHAPE with numbers from A (default 0) to below B (default 1). The generator is splitmix64 with the seed N (default 0), so one seed gives the same bits in each run and each build. For `i32`, each number goes down to an integer. `-mean` is a second name of `-lo`, and `-std` of `-hi`.}
        returns {A tensor.}
        example {ztcl::tensor rand 3 -seed 1} {tensor f32 3 {0.5665616 0.7457818 0.97100276}}
        example {ztcl::tensor equal [ztcl::tensor rand {4 4} -seed 7] [ztcl::tensor rand {4 4} -seed 7]} {1}
        example {ztcl::tensor rand 5 -seed 2 -dtype i32 -lo 0 -hi 10} {tensor i32 5 {5 7 5 7 3}}
        error {ztcl::tensor rand 3 -bogus 1} {tensor rand: unknown option "-bogus"} {ZTCL TENSOR}
        option -seed {
            type {integer}
            summary {Sets the seed of the generator.}
        }
        option -dtype {
            type {f32, f64, or i32}
            summary {Sets the type of the elements.}
        }
        option -lo {
            type {number}
            summary {Sets the lowest number.}
        }
        option -hi {
            type {number}
            summary {Sets the number that the results stay below.}
        }
    }

    subcommand randn {
        synopsis {ztcl::tensor randn SHAPE ?-seed N? ?-dtype DTYPE? ?-mean M? ?-std S?}
        summary {Makes a tensor of normal random numbers from a seed.}
        description {Makes a tensor of SHAPE with normal numbers of the mean M (default 0) and the standard deviation S (default 1), from splitmix64 with the seed N (default 0) and the Box-Muller transform.}
        returns {A tensor.}
        example {ztcl::tensor randn 2 -seed 3 -dtype f64} {tensor f64 2 {-0.15078931135351334 -0.46701055898018695}}
        error {ztcl::tensor randn 3 -seed x} {expected integer but got "x"} {TCL VALUE NUMBER}
        option -seed {
            type {integer}
            summary {Sets the seed of the generator.}
        }
        option -dtype {
            type {f32, f64, or i32}
            summary {Sets the type of the elements.}
        }
        option -mean {
            type {number}
            summary {Sets the mean of the numbers.}
        }
        option -std {
            type {number}
            summary {Sets the standard deviation of the numbers.}
        }
    }

    subcommand perm {
        synopsis {ztcl::tensor perm N SEED}
        summary {Makes a random order of the numbers 0 to N - 1.}
        description {Makes an `i32` tensor of rank 1 with each number from 0 to N - 1 once, in a random order from SEED (a Fisher-Yates shuffle on splitmix64).}
        returns {An i32 tensor.}
        example {ztcl::tensor perm 5 1} {tensor i32 5 {1 0 3 4 2}}
        example {lsort -integer [ztcl::tensor flat [ztcl::tensor perm 5 1]]} {0 1 2 3 4}
        error {ztcl::tensor perm -1 0} {tensor perm: the count -1 is out of range} {ZTCL TENSOR}
    }

    subcommand frombytes {
        synopsis {ztcl::tensor frombytes BYTES SHAPE ?SCALE? ?DTYPE?}
        summary {Makes a tensor of unsigned bytes times a scale.}
        description {Makes a tensor of SHAPE where each element is one byte of BYTES, from 0 to 255, times SCALE (default 1.0). BYTES needs one byte for each element. The default dtype is `f32`. The MNIST files of the IDX format have this form.}
        returns {A tensor.}
        example {ztcl::tensor frombytes [binary format c3 {0 -1 2}] 3 0.5} {tensor f32 3 {0.0 127.5 1.0}}
        error {ztcl::tensor frombytes abc 4} {tensor frombytes: the shape {4} needs 4 bytes} {ZTCL TENSOR}
    }

    subcommand dequant {
        synopsis {ztcl::tensor dequant BYTES SHAPE SCALES ?DTYPE?}
        summary {Makes a tensor of signed bytes, each row times its scale.}
        description {Makes a tensor of SHAPE where each element is one byte of BYTES as a signed number, from -128 to 127, times the scale of its row. A row is the last axis of SHAPE. SCALES is an f32 or f64 tensor with one element for each row. The product is computed in f64 and rounds once to DTYPE, `f32` (the default) or `f64`. It is the form of a weight matrix with int8 quantization, with a quarter of the bytes of f32.}
        returns {A tensor.}
        example {ztcl::tensor dequant [binary format c4 {1 -2 127 -128}] {2 2} [ztcl::tensor of {0.5 0.25}]} {tensor f32 {2 2} {0.5 -1.0 31.75 -32.0}}
        error {ztcl::tensor dequant [binary format c4 {1 2 3 4}] {2 2} [ztcl::tensor of {1}]} {tensor dequant: the shape {2 2} has 2 rows, and the count of scales is 1} {ZTCL TENSOR}
    }

    subcommand raw {
        synopsis {ztcl::tensor raw DTYPE SHAPE BYTES}
        summary {Makes a tensor of the little-endian bytes of its elements.}
        description {Makes a tensor of SHAPE from BYTES: the elements of DTYPE in row-major order, little-endian. It is the form of a safetensors file. BYTES needs the exact count of bytes.}
        returns {A tensor.}
        example {ztcl::tensor raw i32 2 [binary format i2 {7 8}]} {tensor i32 2 {7 8}}
        error {ztcl::tensor raw f32 2 abc} {tensor raw: the shape {2} of f32 needs 8 bytes, and the value has 3} {ZTCL TENSOR}
    }

    subcommand read {
        synopsis {ztcl::tensor read CHANNEL DTYPE SHAPE}
        summary {Reads the little-endian bytes of a tensor from a channel.}
        description {
            Reads the bytes of a tensor of SHAPE and DTYPE from CHANNEL: the elements in row-major order, little-endian, the layout of `raw`. The bytes go from the channel into the tensor with no string between, so a large weight file needs one copy of its bytes in memory. A file reads straight into the tensor.

            CHANNEL needs `-translation binary`, as a file of `open PATH rb` has. The tensor comes from the heap before the read, so the memory limit counts it. When the channel ends before the count of SHAPE, the command gives an error, and the bytes that it read are gone from the channel.
        }
        returns {A tensor.}
        capability channels
        flags {--root . --allow channels,file}
        example {
            set f [open w.bin wb]; puts -nonewline $f [binary format f2i {1.5 -2} 7]; close $f
            set f [open w.bin rb]
            set t [list [ztcl::tensor read $f f32 2] [ztcl::tensor read $f i32 {}]]
            close $f
            set t
        } {{tensor f32 2 {1.5 -2.0}} {tensor i32 {} 7}}
        error {
            set f [open w.bin wb]; puts -nonewline $f abc; close $f
            set f [open w.bin rb]
            try {ztcl::tensor read $f f32 1} finally {close $f}
        } {tensor read: the shape {1} of f32 needs 4 bytes, and the channel gave 3} {ZTCL TENSOR}
    }

    subcommand bytes {
        synopsis {ztcl::tensor bytes TENSOR}
        summary {Gives the little-endian bytes of the elements.}
        description {Gives a byte string with the elements in row-major order, little-endian. `raw` reads it back.}
        returns {A byte string.}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; string length [ztcl::tensor bytes $a]} {24}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor equal [ztcl::tensor raw f32 {2 3} [ztcl::tensor bytes $a]] $a} {1}
        error {ztcl::tensor bytes {a b}} {not a tensor} {ZTCL TENSOR}
    }

    subcommand shape {
        synopsis {ztcl::tensor shape TENSOR}
        summary {Gives the shape of a tensor.}
        description {Gives the list of the sizes of the dimensions. A tensor of rank 0 gives the empty list.}
        returns {A list of integers.}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor shape $a} {2 3}
        example {ztcl::tensor shape [ztcl::tensor scalar 1]} {}
        error {ztcl::tensor shape x} {not a tensor} {ZTCL TENSOR}
    }

    subcommand dtype {
        synopsis {ztcl::tensor dtype TENSOR}
        summary {Gives the dtype of a tensor.}
        description {Gives `f32`, `f64`, or `i32`.}
        returns {A dtype.}
        example {ztcl::tensor dtype [ztcl::tensor ones 2 i32]} {i32}
        error {ztcl::tensor dtype {tensor q8 {} 1}} {tensor: unknown dtype "q8": use f32, f64, or i32} {ZTCL TENSOR}
    }

    subcommand rank {
        synopsis {ztcl::tensor rank TENSOR}
        summary {Gives the count of dimensions of a tensor.}
        description {Gives the length of the shape, from 0 to 8.}
        returns {An integer.}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor rank $a} {2}
        error {ztcl::tensor rank x} {not a tensor} {ZTCL TENSOR}
    }

    subcommand size {
        synopsis {ztcl::tensor size TENSOR}
        summary {Gives the count of elements of a tensor.}
        description {Gives the product of the shape. A tensor of rank 0 has one element.}
        returns {An integer.}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor size $a} {6}
        error {ztcl::tensor size x} {not a tensor} {ZTCL TENSOR}
    }

    subcommand item {
        synopsis {ztcl::tensor item TENSOR}
        summary {Gives the number of a tensor with one element.}
        description {Gives the one element as a Tcl number: a double for a float dtype, and an integer for `i32`. An f32 element becomes the double with the same value.}
        returns {A number.}
        example {ztcl::tensor item [ztcl::tensor scalar 2.5]} {2.5}
        example {ztcl::tensor item [ztcl::tensor scalar 0.1]} {0.10000000149011612}
        error {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor item $a} {tensor item: the tensor has 6 elements} {ZTCL TENSOR}
    }

    subcommand flat {
        synopsis {ztcl::tensor flat TENSOR}
        summary {Gives the elements as a flat list of numbers.}
        description {Gives the elements in row-major order as Tcl numbers: doubles for a float dtype, and integers for `i32`.}
        returns {A list of numbers.}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor flat $a} {1.0 2.0 3.0 4.0 5.0 6.0}
        error {ztcl::tensor flat x} {not a tensor} {ZTCL TENSOR}
    }

    subcommand tolist {
        synopsis {ztcl::tensor tolist TENSOR}
        summary {Gives the elements as a nested list.}
        description {Gives a list for each dimension, with Tcl numbers at the last level. A tensor of rank 0 gives its number.}
        returns {A list, or a number.}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor tolist $a} {{1.0 2.0 3.0} {4.0 5.0 6.0}}
        error {ztcl::tensor tolist x} {not a tensor} {ZTCL TENSOR}
    }

    subcommand equal {
        synopsis {ztcl::tensor equal A B}
        summary {Tests that two tensors have the same dtype, shape, and bits.}
        description {Gives 1 when A and B have one dtype, one shape, and the same bits in each element, and 0 when they differ. A NaN equals a NaN with the same bits, and 0.0 differs from -0.0.}
        returns {1 or 0.}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor equal $a [ztcl::tensor of {1 2 3 4 5 6} -shape {2 3}]} {1}
        example {ztcl::tensor equal [ztcl::tensor of 0.0] [ztcl::tensor of -0.0]} {0}
        error {ztcl::tensor equal x y} {not a tensor} {ZTCL TENSOR}
    }

    subcommand check {
        synopsis {ztcl::tensor check TENSOR}
        summary {Checks a tensor and gives it as a tensor value.}
        description {Gives the tensor value of TENSOR. A string reads as a tensor: its dtype, its shape, and the count and the form of its values are checked.}
        returns {A tensor.}
        example {ztcl::tensor check {tensor f32 2 {1 2}}} {tensor f32 2 {1.0 2.0}}
        error {ztcl::tensor check {tensor f32 {2 2} {1 2 3}}} {tensor: the shape {2 2} of f32 needs 4 values (16 bytes), and the value has 3} {ZTCL TENSOR}
        error {ztcl::tensor check {a b c}} {not a tensor} {ZTCL TENSOR}
    }

    subcommand reshape {
        synopsis {ztcl::tensor reshape TENSOR SHAPE}
        summary {Gives the elements of a tensor with another shape.}
        description {Gives a tensor with the elements of TENSOR in the same order and the shape SHAPE. One size of SHAPE can be -1: it is the size that keeps the count of elements. The new tensor shares the elements with TENSOR, because no command changes them.}
        returns {A tensor.}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor reshape $a {3 -1}} {tensor f32 {3 2} {1.0 2.0 3.0 4.0 5.0 6.0}}
        error {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor reshape $a {4 2}} {tensor reshape: {2 3} has 6 elements, and {4 2} has 8} {ZTCL TENSOR}
    }

    subcommand slice {
        synopsis {ztcl::tensor slice TENSOR ?SPEC ...?}
        summary {Copies a box of a tensor.}
        description {Gives a copy of a box of TENSOR. Each SPEC is for one leading axis: `*` is the whole axis, a list `{FIRST LAST}` is a range with both ends in it, and one index removes the axis. An index can be `end`, `end-N`, or `end+N`. An axis with no SPEC is whole.}
        returns {A tensor.}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor slice $a * {1 2}} {tensor f32 {2 2} {2.0 3.0 5.0 6.0}}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor slice $a 1} {tensor f32 3 {4.0 5.0 6.0}}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor slice $a end end-1} {tensor f32 {} 5.0}
        error {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor slice $a 2} {tensor slice: range "2" is outside axis 0 of size 2} {ZTCL TENSOR}
    }

    subcommand rows {
        synopsis {ztcl::tensor rows TENSOR FIRST LAST}
        summary {Copies a range of rows of the first axis.}
        description {Gives a copy of the rows FIRST to LAST of the first axis, with both ends in the range.}
        returns {A tensor.}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor rows $a 1 1} {tensor f32 {1 3} {4.0 5.0 6.0}}
        error {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor rows $a 1 2} {tensor rows: 1..2 is outside 0..1} {ZTCL TENSOR}
    }

    subcommand gather {
        synopsis {ztcl::tensor gather TENSOR INDEX}
        summary {Copies the rows of a list of row numbers.}
        description {Gives a tensor with the rows of the first axis of TENSOR that INDEX names, in the order of INDEX. INDEX is an `i32` tensor or a list of integers, and a row can come more than once.}
        returns {A tensor.}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor gather $a {1 0 1}} {tensor f32 {3 3} {4.0 5.0 6.0 1.0 2.0 3.0 4.0 5.0 6.0}}
        error {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor gather $a {2}} {tensor gather: row 2 is outside 0..1} {ZTCL TENSOR}
    }

    subcommand concat {
        synopsis {ztcl::tensor concat TENSOR ?TENSOR ...?}
        summary {Joins tensors along the first axis.}
        description {Gives a tensor with the rows of each TENSOR in order. The tensors need one dtype and one shape after the first axis.}
        returns {A tensor.}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor shape [ztcl::tensor concat $a $a]} {4 3}
        error {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor concat $a [ztcl::tensor ones {2 2}]} {tensor concat: the tensors differ in dtype or row shape} {ZTCL TENSOR}
    }

    subcommand reserve {
        synopsis {ztcl::tensor reserve TENSOR ROWS}
        summary {Gives a copy of a tensor with room to append rows in place.}
        description {
            Gives a tensor equal to TENSOR in a block with room for ROWS rows of its first axis. A `concat` of that tensor and one more tensor then writes the new rows after the old rows, with no copy of the old rows, and the result has the rest of the room. So a cache that grows by one row for each step, such as the key-value cache of a transformer, costs the copy of one row for each step.

            No tensor changes: each tensor of the block has its own count of rows, and an append writes only after the last row of each. A `concat` to a tensor that another `concat` already extended copies. A `concat` past the room gives a tensor with room for twice its rows. The cost of `concat` is the copy of each element of the result in both cases, so the compute units depend on the shapes only. The memory limit counts the whole block.
        }
        returns {A tensor.}
        example {
            set c [ztcl::tensor reserve [ztcl::tensor zeros {0 2}] 8]
            set c [ztcl::tensor concat $c [ztcl::tensor of {{1 2}}]]
            ztcl::tensor concat $c [ztcl::tensor of {{3 4}}]
        } {tensor f32 {2 2} {1.0 2.0 3.0 4.0}}
        error {ztcl::tensor reserve [ztcl::tensor zeros {2 2}] 1} {tensor reserve: the count of rows 1 is outside 2..4294967295} {ZTCL TENSOR}
    }

    subcommand cast {
        synopsis {ztcl::tensor cast TENSOR DTYPE}
        summary {Converts the elements to another dtype.}
        description {Gives a tensor of DTYPE. A float to `i32` goes toward zero, a value out of the range of i32 becomes its nearest end, and NaN becomes 0. A float to a float rounds once. On the GPU, the command has kernels from a float to a float and from `i32` to a float.}
        returns {A tensor.}
        example {ztcl::tensor cast [ztcl::tensor of {1.7 -1.7 1e30}] i32} {tensor i32 3 {1 -1 2147483647}}
        error {ztcl::tensor cast [ztcl::tensor ones 2] q8} {tensor: unknown dtype "q8": use f32, f64, or i32} {ZTCL TENSOR}
    }

    subcommand transpose {
        synopsis {ztcl::tensor transpose TENSOR}
        summary {Gives the transpose of a matrix.}
        description {Gives the tensor of rank 2 with the rows and the columns of TENSOR exchanged.}
        returns {A tensor.}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor transpose $a} {tensor f32 {3 2} {1.0 4.0 2.0 5.0 3.0 6.0}}
        error {ztcl::tensor transpose [ztcl::tensor ones 3]} {tensor transpose: the tensor has rank 1, and the command needs rank 2} {ZTCL TENSOR}
    }

    subcommand rowbytes {
        synopsis {ztcl::tensor rowbytes TENSOR}
        summary {Gives the rows of the first axis as a list of tensors.}
        description {Gives a list with one tensor for each row of the first axis. `fromrows` joins such rows again.}
        returns {A list of tensors.}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor rowbytes $a} {{tensor f32 3 {1.0 2.0 3.0}} {tensor f32 3 {4.0 5.0 6.0}}}
        error {ztcl::tensor rowbytes [ztcl::tensor scalar 1]} {tensor rowbytes: the tensor has rank 0} {ZTCL TENSOR}
    }

    subcommand fromrows {
        synopsis {ztcl::tensor fromrows DTYPE TAIL ROWS}
        summary {Joins a list of rows into one tensor.}
        description {Gives the tensor of DTYPE with the shape of the count of ROWS and then TAIL. Each row is a tensor of the shape TAIL, or its little-endian bytes.}
        returns {A tensor.}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor fromrows f32 3 [ztcl::tensor rowbytes $a]} {tensor f32 {2 3} {1.0 2.0 3.0 4.0 5.0 6.0}}
        error {ztcl::tensor fromrows f32 3 {abc}} {tensor fromrows: row 0 has 3 bytes, and a row needs 12} {ZTCL TENSOR}
    }

    subcommand matmul {
        synopsis {ztcl::tensor matmul A B}
        summary {Gives the matrix product of two matrices.}
        description {Gives the product of A (n by m) and B (m by k), of one dtype. Each output element adds its m products in rising order, with a multiply and then an add, so the bits are the same in each build. The cost is n * m * k operations. An operand can be a batch of matrices (rank 3): two batches need one batch size, and a matrix goes with each matrix of the batch. The result is a batch.}
        returns {A tensor of n by k.}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor matmul $a [ztcl::tensor transpose $a]} {tensor f32 {2 2} {14.0 32.0 32.0 77.0}}
        error {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor matmul $a $a} {tensor matmul: the shapes {2 3} and {2 3} do not match} {ZTCL TENSOR}
    }

    subcommand linear {
        synopsis {ztcl::tensor linear X W}
        summary {Gives the product of a matrix and the transpose of another.}
        description {
            Gives X (n by m) times the transpose of W (k by m), of one dtype. W has one row for each output, the layout of the weight matrices of most model files, so the product needs no transposed copy of W. Each output element adds its m products in rising order, with a multiply and then an add, so the result has the bits of `matmul X [transpose W]` in each build.

            The command splits the output columns between at most the count of threads that the embedder sets (`--tensor-threads` of the `ztcl` program). Each element is computed on one thread in the same order, so the bits and the compute units do not depend on the count of threads. The cost is n * m * k operations, as for `matmul`.

            X or W can be a batch of matrices (rank 3): two batches need one batch size, and a matrix goes with each matrix of the batch. The result is a batch.
        }
        returns {A tensor of n by k.}
        example {ztcl::tensor linear [ztcl::tensor of {{1 1}}] [ztcl::tensor of {{1 2} {3 4} {5 6}}]} {tensor f32 {1 3} {3.0 7.0 11.0}}
        error {ztcl::tensor linear [ztcl::tensor of {{1 1}}] [ztcl::tensor of {{1 2 3}}]} {tensor linear: the shapes {1 2} and {1 3} do not match} {ZTCL TENSOR}
    }

    subcommand attention {
        synopsis {ztcl::tensor attention Q K V SCALE}
        summary {Gives the attention of one query row of each head over a key-value cache.}
        description {
            Q is H by hs: one query row for each of H heads. K and V are n by Hk by hs: the keys and the values of n positions for Hk heads, and H is a multiple of Hk. Head h reads the cache head h / (H / Hk), as in grouped-query attention. The result is H by hs.

            The steps have the bits of the separate commands: the score of head h and position t is `sum` over hs of the products of Q and K (each product in the dtype, the sum in f64, as `sum` adds), times SCALE in the dtype. Then `softmax` runs over the positions of each head. The output of head h is the `sum` over the positions of each weight times V, in f64 from the first position. So one command replaces `mul`, `sum`, `transpose`, `softmax`, and the broadcast of the heads, with no temporary tensors of n by H by hs. The cost is 4 * H * n * hs cheap operations and 2 * H * n math operations.
        }
        returns {A tensor of H by hs.}
        example {ztcl::tensor attention [ztcl::tensor of {{1 0}}] [ztcl::tensor of {{{1 0}} {{0 1}}}] [ztcl::tensor of {{{2 2}} {{4 0}}}] 1} {tensor f32 {1 2} {2.5378828 1.4621172}}
        error {ztcl::tensor attention [ztcl::tensor zeros {2 3}] [ztcl::tensor zeros {0 1 3}] [ztcl::tensor zeros {0 1 3}] 1} {tensor attention: the cache is empty} {ZTCL TENSOR}
    }

    subcommand causal {
        synopsis {ztcl::tensor causal Q K V ?-spans LENGTHS? ?-stats?}
        summary {Gives the causal self-attention of one head, with no table of n by n.}
        description {
            Q and K are n by d, and V is n by dv. The result is softmax(Q K^T / sqrt(d) + M) V, n by dv, where M is 0 on and below the diagonal and -Inf above it: row i reads only the rows 0 to i of K and V. With -spans, the rows are cut into spans of those LENGTHS, which add up to n, and row i reads only the rows of its own span up to i. So the examples of a batch, stacked, are one call.

            The bits are those of the steps of the tape method `causal` on each span: `linear` of Q and K, `mul` by 1 / sqrt(d), `add` of M, `softmax`, and `matmul` by V. The command keeps one row of scores at a time, so it needs no tensor of n by n. Its gradient is `causalgrad`. With -stats the result is the list {O L}: L has one f32 for each row, log2 of the sum of exp of the scores of the row, which `causalgrad` takes with -stats. On a GPU with CUDA, the command runs a kernel for f32, d equal to dv, and d of 32, 64, or 128, within 2e-6 of the largest element of the result of the CPU; other shapes, and Metal, give the error code {ZTCL TENSOR NOKERNEL}. The cost is (d + dv) multiply-adds and one math operation for each pair of a row and a key at or before it.
        }
        returns {A tensor of n by dv.}
        example {ztcl::tensor causal [ztcl::tensor of {{1 0} {0 1}}] [ztcl::tensor of {{1 0} {0 1}}] [ztcl::tensor of {{2 0} {0 4}}]} {tensor f32 {2 2} {2.0 0.0 0.6604769 2.6790462}}
        example {ztcl::tensor causal [ztcl::tensor of {{1 0} {0 1}}] [ztcl::tensor of {{1 0} {0 1}}] [ztcl::tensor of {{2 0} {0 4}}] -spans {1 1}} {tensor f32 {2 2} {2.0 0.0 0.0 4.0}}
        error {ztcl::tensor causal [ztcl::tensor zeros {3 2}] [ztcl::tensor zeros {3 2}] [ztcl::tensor zeros {3 2}] -spans {1 1}} {tensor causal: the spans have 2 rows, and Q has 3} {ZTCL TENSOR}
        option -spans {
            type {list of integers}
            summary {Cuts the rows into spans of these lengths, which add up to n.}
        }
        option -stats {
            type {flag}
            summary {Gives the list {O L}, with the log2 of the sum of exp of the scores of each row.}
        }
    }

    subcommand causalgrad {
        synopsis {ztcl::tensor causalgrad Q K V G ?-spans LENGTHS? ?-out O -stats L?}
        summary {Gives the gradients of causal for the gradient of its output.}
        description {
            G is the gradient of the output of `causal Q K V`, n by dv. The result is the list {dQ dK dV}. The bits are those of the backward of the steps of the tape method `causal`: dP = G V^T, the rule of `softmax` with the sum of each row of dP * P in f64, dS = P (dP - sum) times 1 / sqrt(d), then dQ = dS K, dK = dS^T Q, and dV = P^T G, each sum in the order of its `matmul` or `tmatmul`. The command computes P again from Q and K, one row at a time, so it needs no tensor of n by n. -spans is as in `causal`. On a GPU, the command needs -out, the output O of `causal`, and -stats, its L, and has the rules of `causal` on a GPU; on the CPU it does not use them.
        }
        returns {A list of three tensors: dQ and dK (n by d) and dV (n by dv).}
        example {ztcl::tensor causalgrad [ztcl::tensor of {{1 0} {0 1}}] [ztcl::tensor of {{1 0} {0 1}}] [ztcl::tensor of {{2 0} {0 4}}] [ztcl::tensor of {{1 1} {1 1}}]} {{tensor f32 {2 2} {0.0 0.0 -0.3127972 0.3127972}} {tensor f32 {2 2} {0.0 -0.3127972 0.0 0.3127972}} {tensor f32 {2 2} {1.3302385 1.3302385 0.66976154 0.66976154}}}
        error {ztcl::tensor causalgrad [ztcl::tensor zeros {2 2}] [ztcl::tensor zeros {2 2}] [ztcl::tensor zeros {2 3}] [ztcl::tensor zeros {2 2}]} {tensor causalgrad: the shapes do not match: the command needs Q and K {n d} and V and G {n dv}} {ZTCL TENSOR}
        option -spans {
            type {list of integers}
            summary {Cuts the rows into spans of these lengths, as `causal` does.}
        }
        option -out {
            type {tensor}
            summary {Gives the output O of `causal`.}
        }
        option -stats {
            type {tensor}
            summary {Gives the statistics L of `causal -stats`.}
        }
    }

    subcommand rmsnorm {
        synopsis {ztcl::tensor rmsnorm X W EPS}
        summary {Gives the root-mean-square norm of each row, times a weight row.}
        description {Gives each row x of X times r, then times W, the row of weights with the size of the last axis of X. r is 1 / sqrt(m + EPS) with m the mean of the squares of x. The bits are those of `mul [mul $x $r] $w` with r from `expr {1.0 / sqrt([ztcl::tensor item [ztcl::tensor mean [ztcl::tensor square $x]]] + $eps)}`: each square in the dtype, the mean in f64 rounded to the dtype, r in f64 rounded to the dtype.}
        returns {A tensor of the shape of X.}
        example {ztcl::tensor rmsnorm [ztcl::tensor of {{3 4}}] [ztcl::tensor of {1 2}] 0} {tensor f32 {1 2} {0.84852815 2.2627418}}
        error {ztcl::tensor rmsnorm [ztcl::tensor zeros {1 3}] [ztcl::tensor zeros 2] 1e-5} {tensor rmsnorm: the shapes {1 3} and {2} do not match: W is one row of X} {ZTCL TENSOR}
    }

    subcommand layernorm {
        synopsis {ztcl::tensor layernorm X W B EPS}
        summary {Gives the layer norm of each row, times a weight row, plus a bias row.}
        description {Gives (x - mu) * r * W + B for each row x of the last axis of X, with mu the mean of x and r = 1 / sqrt(v + EPS), v the mean of the squares of x - mu. W and B are rows with the size of the last axis. Each mean adds in f64 and rounds to the dtype, r is computed in f64 and rounds to the dtype, and each other step rounds to the dtype in the order of the formula.}
        returns {A tensor of the shape of X.}
        example {ztcl::tensor layernorm [ztcl::tensor of {{1 2 3}}] [ztcl::tensor of {1 1 1}] [ztcl::tensor of {0 0 0}] 1e-5} {tensor f32 {1 3} {-1.2247356 0.0 1.2247356}}
        error {ztcl::tensor layernorm [ztcl::tensor zeros {1 3}] [ztcl::tensor zeros 3] [ztcl::tensor zeros 2] 1e-5} {tensor layernorm: the shapes {1 3}, {3}, and {2} do not match: W and B are each one row of X} {ZTCL TENSOR}
    }

    subcommand l2norm {
        synopsis {ztcl::tensor l2norm X ?EPS?}
        summary {Gives each row over its length.}
        description {Gives x * f for each row x of the last axis of X, with f = 1 / max(sqrt(s), EPS) and s the sum of the squares of x. The sum adds in f64 and rounds to the dtype, and f is computed in f64 and rounds to the dtype. So the bits are those of `mul $x [expr {1.0 / max(sqrt([ztcl::tensor item [ztcl::tensor sum [ztcl::tensor square $x]]]), $eps)}]`. The default EPS is 1e-12, so a row of zeros stays zeros. The dot product of two rows of length 1 is their cosine, so `linear [l2norm Q] [l2norm M]` gives the cosine of each row of Q with each row of M.}
        returns {A tensor of the shape of X.}
        example {ztcl::tensor l2norm [ztcl::tensor of {{3 4} {0 0}}]} {tensor f32 {2 2} {0.6 0.8 0.0 0.0}}
        error {ztcl::tensor l2norm [ztcl::tensor of {1 2} -dtype i32]} {tensor l2norm: the operation needs a float dtype} {ZTCL TENSOR}
    }

    subcommand rope {
        synopsis {ztcl::tensor rope X COS SIN}
        summary {Turns each pair of elements of the last axis by an angle.}
        description {Gives X * COS + S * SIN, where S is X with each pair of elements 2i and 2i + 1 of the last axis swapped. COS and SIN have the shape of X. With COS = {c c} and SIN = {-s s} for each pair, it turns the pair (a, b) to (a c - b s, b c + a s), the rotary position embedding of a transformer. The bits are those of `add`, and `mul` of each product, in that order.}
        returns {A tensor of the shape of X.}
        example {ztcl::tensor rope [ztcl::tensor of {{1 2}}] [ztcl::tensor of {{0 0}}] [ztcl::tensor of {{-1 1}}]} {tensor f32 {1 2} {-2.0 1.0}}
        error {ztcl::tensor rope [ztcl::tensor zeros {1 3}] [ztcl::tensor zeros {1 3}] [ztcl::tensor zeros {1 3}]} {tensor rope: the shapes {1 3}, {1 3}, and {1 3} do not match: the three need one shape with an even last axis} {ZTCL TENSOR}
    }

    subcommand argsort {
        synopsis {ztcl::tensor argsort TENSOR ?-decreasing?}
        summary {Gives the indices that sort a tensor of rank 1.}
        description {Gives the indices of the elements of TENSOR in rising order of the elements, or in falling order with `-decreasing`. The sort is stable: equal elements keep the order of their indices, as in `lsort -indices`. A NaN goes after each number in both orders. The cost is n * log2(n) operations.}
        returns {An i32 tensor of rank 1.}
        example {ztcl::tensor argsort [ztcl::tensor of {0.2 0.5 0.1 0.5}] -decreasing} {tensor i32 4 {1 3 0 2}}
        error {ztcl::tensor argsort [ztcl::tensor ones {2 2}]} {tensor argsort: the tensor has rank 2, and the command needs rank 1} {ZTCL TENSOR}
        option -decreasing {
            type {flag}
            summary {Sorts in falling order.}
        }
    }

    subcommand topk {
        synopsis {ztcl::tensor topk TENSOR K ?-smallest?}
        summary {Gives the indices of the K largest elements of a tensor of rank 1.}
        description {Gives the indices of the K largest elements of TENSOR, the largest first, or of the K smallest, the smallest first, with `-smallest`. The result is the first K indices of `argsort`: equal elements keep the order of their indices, and a NaN goes after each number. A K larger than the count of elements gives each index. The cost is n * (log2(K + 1) + 1) operations.}
        returns {An i32 tensor of rank 1.}
        example {ztcl::tensor topk [ztcl::tensor of {0.2 0.5 0.1 0.5}] 2} {tensor i32 2 {1 3}}
        example {ztcl::tensor topk [ztcl::tensor of {0.2 0.5 0.1 0.5}] 2 -smallest} {tensor i32 2 {2 0}}
        error {ztcl::tensor topk [ztcl::tensor of {1 2}] -1} {tensor topk: K is -1, and it needs 0 or more} {ZTCL TENSOR}
        option -smallest {
            type {flag}
            summary {Gives the indices of the K smallest elements.}
        }
    }

    subcommand cumsum {
        synopsis {ztcl::tensor cumsum TENSOR}
        summary {Gives the running sum along the last axis.}
        description {Gives the running sum of each row of the last axis: element i is the sum of the elements 0 to i, added in order. A sum of f32 elements adds in an f64 accumulator, as `sum` does, and each element of the result rounds to f32. An i32 sum wraps.}
        returns {A tensor of the shape and the dtype of TENSOR.}
        example {ztcl::tensor cumsum [ztcl::tensor of {{1 2 3} {4 5 6}}]} {tensor f32 {2 3} {1.0 3.0 6.0 4.0 9.0 15.0}}
        error {ztcl::tensor cumsum [ztcl::tensor scalar 1]} {tensor cumsum: the tensor has rank 0} {ZTCL TENSOR}
    }

    subcommand where {
        synopsis {ztcl::tensor where TENSOR}
        summary {Gives the indices of the elements that are not 0.}
        description {Gives the indices of the elements of a tensor of rank 1 that are not 0, in rising order. A NaN is not 0. With `ge` or another compare, it gives the indices of the elements that pass a test.}
        returns {An i32 tensor of rank 1.}
        example {ztcl::tensor where [ztcl::tensor gt [ztcl::tensor of {0.5 0.1 0.9}] 0.3]} {tensor i32 2 {0 2}}
        error {ztcl::tensor where [ztcl::tensor ones {2 2}]} {tensor where: the tensor has rank 2, and the command needs rank 1} {ZTCL TENSOR}
    }

    subcommand above {
        synopsis {ztcl::tensor above TENSOR X}
        summary {Gives the first index of an element above a number.}
        description {Gives the first index i of a tensor of rank 1 with an element above X, or the size of TENSOR when no element is above X. The compare is in f64. For a tensor in rising order, such as the result of `cumsum`, it is the place of X in the tensor, so it picks an index of a distribution with a given uniform number.}
        returns {An integer.}
        example {ztcl::tensor above [ztcl::tensor cumsum [ztcl::tensor of {0.25 0.5 0.25}]] 0.6} {1}
        example {ztcl::tensor above [ztcl::tensor of {1 2}] 5} {2}
        error {ztcl::tensor above [ztcl::tensor of {1 2}] x} {tensor: expected a number but got "x"} {ZTCL TENSOR}
    }

    subcommand softmax {
        synopsis {ztcl::tensor softmax TENSOR}
        summary {Gives the softmax of each row of a matrix.}
        description {Gives exp(x - max) divided by the sum of the row, for each row of the last axis of a float tensor of rank 2 or more.}
        returns {A tensor.}
        example {ztcl::tensor softmax [ztcl::tensor of {{1 2 3}} -dtype f64]} {tensor f64 {1 3} {0.09003057317038046 0.24472847105479764 0.6652409557748218}}
        error {ztcl::tensor softmax [ztcl::tensor ones 3]} {tensor softmax: the command needs rank 2 or more} {ZTCL TENSOR}
    }

    subcommand logsoftmax {
        synopsis {ztcl::tensor logsoftmax TENSOR}
        summary {Gives the log of the softmax of each row of a matrix.}
        description {Gives x - max - log(sum(exp(x - max))) for each row of the last axis of a float tensor of rank 2 or more. The shift by the maximum keeps it finite for large values.}
        returns {A tensor.}
        example {ztcl::tensor logsoftmax [ztcl::tensor of {{1 2}} -dtype f64]} {tensor f64 {1 2} {-1.3132616875182228 -0.31326168751822286}}
        error {ztcl::tensor logsoftmax [ztcl::tensor ones {2 2} i32]} {tensor logsoftmax: the operation needs a float dtype} {ZTCL TENSOR}
    }

    subcommand gelu {
        synopsis {ztcl::tensor gelu TENSOR}
        summary {Gives the gelu of each element of a float tensor.}
        description {Gives 0.5 x (1 + tanh(0.7978845608028654 (x + 0.044715 x^3))) for each element x: the form of gelu with tanh. Each element is computed in f64 and rounded once to the dtype, so the result has the bits of `map` with the same expression. The tape op `gelu` uses this command.}
        returns {A tensor.}
        example {ztcl::tensor gelu [ztcl::tensor of {-1 0 1} -dtype f64]} {tensor f64 3 {-0.15880800939172324 0.0 0.8411919906082768}}
        error {ztcl::tensor gelu [ztcl::tensor of {1 2} -dtype i32]} {tensor gelu: the operation needs a float dtype} {ZTCL TENSOR}
    }

    subcommand gelugrad {
        synopsis {ztcl::tensor gelugrad G X}
        summary {Gives G times the derivative of gelu at X.}
        description {Gives g (0.5 (1 + t) + 0.5 x (1 - t^2) 0.7978845608028654 (1 + 0.134145 x^2)) for each pair of elements of G and X, with t = tanh(0.7978845608028654 (x + 0.044715 x^3)). Each element is computed in f64 and rounded once. G and X need one float dtype and one shape. The tape uses it for the gradient of `gelu`.}
        returns {A tensor.}
        example {ztcl::tensor gelugrad [ztcl::tensor of {1 1 1} -dtype f64] [ztcl::tensor of {-1 0 1} -dtype f64]} {tensor f64 3 {-0.08296408384578255 0.5 1.0829640838457826}}
        error {ztcl::tensor gelugrad [ztcl::tensor of {1 2}] [ztcl::tensor of {1}]} {tensor gelugrad: the tensors differ in dtype or shape} {ZTCL TENSOR}
    }

    subcommand pick {
        synopsis {ztcl::tensor pick TENSOR INDEX}
        summary {Gives one element of each row of a matrix.}
        description {Gives the vector of TENSOR[r, INDEX[r]] for each row r. INDEX has one integer for each row, each inside the columns.}
        returns {A tensor of rank 1.}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor pick $a {2 0}} {tensor f32 2 {3.0 4.0}}
        error {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor pick $a {3 0}} {tensor pick: index out of range} {ZTCL TENSOR}
    }

    subcommand unpick {
        synopsis {ztcl::tensor unpick G INDEX SHAPE}
        summary {Makes a zero matrix with one value of G in each row.}
        description {Gives a zero matrix of SHAPE with G[r] at the column INDEX[r] of each row r. It is the adjoint of `pick`.}
        returns {A tensor.}
        example {ztcl::tensor unpick [ztcl::tensor of {7 8}] {2 0} {2 3}} {tensor f32 {2 3} {0.0 0.0 7.0 8.0 0.0 0.0}}
        error {ztcl::tensor unpick [ztcl::tensor of {7 8}] {2 3} {2 3}} {tensor unpick: index out of range} {ZTCL TENSOR}
    }

    subcommand onehot {
        synopsis {ztcl::tensor onehot INDEX CLASSES ?DTYPE?}
        summary {Makes the one-hot rows of a list of classes.}
        description {Gives a matrix with a row for each element of INDEX and CLASSES columns, with 1 at the column of the class and 0 in the others. The default dtype is `f32`.}
        returns {A tensor.}
        example {ztcl::tensor onehot {1 0} 3 i32} {tensor i32 {2 3} {0 1 0 1 0 0}}
        error {ztcl::tensor onehot {5} 3} {tensor onehot: index out of range} {ZTCL TENSOR}
    }

    subcommand sumto {
        synopsis {ztcl::tensor sumto TENSOR SHAPE}
        summary {Sums a tensor down to a shape that broadcasts to it.}
        description {Gives the sum of TENSOR over the dimensions that SHAPE has as 1 or does not have. It is the adjoint of a broadcast to the shape of TENSOR.}
        returns {A tensor.}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor sumto $a {1 3}} {tensor f32 {1 3} {5.0 7.0 9.0}}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor sumto $a 3} {tensor f32 3 {5.0 7.0 9.0}}
        error {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor sumto $a {2 2}} {tensor sumto: {2 3} does not reduce to {2 2}} {ZTCL TENSOR}
    }

    subcommand expand {
        synopsis {ztcl::tensor expand TENSOR SHAPE}
        summary {Repeats a tensor to a shape by the broadcast rule.}
        description {Gives a tensor of SHAPE with the elements of TENSOR repeated along each dimension of size 1.}
        returns {A tensor.}
        example {ztcl::tensor expand [ztcl::tensor of {1 2 3}] {2 3}} {tensor f32 {2 3} {1.0 2.0 3.0 1.0 2.0 3.0}}
        error {ztcl::tensor expand [ztcl::tensor of {1 2 3}] {2 2}} {tensor expand: {3} does not broadcast to {2 2}} {ZTCL TENSOR}
    }

    subcommand axpby {
        synopsis {ztcl::tensor axpby A X B Y}
        summary {Gives A * X + B * Y for two numbers and two tensors.}
        description {Gives A times X plus B times Y in one pass, for two tensors of one dtype and one shape. A and B round to the dtype first. Each element has the bits of the two multiplies and the add as separate operations.}
        returns {A tensor.}
        example {ztcl::tensor axpby 2 [ztcl::tensor of {1 2}] 0.5 [ztcl::tensor of {4 8}]} {tensor f32 2 {4.0 8.0}}
        error {ztcl::tensor axpby 2 [ztcl::tensor of {1 2}] 1 [ztcl::tensor of {1 2 3}]} {tensor axpby: the tensors differ in dtype or shape} {ZTCL TENSOR}
    }

    subcommand map {
        synopsis {ztcl::tensor map ?-interp|-compiled? ?-dtype DTYPE? PARAMS EXPR ?ARG ...?}
        summary {Runs one expression for each element of the broadcast of its arguments.}
        description {Runs the `expr` expression EXPR once for each element of the broadcast of the arguments, with each name of PARAMS set to the element of its argument as a double. A plain number is a scalar. The result rounds once to DTYPE, by default the dtype of the first tensor argument.

The reference path (`-interp`) calls `apply {PARAMS {expr {EXPR}}}` for each element, so EXPR can use each command of Tcl. The compiled path (`-compiled`) runs EXPR as the vector program of a point proc over blocks of 1,024 elements: it accepts the operators, the math functions, and at most 10 parameters, and gives the same bits as the reference path. With no option, the compiled path runs when it accepts EXPR, and the reference path runs for each other EXPR. When the compiled program makes a NaN or divides integers by zero, the reference path runs, so a domain error is the error of Tcl on each path. Both paths charge one formula of the count of elements and the operations of EXPR, when the check accepts EXPR.}
        returns {A tensor.}
        example {ztcl::tensor map {x y} {$x * $y + 1} [ztcl::tensor of {1 2 3}] 2} {tensor f32 3 {3.0 5.0 7.0}}
        example {set x [ztcl::tensor randn 1000 -seed 1]; ztcl::tensor equal [ztcl::tensor map -interp {x} {$x / (1 + exp(-$x))} $x] [ztcl::tensor map -compiled {x} {$x / (1 + exp(-$x))} $x]} {1}
        example {ztcl::tensor map {x} {[string length $x]} [ztcl::tensor of {1.5 20}]} {tensor f32 2 {3.0 4.0}}
        error {ztcl::tensor map -compiled {x} {[string length $x]} [ztcl::tensor of 1]} {tensor kernel map, line 1: "string" is not allowed in a point proc} {NONE}
        error {ztcl::tensor map {x y} {$x} [ztcl::tensor of 1]} {tensor map: 2 parameters and 1 arguments} {ZTCL TENSOR}
        option -interp {
            type {flag}
            summary {Runs the reference path, which calls `apply` for each element.}
        }
        option -compiled {
            type {flag}
            summary {Runs the compiled path, which runs EXPR as a vector program.}
        }
        option -dtype {
            type {f32, f64, or i32}
            summary {Sets the type of the result.}
        }
    }

    subcommand kernel {
        synopsis {ztcl::tensor kernel NAME PARAMS EXPR ?OPTION ...?}
        summary {Makes a command that runs one expression for each element of its tensor arguments.}
        description {Makes the command NAME, which calls `map` with the OPTIONs, PARAMS, and EXPR and its own arguments. The options are the options of `map`. NAME is a proc, so a script can rename it, and `info body` shows the call.}
        returns {The name.}
        example {ztcl::tensor kernel axpy {a x y} {$a * $x + $y}; axpy 2 [ztcl::tensor of {1 2}] [ztcl::tensor of {3 4}]} {tensor f32 2 {5.0 8.0}}
        example {ztcl::tensor kernel half {x} {$x / 2} -dtype f64; half [ztcl::tensor of {1 3}]} {tensor f64 2 {0.5 1.5}}
        error {ztcl::tensor kernel k {x}} {wrong # args: should be "ztcl::tensor kernel name params body ?arg ...?"} {TCL WRONGARGS}
    }

    subcommand add {
        synopsis {ztcl::tensor add A B}
        summary {Adds two tensors, element by element.}
        description {Adds the elements of A and B. The shapes broadcast: they align at the right, and a dimension of size 1 repeats. A plain number for one operand is a scalar of the dtype of the other operand, and the operands need one dtype. An i32 result wraps.}
        returns {A tensor.}
        example {ztcl::tensor add [ztcl::tensor of {{1 2} {3 4}}] [ztcl::tensor of {10 20}]} {tensor f32 {2 2} {11.0 22.0 13.0 24.0}}
        error {ztcl::tensor add [ztcl::tensor of {1 2 3}] [ztcl::tensor of {1 2}]} {tensor: the shapes {3} and {2} do not broadcast} {ZTCL TENSOR}
        error {ztcl::tensor add 1 2} {tensor add: one operand must be a tensor} {ZTCL TENSOR}
    }

    subcommand sub {
        synopsis {ztcl::tensor sub A B}
        summary {Subtracts two tensors, element by element.}
        description {Subtracts the elements of A and B. The shapes broadcast: they align at the right, and a dimension of size 1 repeats. A plain number for one operand is a scalar of the dtype of the other operand, and the operands need one dtype. An i32 result wraps.}
        returns {A tensor.}
        example {ztcl::tensor sub [ztcl::tensor of {5 6}] 1} {tensor f32 2 {4.0 5.0}}
        error {ztcl::tensor sub [ztcl::tensor of {1 2 3}] [ztcl::tensor of {1 2}]} {tensor: the shapes {3} and {2} do not broadcast} {ZTCL TENSOR}
        error {ztcl::tensor sub 1 2} {tensor sub: one operand must be a tensor} {ZTCL TENSOR}
    }

    subcommand mul {
        synopsis {ztcl::tensor mul A B}
        summary {Multiplies two tensors, element by element.}
        description {Multiplies the elements of A and B. The shapes broadcast: they align at the right, and a dimension of size 1 repeats. A plain number for one operand is a scalar of the dtype of the other operand, and the operands need one dtype. An i32 result wraps.}
        returns {A tensor.}
        example {ztcl::tensor mul [ztcl::tensor of {1 2 3}] 2} {tensor f32 3 {2.0 4.0 6.0}}
        error {ztcl::tensor mul [ztcl::tensor of {1 2 3}] [ztcl::tensor of {1 2}]} {tensor: the shapes {3} and {2} do not broadcast} {ZTCL TENSOR}
        error {ztcl::tensor mul 1 2} {tensor mul: one operand must be a tensor} {ZTCL TENSOR}
    }

    subcommand div {
        synopsis {ztcl::tensor div A B}
        summary {Divides two tensors, element by element.}
        description {Divides the elements of A and B. The shapes broadcast: they align at the right, and a dimension of size 1 repeats. A plain number for one operand is a scalar of the dtype of the other operand, and the operands need one dtype. An i32 division goes toward zero, and a division by zero gives 0.}
        returns {A tensor.}
        example {ztcl::tensor div [ztcl::tensor of {7 -7 5} -dtype i32] [ztcl::tensor of {2 2 0} -dtype i32]} {tensor i32 3 {3 -3 0}}
        error {ztcl::tensor div [ztcl::tensor of {1 2 3}] [ztcl::tensor of {1 2}]} {tensor: the shapes {3} and {2} do not broadcast} {ZTCL TENSOR}
        error {ztcl::tensor div 1 2} {tensor div: one operand must be a tensor} {ZTCL TENSOR}
    }

    subcommand pow {
        synopsis {ztcl::tensor pow A B}
        summary {Raises to a power two tensors, element by element.}
        description {Raises to a power the elements of A and B. The shapes broadcast: they align at the right, and a dimension of size 1 repeats. A plain number for one operand is a scalar of the dtype of the other operand, and the operands need one dtype.}
        returns {A tensor.}
        example {ztcl::tensor pow [ztcl::tensor of {2 3} -dtype f64] 2} {tensor f64 2 {4.0 9.0}}
        error {ztcl::tensor pow [ztcl::tensor of {1 2 3}] [ztcl::tensor of {1 2}]} {tensor: the shapes {3} and {2} do not broadcast} {ZTCL TENSOR}
        error {ztcl::tensor pow 1 2} {tensor pow: one operand must be a tensor} {ZTCL TENSOR}
    }

    subcommand maximum {
        synopsis {ztcl::tensor maximum A B}
        summary {Gives the larger of two tensors, element by element.}
        description {Gives the larger of the elements of A and B. The shapes broadcast: they align at the right, and a dimension of size 1 repeats. A plain number for one operand is a scalar of the dtype of the other operand, and the operands need one dtype.}
        returns {A tensor.}
        example {ztcl::tensor maximum [ztcl::tensor of {1 5}] [ztcl::tensor of {4 2}]} {tensor f32 2 {4.0 5.0}}
        error {ztcl::tensor maximum [ztcl::tensor of {1 2 3}] [ztcl::tensor of {1 2}]} {tensor: the shapes {3} and {2} do not broadcast} {ZTCL TENSOR}
        error {ztcl::tensor maximum 1 2} {tensor maximum: one operand must be a tensor} {ZTCL TENSOR}
    }

    subcommand minimum {
        synopsis {ztcl::tensor minimum A B}
        summary {Gives the smaller of two tensors, element by element.}
        description {Gives the smaller of the elements of A and B. The shapes broadcast: they align at the right, and a dimension of size 1 repeats. A plain number for one operand is a scalar of the dtype of the other operand, and the operands need one dtype.}
        returns {A tensor.}
        example {ztcl::tensor minimum [ztcl::tensor of {1 5}] 3} {tensor f32 2 {1.0 3.0}}
        error {ztcl::tensor minimum [ztcl::tensor of {1 2 3}] [ztcl::tensor of {1 2}]} {tensor: the shapes {3} and {2} do not broadcast} {ZTCL TENSOR}
        error {ztcl::tensor minimum 1 2} {tensor minimum: one operand must be a tensor} {ZTCL TENSOR}
    }

    subcommand gt {
        synopsis {ztcl::tensor gt A B}
        summary {Tests greater than for two tensors, element by element.}
        description {Tests greater than for the elements of A and B. The shapes broadcast: they align at the right, and a dimension of size 1 repeats. A plain number for one operand is a scalar of the dtype of the other operand, and the operands need one dtype. The result is 1 or 0 in the dtype of the operands.}
        returns {A tensor.}
        example {ztcl::tensor gt [ztcl::tensor of {1 5}] 3} {tensor f32 2 {0.0 1.0}}
        error {ztcl::tensor gt [ztcl::tensor of {1 2 3}] [ztcl::tensor of {1 2}]} {tensor: the shapes {3} and {2} do not broadcast} {ZTCL TENSOR}
        error {ztcl::tensor gt 1 2} {tensor gt: one operand must be a tensor} {ZTCL TENSOR}
    }

    subcommand lt {
        synopsis {ztcl::tensor lt A B}
        summary {Tests less than for two tensors, element by element.}
        description {Tests less than for the elements of A and B. The shapes broadcast: they align at the right, and a dimension of size 1 repeats. A plain number for one operand is a scalar of the dtype of the other operand, and the operands need one dtype. The result is 1 or 0 in the dtype of the operands.}
        returns {A tensor.}
        example {ztcl::tensor lt [ztcl::tensor of {1 5}] 3} {tensor f32 2 {1.0 0.0}}
        error {ztcl::tensor lt [ztcl::tensor of {1 2 3}] [ztcl::tensor of {1 2}]} {tensor: the shapes {3} and {2} do not broadcast} {ZTCL TENSOR}
        error {ztcl::tensor lt 1 2} {tensor lt: one operand must be a tensor} {ZTCL TENSOR}
    }

    subcommand ge {
        synopsis {ztcl::tensor ge A B}
        summary {Tests greater than or equal for two tensors, element by element.}
        description {Tests greater than or equal for the elements of A and B. The shapes broadcast: they align at the right, and a dimension of size 1 repeats. A plain number for one operand is a scalar of the dtype of the other operand, and the operands need one dtype. The result is 1 or 0 in the dtype of the operands.}
        returns {A tensor.}
        example {ztcl::tensor ge [ztcl::tensor of {3 5}] 3} {tensor f32 2 {1.0 1.0}}
        error {ztcl::tensor ge [ztcl::tensor of {1 2 3}] [ztcl::tensor of {1 2}]} {tensor: the shapes {3} and {2} do not broadcast} {ZTCL TENSOR}
        error {ztcl::tensor ge 1 2} {tensor ge: one operand must be a tensor} {ZTCL TENSOR}
    }

    subcommand le {
        synopsis {ztcl::tensor le A B}
        summary {Tests less than or equal for two tensors, element by element.}
        description {Tests less than or equal for the elements of A and B. The shapes broadcast: they align at the right, and a dimension of size 1 repeats. A plain number for one operand is a scalar of the dtype of the other operand, and the operands need one dtype. The result is 1 or 0 in the dtype of the operands.}
        returns {A tensor.}
        example {ztcl::tensor le [ztcl::tensor of {3 5}] 3} {tensor f32 2 {1.0 0.0}}
        error {ztcl::tensor le [ztcl::tensor of {1 2 3}] [ztcl::tensor of {1 2}]} {tensor: the shapes {3} and {2} do not broadcast} {ZTCL TENSOR}
        error {ztcl::tensor le 1 2} {tensor le: one operand must be a tensor} {ZTCL TENSOR}
    }

    subcommand eq {
        synopsis {ztcl::tensor eq A B}
        summary {Tests equality for two tensors, element by element.}
        description {Tests equality for the elements of A and B. The shapes broadcast: they align at the right, and a dimension of size 1 repeats. A plain number for one operand is a scalar of the dtype of the other operand, and the operands need one dtype. The result is 1 or 0 in the dtype of the operands.}
        returns {A tensor.}
        example {ztcl::tensor eq [ztcl::tensor of {3 5}] 3} {tensor f32 2 {1.0 0.0}}
        error {ztcl::tensor eq [ztcl::tensor of {1 2 3}] [ztcl::tensor of {1 2}]} {tensor: the shapes {3} and {2} do not broadcast} {ZTCL TENSOR}
        error {ztcl::tensor eq 1 2} {tensor eq: one operand must be a tensor} {ZTCL TENSOR}
    }

    subcommand neg {
        synopsis {ztcl::tensor neg TENSOR}
        summary {Gives the negative of each element.}
        description {Gives a tensor of the shape and the dtype of TENSOR with the negative of each element.}
        returns {A tensor.}
        example {ztcl::tensor neg [ztcl::tensor of {-1 0 2} -dtype f64]} {tensor f64 3 {1.0 -0.0 -2.0}}
        error {ztcl::tensor neg x} {not a tensor} {ZTCL TENSOR}
    }

    subcommand abs {
        synopsis {ztcl::tensor abs TENSOR}
        summary {Gives the absolute value of each element.}
        description {Gives a tensor of the shape and the dtype of TENSOR with the absolute value of each element.}
        returns {A tensor.}
        example {ztcl::tensor abs [ztcl::tensor of {-1 0 2} -dtype f64]} {tensor f64 3 {1.0 0.0 2.0}}
        error {ztcl::tensor abs x} {not a tensor} {ZTCL TENSOR}
    }

    subcommand exp {
        synopsis {ztcl::tensor exp TENSOR}
        summary {Gives e to the power of each element.}
        description {Gives a tensor of the shape and the dtype of TENSOR with e to the power of each element. It needs a float dtype. A NaN result is the plain NaN. In a build that links libc, `exp`, `log`, `sin`, and `cos` are the functions of the libm of the host, as in `expr`.}
        returns {A tensor.}
        example {ztcl::tensor exp [ztcl::tensor of {-1 0 2} -dtype f64]} {tensor f64 3 {0.36787944117144233 1.0 7.38905609893065}}
        error {ztcl::tensor exp [ztcl::tensor ones 2 i32]} {tensor exp: the operation needs a float dtype} {ZTCL TENSOR}
    }

    subcommand log {
        synopsis {ztcl::tensor log TENSOR}
        summary {Gives the natural logarithm of each element.}
        description {Gives a tensor of the shape and the dtype of TENSOR with the natural logarithm of each element. It needs a float dtype. A NaN result is the plain NaN. In a build that links libc, `exp`, `log`, `sin`, and `cos` are the functions of the libm of the host, as in `expr`.}
        returns {A tensor.}
        example {ztcl::tensor log [ztcl::tensor of {-1 0 2} -dtype f64]} {tensor f64 3 {NaN -Inf 0.6931471805599453}}
        error {ztcl::tensor log [ztcl::tensor ones 2 i32]} {tensor log: the operation needs a float dtype} {ZTCL TENSOR}
    }

    subcommand sqrt {
        synopsis {ztcl::tensor sqrt TENSOR}
        summary {Gives the square root of each element.}
        description {Gives a tensor of the shape and the dtype of TENSOR with the square root of each element. It needs a float dtype. A NaN result is the plain NaN. In a build that links libc, `exp`, `log`, `sin`, and `cos` are the functions of the libm of the host, as in `expr`.}
        returns {A tensor.}
        example {ztcl::tensor sqrt [ztcl::tensor of {-1 0 2} -dtype f64]} {tensor f64 3 {NaN 0.0 1.4142135623730951}}
        error {ztcl::tensor sqrt [ztcl::tensor ones 2 i32]} {tensor sqrt: the operation needs a float dtype} {ZTCL TENSOR}
    }

    subcommand tanh {
        synopsis {ztcl::tensor tanh TENSOR}
        summary {Gives the hyperbolic tangent of each element.}
        description {Gives a tensor of the shape and the dtype of TENSOR with the hyperbolic tangent of each element. It needs a float dtype. A NaN result is the plain NaN. In a build that links libc, `exp`, `log`, `sin`, and `cos` are the functions of the libm of the host, as in `expr`.}
        returns {A tensor.}
        example {ztcl::tensor tanh [ztcl::tensor of {-1 0 2} -dtype f64]} {tensor f64 3 {-0.7615941559557649 0.0 0.9640275800758169}}
        error {ztcl::tensor tanh [ztcl::tensor ones 2 i32]} {tensor tanh: the operation needs a float dtype} {ZTCL TENSOR}
    }

    subcommand sigmoid {
        synopsis {ztcl::tensor sigmoid TENSOR}
        summary {Gives 1 / (1 + exp(-x)) for each element.}
        description {Gives a tensor of the shape and the dtype of TENSOR with 1 / (1 + exp(-x)) of each element. It needs a float dtype. A NaN result is the plain NaN. In a build that links libc, `exp`, `log`, `sin`, and `cos` are the functions of the libm of the host, as in `expr`.}
        returns {A tensor.}
        example {ztcl::tensor sigmoid [ztcl::tensor of {-1 0 2} -dtype f64]} {tensor f64 3 {0.2689414213699951 0.5 0.8807970779778823}}
        error {ztcl::tensor sigmoid [ztcl::tensor ones 2 i32]} {tensor sigmoid: the operation needs a float dtype} {ZTCL TENSOR}
    }

    subcommand relu {
        synopsis {ztcl::tensor relu TENSOR}
        summary {Gives the element, or 0 for an element below 0 for each element.}
        description {Gives a tensor of the shape and the dtype of TENSOR with the element, or 0 for an element below 0 of each element.}
        returns {A tensor.}
        example {ztcl::tensor relu [ztcl::tensor of {-1 0 2} -dtype f64]} {tensor f64 3 {0.0 0.0 2.0}}
        error {ztcl::tensor relu x} {not a tensor} {ZTCL TENSOR}
    }

    subcommand step {
        synopsis {ztcl::tensor step TENSOR}
        summary {Gives 1 for an element above 0, else 0 for each element.}
        description {Gives a tensor of the shape and the dtype of TENSOR with 1 for an element above 0, else 0 of each element.}
        returns {A tensor.}
        example {ztcl::tensor step [ztcl::tensor of {-1 0 2} -dtype f64]} {tensor f64 3 {0.0 0.0 1.0}}
        error {ztcl::tensor step x} {not a tensor} {ZTCL TENSOR}
    }

    subcommand square {
        synopsis {ztcl::tensor square TENSOR}
        summary {Gives the square of each element.}
        description {Gives a tensor of the shape and the dtype of TENSOR with the square of each element.}
        returns {A tensor.}
        example {ztcl::tensor square [ztcl::tensor of {-1 0 2} -dtype f64]} {tensor f64 3 {1.0 0.0 4.0}}
        error {ztcl::tensor square x} {not a tensor} {ZTCL TENSOR}
    }

    subcommand sign {
        synopsis {ztcl::tensor sign TENSOR}
        summary {Gives 1, -1, or 0 by the sign for each element.}
        description {Gives a tensor of the shape and the dtype of TENSOR with 1, -1, or 0 by the sign of each element.}
        returns {A tensor.}
        example {ztcl::tensor sign [ztcl::tensor of {-1 0 2} -dtype f64]} {tensor f64 3 {-1.0 0.0 1.0}}
        error {ztcl::tensor sign x} {not a tensor} {ZTCL TENSOR}
    }

    subcommand sin {
        synopsis {ztcl::tensor sin TENSOR}
        summary {Gives the sine of each element.}
        description {Gives a tensor of the shape and the dtype of TENSOR with the sine of each element. It needs a float dtype. A NaN result is the plain NaN. In a build that links libc, `exp`, `log`, `sin`, and `cos` are the functions of the libm of the host, as in `expr`.}
        returns {A tensor.}
        example {ztcl::tensor sin [ztcl::tensor of {-1 0 2} -dtype f64]} {tensor f64 3 {-0.8414709848078965 0.0 0.9092974268256817}}
        error {ztcl::tensor sin [ztcl::tensor ones 2 i32]} {tensor sin: the operation needs a float dtype} {ZTCL TENSOR}
    }

    subcommand cos {
        synopsis {ztcl::tensor cos TENSOR}
        summary {Gives the cosine of each element.}
        description {Gives a tensor of the shape and the dtype of TENSOR with the cosine of each element. It needs a float dtype. A NaN result is the plain NaN. In a build that links libc, `exp`, `log`, `sin`, and `cos` are the functions of the libm of the host, as in `expr`.}
        returns {A tensor.}
        example {ztcl::tensor cos [ztcl::tensor of {-1 0 2} -dtype f64]} {tensor f64 3 {0.5403023058681398 1.0 -0.4161468365471424}}
        error {ztcl::tensor cos [ztcl::tensor ones 2 i32]} {tensor cos: the operation needs a float dtype} {ZTCL TENSOR}
    }

    subcommand recip {
        synopsis {ztcl::tensor recip TENSOR}
        summary {Gives 1 / x for each element.}
        description {Gives a tensor of the shape and the dtype of TENSOR with 1 / x of each element. It needs a float dtype. A NaN result is the plain NaN. In a build that links libc, `exp`, `log`, `sin`, and `cos` are the functions of the libm of the host, as in `expr`.}
        returns {A tensor.}
        example {ztcl::tensor recip [ztcl::tensor of {-1 0 2} -dtype f64]} {tensor f64 3 {-1.0 Inf 0.5}}
        error {ztcl::tensor recip [ztcl::tensor ones 2 i32]} {tensor recip: the operation needs a float dtype} {ZTCL TENSOR}
    }

    subcommand sum {
        synopsis {ztcl::tensor sum TENSOR ?-axis N? ?-keepdims? ?-fast?}
        summary {Gives the sum of a tensor or of one axis.}
        description {Gives the sum of all elements, or along the axis N with `-axis`. A negative N counts from the end. With `-keepdims`, the reduced axis stays with the size 1. A float sum goes from the first element to the last in an f64 accumulator. An i32 sum wraps, and an i32 mean goes toward zero. `-fast` adds all elements in 16 lanes and then a fixed tree: the order is fixed, so the bits are the same in each build, but they can differ from the plain sum in the last place.}
        returns {A tensor.}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor sum $a} {tensor f32 {} 21.0}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor sum $a -axis 1} {tensor f32 2 {6.0 15.0}}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor sum $a -axis 0 -keepdims} {tensor f32 {1 3} {5.0 7.0 9.0}}
        example {ztcl::tensor sum [ztcl::tensor of {1 2 3} -dtype f64] -fast} {tensor f64 {} 6.0}
        error {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor sum $a -axis 2} {tensor sum: axis is outside the rank 2} {ZTCL TENSOR}
        option -axis {
            type {integer}
            summary {Gives the sum along that axis.}
        }
        option -keepdims {
            type {flag}
            summary {Keeps the reduced axis with the size 1.}
        }
        option -fast {
            type {flag}
            summary {Adds the elements in 16 lanes and then a fixed tree.}
        }
    }

    subcommand mean {
        synopsis {ztcl::tensor mean TENSOR ?-axis N? ?-keepdims?}
        summary {Gives the mean of a tensor or of one axis.}
        description {Gives the mean of all elements, or along the axis N with `-axis`. A negative N counts from the end. With `-keepdims`, the reduced axis stays with the size 1. A float sum goes from the first element to the last in an f64 accumulator. An i32 sum wraps, and an i32 mean goes toward zero.}
        returns {A tensor.}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor mean $a} {tensor f32 {} 3.5}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor mean $a -axis 1} {tensor f32 2 {2.0 5.0}}
        error {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor mean $a -axis 2} {tensor mean: axis is outside the rank 2} {ZTCL TENSOR}
        option -axis {
            type {integer}
            summary {Gives the mean along that axis.}
        }
        option -keepdims {
            type {flag}
            summary {Keeps the reduced axis with the size 1.}
        }
    }

    subcommand max {
        synopsis {ztcl::tensor max TENSOR ?-axis N? ?-keepdims?}
        summary {Gives the largest element of a tensor or of one axis.}
        description {Gives the largest element of all elements, or along the axis N with `-axis`. A negative N counts from the end. With `-keepdims`, the reduced axis stays with the size 1. The first of equal elements wins, and an empty axis is an error.}
        returns {A tensor.}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor max $a} {tensor f32 {} 6.0}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor max $a -axis 1} {tensor f32 2 {3.0 6.0}}
        error {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor max $a -axis 2} {tensor max: axis is outside the rank 2} {ZTCL TENSOR}
        option -axis {
            type {integer}
            summary {Gives the largest element along that axis.}
        }
        option -keepdims {
            type {flag}
            summary {Keeps the reduced axis with the size 1.}
        }
    }

    subcommand min {
        synopsis {ztcl::tensor min TENSOR ?-axis N? ?-keepdims?}
        summary {Gives the smallest element of a tensor or of one axis.}
        description {Gives the smallest element of all elements, or along the axis N with `-axis`. A negative N counts from the end. With `-keepdims`, the reduced axis stays with the size 1. The first of equal elements wins, and an empty axis is an error.}
        returns {A tensor.}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor min $a} {tensor f32 {} 1.0}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor min $a -axis 1} {tensor f32 2 {1.0 4.0}}
        error {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor min $a -axis 2} {tensor min: axis is outside the rank 2} {ZTCL TENSOR}
        option -axis {
            type {integer}
            summary {Gives the smallest element along that axis.}
        }
        option -keepdims {
            type {flag}
            summary {Keeps the reduced axis with the size 1.}
        }
    }

    subcommand argmax {
        synopsis {ztcl::tensor argmax TENSOR ?-axis N? ?-keepdims?}
        summary {Gives the index of the largest element of a tensor or of one axis.}
        description {Gives the index of the largest element of all elements, or along the axis N with `-axis`. A negative N counts from the end. With `-keepdims`, the reduced axis stays with the size 1. The result is i32, and the first of equal elements wins.}
        returns {A tensor.}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor argmax $a} {tensor i32 {} 5}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor argmax $a -axis 1} {tensor i32 2 {2 2}}
        error {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor argmax $a -axis 2} {tensor argmax: axis is outside the rank 2} {ZTCL TENSOR}
        option -axis {
            type {integer}
            summary {Gives the index along that axis.}
        }
        option -keepdims {
            type {flag}
            summary {Keeps the reduced axis with the size 1.}
        }
    }

    subcommand prod {
        synopsis {ztcl::tensor prod TENSOR ?-axis N? ?-keepdims?}
        summary {Gives the product of a tensor or of one axis.}
        description {Gives the product of all elements, or along the axis N with `-axis`. A negative N counts from the end. With `-keepdims`, the reduced axis stays with the size 1.}
        returns {A tensor.}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor prod $a} {tensor f32 {} 720.0}
        example {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor prod $a -axis 1} {tensor f32 2 {6.0 120.0}}
        error {set a [ztcl::tensor of {{1 2 3} {4 5 6}}]; ztcl::tensor prod $a -axis 2} {tensor prod: axis is outside the rank 2} {ZTCL TENSOR}
        option -axis {
            type {integer}
            summary {Gives the product along that axis.}
        }
        option -keepdims {
            type {flag}
            summary {Keeps the reduced axis with the size 1.}
        }
    }

    subcommand tmatmul {
        synopsis {ztcl::tensor tmatmul A B}
        summary {Multiplies the transpose of a matrix by a matrix, with no transposed copy.}
        description {Gives the transpose of A (n by m) times B (n by k), an m by k matrix, with the bits of `matmul [transpose A] B`. It is the gradient of the weight of `matmul` and of `linear`. With `--tensor-threads`, the output rows go to several threads, and the bits and the compute units do not depend on the count of threads. An operand can be a batch of matrices (rank 3): two batches need one batch size, and a matrix goes with each matrix of the batch. The result is a batch.}
        returns {A tensor.}
        cost {One multiply-add for each product, as `matmul`.}
        example {ztcl::tensor tmatmul [ztcl::tensor of {{1 2} {3 4}}] [ztcl::tensor of {{1 0} {0 1}}]} {tensor f32 {2 2} {1.0 3.0 2.0 4.0}}
        error {ztcl::tensor tmatmul [ztcl::tensor zeros {2 3}] [ztcl::tensor zeros {3 3}]} {tensor tmatmul: the shapes {2 3} and {3 3} do not match} {ZTCL TENSOR}
    }

    subcommand ungather {
        synopsis {ztcl::tensor ungather G INDEX N}
        summary {Adds rows into a zero tensor at a list of row numbers.}
        description {Gives a tensor of N rows, with the other axes of G. Row r is the sum of the rows i of G with INDEX[i] equal to r, added in the order of INDEX, and a row with no index is zero. It is the adjoint of `gather`: the gradient of the rows of an embedding table. INDEX has one row number for each row of G.}
        returns {A tensor.}
        example {ztcl::tensor ungather [ztcl::tensor of {{1 2} {3 4} {5 6}}] {2 0 2} 3} {tensor f32 {3 2} {3.0 4.0 0.0 0.0 6.0 8.0}}
        error {ztcl::tensor ungather [ztcl::tensor of {{1 2}}] {4} 4} {tensor ungather: row 4 is outside 0..3} {ZTCL TENSOR}
    }

    subcommand scatter {
        synopsis {ztcl::tensor scatter TENSOR INDEX ROWS}
        summary {Gives a copy of a tensor with some rows replaced.}
        description {Gives a copy of TENSOR with row INDEX[i] set to row i of ROWS, in the order of INDEX, so the last of two equal row numbers wins. ROWS has one row for each element of INDEX and the other axes of TENSOR. With `gather`, it updates only the rows of an embedding that a step of training reads.}
        returns {A tensor.}
        example {ztcl::tensor scatter [ztcl::tensor zeros {3 2}] {2 0} [ztcl::tensor of {{1 2} {3 4}}]} {tensor f32 {3 2} {3.0 4.0 0.0 0.0 1.0 2.0}}
        error {ztcl::tensor scatter [ztcl::tensor zeros {3 2}] {3} [ztcl::tensor of {{1 2}}]} {tensor scatter: row 3 is outside 0..2} {ZTCL TENSOR}
    }

    subcommand window {
        synopsis {ztcl::tensor window X W}
        summary {Puts each run of W rows of a matrix side by side.}
        description {Gives a matrix of n - W + 1 rows for the matrix X of n rows: row r has the rows r to r + W - 1 of X side by side, so it has W times the columns of X. A convolution of width W over the rows of X is `matmul [window X W] K`, with the W blocks of rows of K for the W shifts. For a result of n rows, put zero rows around X first.}
        returns {A tensor.}
        example {ztcl::tensor window [ztcl::tensor of {{1 2} {3 4} {5 6}}] 2} {tensor f32 {2 4} {1.0 2.0 3.0 4.0 3.0 4.0 5.0 6.0}}
        error {ztcl::tensor window [ztcl::tensor zeros {2 2}] 3} {tensor window: the width 3 is outside 1..2} {ZTCL TENSOR}
    }

    subcommand unwindow {
        synopsis {ztcl::tensor unwindow G W}
        summary {Adds the parts of each row back to the rows of a window.}
        description {The adjoint of `window`: G has n - W + 1 rows of W parts, and the result has n rows. Part j of row r adds to row r + j, for r in rising order and then j. It is the gradient of the input of `window`.}
        returns {A tensor.}
        example {ztcl::tensor unwindow [ztcl::tensor of {{1 2 3 4} {5 6 7 8}}] 2} {tensor f32 {3 2} {1.0 2.0 8.0 10.0 7.0 8.0}}
        error {ztcl::tensor unwindow [ztcl::tensor zeros {2 5}] 2} {tensor unwindow: the width 2 does not divide the 5 columns} {ZTCL TENSOR}
    }

    subcommand tape {
        synopsis {ztcl::tensor tape}
        summary {Makes a tape of reverse-mode automatic differentiation.}
        description {
            Makes a tape and gives its command name. Each op of the tape computes its value with the tensor commands and records a node, an integer. `$t backward NODE` then gives each node the gradient of NODE with respect to it. A rule adds the gradient of each input in the order of the inputs, and the nodes go from the last to the first, so the bits of each gradient are the same in each build, with each count of threads. The tape counts against the memory limit of the interpreter, as each tensor does. Use one tape for each step of training, and destroy it after the step.

            The methods of a tape t:

            - `$t param VALUE` and `$t const VALUE`: a leaf node. A param gets a gradient, and a const does not. A const can be a plain number.
            - `$t params DICT` and `$t grads DICT`: a param node for each value of a dict, and the gradient of each node of a dict of nodes.
            - `$t value NODE`, `$t grad NODE`: the value of a node, and its gradient after `backward` (zeros when no path reaches it).
            - `$t backward NODE ?SEED?`: computes the gradients. NODE has one element, or SEED is its gradient.
            - `$t size`, `$t destroy`: the count of nodes, and the end of the tape. A destroyed tape frees its values, and a later `tape` can give its name again, so a loop of many steps makes no new command.
            - The ops, each with the arguments of the tensor command of the same name and nodes in place of tensors: `add`, `sub`, `mul`, `div` (with broadcast), `neg`, `matmul`, `linear`, `tmatmul`, `relu`, `tanh`, `sigmoid`, `exp`, `log`, `sqrt`, `square`, `sum` and `mean` (`-axis N`, `-keepdims`), `reshape`, `transpose`, `rows`, `concat`, `window`, `gather`, `pick`, `softmax`, `logsoftmax`, `layernorm`, and `l2norm`.
            - `$t gelu X`: the gelu of the form with tanh, 0.5 x (1 + tanh(sqrt(2 / pi) (x + 0.044715 x^3))).
            - `$t cosine A B`: the cosine of each pair of rows. `$t mse A B`: the mean of the squares of A - B.
            - `$t xent Z LABELS ?-weights W?`: the cross-entropy of the softmax of each row of Z with the class of LABELS, a scalar: the mean over the rows, or the sum of the losses times the weights W over the sum of W. One node does the softmax and the pick, so its gradient is (softmax(Z) - onehot) w / sum(w).
            - `$t causal Q K V ?-spans LENGTHS?`: the causal self-attention of one head, softmax(Q K^T / sqrt(d) + M) V, with Q and K each n by d and V with n rows. M is 0 on and below the diagonal and -Inf above it, so row i reads only the rows 0 to i of K and V. With -spans, the rows are cut into spans of those lengths, and row i reads only the rows of its own span up to i: a batch of examples, stacked, is one node. On the CPU the op records one node of the command `causal`, whose backward is `causalgrad`, with the same bits as the steps. On a GPU with a kernel for the shapes it records one node of `causal` too, within its bounds. Elsewhere it records nodes of `linear`, `mul`, `add`, `softmax`, and `matmul` for each span.
            - `$t infonce Q K ?-tau T?`: the contrastive loss with in-batch negatives: row i of K is the pair of row i of Q, and each other row of K is a negative. It is `xent` of Q K^T / T with the labels 0 to n - 1. The default T is 0.07.
        }
        returns {The command name of the tape.}
        example {set t [ztcl::tensor tape]; set w [$t param [ztcl::tensor of {1.0 2.0}]]; $t backward [$t sum [$t square $w]]; $t grad $w} {tensor f32 2 {2.0 4.0}}
        example {set t [ztcl::tensor tape]; set z [$t param [ztcl::tensor of {{0 0}}]]; $t value [$t xent $z {1}]} {tensor f32 {} 0.6931472}
        example {set t [ztcl::tensor tape]; set q [$t param [ztcl::tensor of {{1 0} {0 1}}]]; $t value [$t causal $q $q $q]} {tensor f32 {2 2} {1.0 0.0 0.33023846 0.66976154}}
        error {set t [ztcl::tensor tape]; $t relu 7} {tape: "7" is not a node of the tape} {ZTCL TENSOR}
    }

    subcommand graph {
        synopsis {ztcl::tensor graph PARAMS BODY}
        summary {Makes a command that runs a step of work on the GPU again with no Tcl for each kernel.}
        description {
            Gives the name of a command G. `$G run ARG ...` runs the lambda {PARAMS BODY} with the arguments, in the namespace of the caller of `graph`, and gives its result. `$G captures` gives the count of captures, and `$G destroy` frees the command.

            On CUDA, the first run captures the work of BODY on the GPU (`gpu graph`) in place of running it, with a copy of each tensor of the GPU of the arguments in place of the tensor, then launches the capture and gives a copy of its result. A later run copies the tensors of its arguments into those copies, launches the capture again, and gives a copy of the result, so no Tcl runs for each kernel. The bits are those of a run of BODY. A run walks each argument as a tree of lists: each tensor of the GPU is an input, and each other leaf is a constant of the capture. When a constant, the count of the tensors, or a shape changes, the run captures again. So a value that changes from step to step, such as the step of an optimizer or a learning rate, is a tensor of the GPU: `update` and `adam` take them as tensors. BODY must not read a tensor of the GPU on the host, such as with `item`, and gives its tensors in its result.

            On the CPU, on Metal, and with no tensor of the GPU in the arguments, each run runs BODY.
        }
        returns {The name of a command.}
        example {set g [ztcl::tensor graph {a b} {ztcl::tensor add $a $b}]; set r [$g run [ztcl::tensor of {1 2}] [ztcl::tensor of {3 4}]]; $g destroy; set r} {tensor f32 2 {4.0 6.0}}
        error {ztcl::tensor graph {a b}} {wrong # args: should be "ztcl::tensor graph params body"} {TCL WRONGARGS}
    }

    subcommand adam {
        synopsis {ztcl::tensor adam P G M V STEP ?-lr LR? ?-beta1 B1? ?-beta2 B2? ?-eps EPS? ?-decay WD?}
        summary {Does one step of Adam on one parameter tensor.}
        description {Gives the list {P M V} after one step of Adam with the gradient G, the first moment M, the second moment V, and the step number STEP (1 for the first step). Each element is computed in f64: M = B1 M + (1 - B1) G and V = B2 V + (1 - B2) G G, each rounded to the dtype, then P = P - LR WD P - LR (M c1) / (sqrt(V c2) + EPS), with the bias corrections c1 = 1 / (1 - B1^STEP) and c2 = 1 / (1 - B2^STEP). With -decay, it is AdamW. The defaults are LR 0.001, B1 0.9, B2 0.999, EPS 1e-8, and WD 0. The four tensors need one float dtype and one shape. STEP and LR can each be a tensor of one element: the command reads its value, and in a capture of `gpu graph` the kernel reads it on the GPU in each launch, with a STEP of dtype i32 and the same bits.}
        returns {A list of three tensors.}
        example {lindex [ztcl::tensor adam [ztcl::tensor of {1.0 2.0}] [ztcl::tensor of {0.5 -0.5}] [ztcl::tensor zeros 2] [ztcl::tensor zeros 2] 1 -lr 0.1] 0} {tensor f32 2 {0.9 2.1}}
        error {ztcl::tensor adam [ztcl::tensor of {1 2}] [ztcl::tensor of {1 2}] [ztcl::tensor of {1 2}] [ztcl::tensor of {1 2}] 0} {tensor adam: the step 0 is below 1} {ZTCL TENSOR}
        option -lr {
            type {number}
            summary {Sets the learning rate.}
        }
        option -beta1 {
            type {number}
            summary {Sets the decay rate of the first moment.}
        }
        option -beta2 {
            type {number}
            summary {Sets the decay rate of the second moment.}
        }
        option -eps {
            type {number}
            summary {Sets the small number that goes in the divisor.}
        }
        option -decay {
            type {number}
            summary {Sets the weight decay, which makes the step AdamW.}
        }
    }

    subcommand sgd {
        synopsis {ztcl::tensor sgd P G M ?-lr LR? ?-momentum MU? ?-decay WD? ?-nesterov BOOL?}
        summary {Does one step of SGD with momentum on one parameter tensor.}
        description {Gives the list {P M} after one step with the gradient G and the momentum buffer M. Each element is computed in f64: d = G + WD P, M = MU M + d rounded to the dtype, and P = P - LR M, or P - LR (d + MU M) with -nesterov 1. The defaults are LR 0.01, MU 0, and WD 0.}
        returns {A list of two tensors.}
        example {lindex [ztcl::tensor sgd [ztcl::tensor of {1.0 2.0}] [ztcl::tensor of {0.5 -0.5}] [ztcl::tensor zeros 2] -lr 0.1] 0} {tensor f32 2 {0.95 2.05}}
        error {ztcl::tensor sgd [ztcl::tensor of {1 2}] [ztcl::tensor of {1 2}] [ztcl::tensor of {1 2}] -rate 1} {tensor sgd: unknown option "-rate"} {ZTCL TENSOR}
        option -lr {
            type {number}
            summary {Sets the learning rate.}
        }
        option -momentum {
            type {number}
            summary {Sets the momentum factor.}
        }
        option -decay {
            type {number}
            summary {Sets the weight decay.}
        }
        option -nesterov {
            type {boolean}
            summary {Makes the step a Nesterov step.}
        }
    }

    subcommand optimizer {
        synopsis {ztcl::tensor optimizer KIND ?OPTION VALUE ...?}
        summary {Makes the state of an optimizer for `update`.}
        description {Gives a dict with the kind, the options, the step, and the state of each parameter. KIND is `sgd` (options -lr, -momentum, -decay, -nesterov), `adam`, or `adamw` (options -lr, -beta1, -beta2, -eps, -decay). Each kind also has -clip: the largest norm of the gradients of a step, or 0 for no clip. For `adam`, -decay adds WD P to the gradient (L2), and for `adamw` it is the decoupled decay, 0.01 by default. A script can change an option between two steps, for example `dict set opt opts -lr 0.001`.}
        returns {A dict.}
        example {dict get [ztcl::tensor optimizer adam -lr 0.01] opts} {-lr 0.01 -beta1 0.9 -beta2 0.999 -eps 1e-8 -decay 0.0 -clip 0}
        error {ztcl::tensor optimizer rmsprop} {tensor optimizer: unknown kind "rmsprop": must be adam, adamw, or sgd} {ZTCL TENSOR}
    }

    subcommand update {
        synopsis {ztcl::tensor update OPT PARAMS GRADS}
        summary {Does one step of an optimizer on a dict of parameters.}
        description {Steps each tensor of the dict PARAMS with its gradient in the dict GRADS, in the order of PARAMS, with `adam` or `sgd`, and gives the list {OPT PARAMS} with the new state and the new values. OPT comes from `optimizer` or from the update before. A parameter with no gradient stays as it is. With -clip, the gradients first go through `clip`. The step of OPT is a number, or an i32 tensor of one element on the GPU, such as `[ztcl::tensor to gpu [ztcl::tensor of {0} -dtype i32]]`, which counts on the GPU, for a step in a `graph`.}
        returns {A list of the state and a dict.}
        example {set o [ztcl::tensor optimizer sgd -lr 0.5]; lassign [ztcl::tensor update $o [dict create w [ztcl::tensor of {1.0 2.0}]] [dict create w [ztcl::tensor of {1.0 1.0}]]] o p; dict get $p w} {tensor f32 2 {0.5 1.5}}
        error {ztcl::tensor update} {wrong # args: should be "ztcl::tensor update opt params grads"} {TCL WRONGARGS}
    }

    subcommand clip {
        synopsis {ztcl::tensor clip GRADS MAXNORM}
        summary {Scales a dict of gradients to a largest norm.}
        description {Gives the list {GRADS NORM}. NORM is the L2 norm of all the tensors of the dict GRADS: the sum of the squares of each tensor, then the sum of the tensors in the order of the dict. When NORM is above MAXNORM, each tensor is times MAXNORM / NORM. In a capture of `gpu graph`, the sums stay on the GPU with the same bits, and NORM is a tensor of one element.}
        returns {A list of a dict and a number, or a dict and a tensor in a capture.}
        example {lindex [ztcl::tensor clip [dict create a [ztcl::tensor of {3.0 4.0}]] 1.0] 1} 5.0
        error {ztcl::tensor clip} {wrong # args: should be "ztcl::tensor clip grads maxnorm"} {TCL WRONGARGS}
    }

    subcommand init {
        synopsis {ztcl::tensor init KIND SHAPE ?-seed N? ?-dtype DTYPE? ?-fanin N? ?-fanout N? ?-std S?}
        summary {Makes the start values of a weight from a seed.}
        description {Gives a random tensor of SHAPE from the generator of `randn` and `rand` with the seed N (0 by default). KIND `he` is normal with the standard deviation sqrt(2 / fanin), `glorot` is uniform in +-sqrt(6 / (fanin + fanout)), and `normal` is normal with the standard deviation S (0.02 by default). The fanin is the first axis of SHAPE and the fanout the last, the layout of the weight of `matmul X W`.}
        returns {A tensor.}
        example {ztcl::tensor shape [ztcl::tensor init he {64 32} -seed 7]} {64 32}
        error {ztcl::tensor init xavier {2 2}} {tensor init: unknown kind "xavier": must be glorot, he, or normal} {ZTCL TENSOR}
        option -seed {
            type {integer}
            summary {Sets the seed of the generator.}
        }
        option -dtype {
            type {f32, f64, or i32}
            summary {Sets the type of the elements.}
        }
        option -fanin {
            type {integer}
            summary {Sets the fan-in.}
        }
        option -fanout {
            type {integer}
            summary {Sets the fan-out.}
        }
        option -std {
            type {number}
            summary {Sets the standard deviation of KIND `normal`.}
        }
    }

    subcommand to {
        synopsis {ztcl::tensor to DEVICE TENSOR}
        summary {Gives a tensor on the CPU or on the GPU.}
        description {Gives TENSOR on DEVICE: `cpu`, `gpu`, or `auto`. A tensor that is already on DEVICE comes back with no copy. `auto` is `gpu` when the capability `gpu` is on and a GPU is usable, else `cpu`, so a script with `auto` runs on each host. `gpu` needs the capability `gpu`, a build with `-Dgpu=true`, and a GPU: else it gives an error with the reason. A tensor on the GPU keeps the dtype, the shape, and the bits. docs/modules/tensor.md lists the commands that run on the GPU.}
        returns {A tensor.}
        cost {One copy for each element when the tensor moves.}
        example {ztcl::tensor to cpu [ztcl::tensor of {1 2}]} {tensor f32 2 {1.0 2.0}}
        example {ztcl::tensor device [ztcl::tensor to auto [ztcl::tensor of {1 2}]]} cpu
        error {ztcl::tensor to gpu [ztcl::tensor of {1 2}]} {tensor to: the capability gpu is off} {ZTCL TENSOR}
        error {ztcl::tensor to tpu [ztcl::tensor of {1 2}]} {tensor to: unknown device "tpu": must be cpu, gpu, or auto} {ZTCL TENSOR}
    }

    subcommand device {
        synopsis {ztcl::tensor device ?TENSOR?}
        summary {Gives the device of a tensor, or the device of `to auto`.}
        description {Gives `cpu` or `gpu`: the device of the elements of TENSOR. With no argument, it gives the device that `to auto` uses.}
        returns {The text `cpu` or `gpu`.}
        example {ztcl::tensor device [ztcl::tensor of {1 2}]} cpu
        example {ztcl::tensor device} cpu
        error {ztcl::tensor device a b} {wrong # args: should be "ztcl::tensor device ?tensor?"} {TCL WRONGARGS}
    }

    subcommand gpu {
        synopsis {ztcl::tensor gpu available|info|configure|sync|stats ?ARG ...?}
        summary {Gives the facts and the settings of the GPU backend.}
        description {`available` gives 1 when a GPU is usable, else 0. `info` gives a dict: `available`, then `backend` (`Metal` or `CUDA`), `name`, `cc` (the compute capability of CUDA, or the Apple family of Metal such as `apple7`), `sms`, `memory` (the bytes of the device), `driver`, `limit` (the GPU memory limit of the interpreter), and `matmul`, or `reason` when there is no GPU. `configure ?-matmul fp32|fma|bf16|fp16? ?-memory BYTES?` sets the precision of each `matmul`, `linear`, and `tmatmul` of f32 tensors on the GPU and lowers the GPU memory limit. With no option it gives the settings. `fp32` has the bits of the CPU, `fma` uses fused multiply-adds, and `bf16` and `fp16` round the inputs and use the tensor cores with an f32 sum. `sync` waits for the kernels of the interpreter. `stats` gives a dict of the counts: `tensors`, `bytes`, `cached`, `peak`, `launches`, and `copies`. `graph` has the steps of `ztcl::tensor graph` on CUDA: `graph supported` gives 1 when the driver has graphs; `graph begin ?TENSOR ...?` starts a capture of the work of the GPU and gives its id, with each TENSOR kept for the graph; `graph end` ends it and gives the id, or fails when the script read a tensor of the GPU on the host; `graph abort` ends it with no graph; `graph launch ID` runs the graph again; `graph free ID` frees it; `graph clone TENSOR` gives a copy on the GPU; `graph write DST SRC` copies SRC into the elements of DST, of the same dtype and shape; `graph capturing` gives 1 during a capture; and `graph kind VALUE` gives `gpu`, `cpu`, or an empty string, with no copy from the GPU. During a capture, a kernel does not run, an upload is a constant of the graph, and a read on the host fails. The command exists only with the capability `gpu`.}
        capability gpu
        flags {--allow gpu}
        returns {A number, a dict, or an empty string.}
        example {dict exists [ztcl::tensor gpu info] available} 1
        error {ztcl::tensor gpu bogus} {ztcl::tensor gpu: unknown subcommand "bogus": must be available, configure, graph, info, stats, or sync} {ZTCL TENSOR}
    }
}
