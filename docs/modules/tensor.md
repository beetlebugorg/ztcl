# Module ztcl::tensor

`ztcl::tensor` has the commands on the tensor value of ztcl. A tensor is a typed buffer of numbers with a shape: the dtype is `f32`, `f64`, or `i32`, the shape has at most 8 dimensions, and the elements are in row-major order. A tensor is a kind of value of the interpreter, as a list is, so a command gets the buffer of its argument with no conversion.

```tcl
package require ztcl::tensor
set a [ztcl::tensor of {{1 2 3} {4 5 6}}]
puts $a                                  ;# tensor f32 {2 3} {1.0 2.0 3.0 4.0 5.0 6.0}
puts [ztcl::tensor matmul $a [ztcl::tensor transpose $a]]
                                         ;# tensor f32 {2 2} {14.0 32.0 32.0 77.0}
puts [ztcl::tensor flat [ztcl::tensor sum $a -axis 0]]   ;# 5.0 7.0 9.0
```

The module needs no capability. It is in each native build, and not in the WebAssembly builds. Each subcommand is also the command `ztcl::tensor::NAME`, such as `ztcl::tensor::add`.

## The value

- **The string form** is the list `tensor DTYPE SHAPE VALUES`, for example `tensor f32 {2 2} {1.0 2.5 -3.0 0.1}`. Each element is the shortest decimal text that reads back to the same number of its dtype, in the format of a Tcl double. An f32 element has the shortest digits of the f32, so `0.1` stays `0.1`. A NaN with a sign bit or a payload is `NaN(0xBITS)`. So the string form reads back to the same bits, and two tensors with the same bits have the same string form.
- **Value semantics.** No command changes a tensor that it gets. A command that computes gives a new tensor. `reshape` gives a tensor that shares the elements of its argument, because the elements never change.
- **A string is a tensor.** Each command reads an argument that is not a tensor value from its string form, so `tensor f32 {2} {1 2}` in a script is a tensor. The read pays one compute unit for each 64 elements, and a variable keeps the string. Keep the result of a command in a variable to keep the tensor value.
- **Threads and isolation.** `thread::send`, the pools, and the shared variables copy the buffer of a tensor. An isolated thread (`-isolation process`) gets the dtype, the shape, and the bytes in its protocol, with a check of the byte count. A WebAssembly thread gets the string form.
- **Limits.** The elements are in the heap of the interpreter, so the memory limit counts them. Each command charges the compute limit before the kernel runs: one compute unit for each 512 element operations, and n * m * k multiply-adds for a matmul of n by m and m by k. The count depends only on the shapes, so it is the same with and without the JIT and in each build. A shape whose count of elements or bytes overflows gives an error. Each index of `pick`, `unpick`, `onehot`, `gather`, `slice`, and `rows` is checked before a kernel reads or writes.

## Synopsis

```tcl
package require ztcl::tensor
ztcl::tensor of LIST ?-dtype DTYPE? ?-shape SHAPE?
ztcl::tensor full SHAPE VALUE ?DTYPE?
ztcl::tensor zeros|ones SHAPE ?DTYPE?
ztcl::tensor scalar VALUE ?DTYPE?
ztcl::tensor arange N ?DTYPE?
ztcl::tensor rand SHAPE ?-seed N? ?-dtype DTYPE? ?-lo A? ?-hi B?
ztcl::tensor randn SHAPE ?-seed N? ?-dtype DTYPE? ?-mean M? ?-std S?
ztcl::tensor perm N SEED
ztcl::tensor frombytes BYTES SHAPE ?SCALE? ?DTYPE?
ztcl::tensor raw DTYPE SHAPE BYTES
ztcl::tensor bytes|shape|dtype|rank|size|item|flat|tolist|check TENSOR
ztcl::tensor is VALUE
ztcl::tensor equal A B
ztcl::tensor reshape TENSOR SHAPE
ztcl::tensor slice TENSOR ?SPEC ...?
ztcl::tensor rows TENSOR FIRST LAST
ztcl::tensor gather TENSOR INDEX
ztcl::tensor concat TENSOR ?TENSOR ...?
ztcl::tensor cast TENSOR DTYPE
ztcl::tensor transpose TENSOR
ztcl::tensor rowbytes TENSOR
ztcl::tensor fromrows DTYPE TAIL ROWS
ztcl::tensor add|sub|mul|div|pow|maximum|minimum|gt|lt|ge|le|eq A B
ztcl::tensor neg|abs|exp|log|sqrt|tanh|sigmoid|relu|step|square|sign|sin|cos|recip TENSOR
ztcl::tensor sum TENSOR ?-axis N? ?-keepdims? ?-fast?
ztcl::tensor mean|max|min|argmax|prod TENSOR ?-axis N? ?-keepdims?
ztcl::tensor matmul A B
ztcl::tensor softmax|logsoftmax TENSOR
ztcl::tensor pick TENSOR INDEX
ztcl::tensor unpick G INDEX SHAPE
ztcl::tensor onehot INDEX CLASSES ?DTYPE?
ztcl::tensor sumto TENSOR SHAPE
ztcl::tensor expand TENSOR SHAPE
ztcl::tensor axpby A X B Y
ztcl::tensor map ?-interp|-compiled? ?-dtype DTYPE? PARAMS EXPR ?ARG ...?
ztcl::tensor kernel NAME PARAMS EXPR ?OPTION ...?
```

The [command reference](../reference/ztcl-tensor/) has each subcommand with its examples and errors.

## Arithmetic

The binary commands broadcast their operands: the shapes align at the right, and a dimension of size 1 repeats. A plain number for one operand is a scalar of the dtype of the other operand. The two operands need one dtype. `gt`, `lt`, `ge`, `le`, and `eq` give 1 or 0 in the dtype of the operands. An i32 division by zero gives 0, and an i32 operation wraps.

The functions `exp`, `log`, `sqrt`, `tanh`, `sigmoid`, `sin`, `cos`, and `recip` need a float dtype. They are the software functions of the Zig standard library and compiler-rt, so the bits do not depend on a libm of the host.

## Kernels

`map` runs one `expr` expression for each element of the broadcast of its arguments, and `kernel` makes a command of such an expression:

```tcl
ztcl::tensor kernel swish {x} {$x / (1 + exp(-$x))}
set y [swish [ztcl::tensor randn 1000 -seed 1]]
```

Each parameter is the element of its argument as a double, and the result rounds once to the dtype of the first tensor argument, or to `-dtype`. The interpreter is the reference: `-interp` calls `apply {PARAMS {expr {EXPR}}}` for each element, so the expression can use each command. The compiled path runs the expression as the vector program of a point proc over blocks of 1,024 elements, with the same bits. It accepts the operators, the math functions, and at most 10 parameters. With no option, `map` uses the compiled path when its check accepts the expression. On the compiled path, an integer division by zero and a math function out of its domain give Inf or NaN, where the reference path gives an error.

## Reproducible bits

Each kernel has one order of operations in each build:

- A matmul adds the products of one output element in rising order, with a multiply and then an add. The vector code and the scalar code give the same bits.
- A sum goes from the first element to the last, in an f64 accumulator for f32 and f64. `sum -fast` adds in 16 lanes and then a fixed tree. Its order is fixed too, so its bits are the same in each build, but they can differ from the bits of the plain sum in the last place.
- `rand`, `randn`, and `perm` use splitmix64 with the seed of the call, and no global state.

[References](../references/tensor.md) lists the sources.
