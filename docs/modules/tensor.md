# Module `ztcl::tensor`

`ztcl::tensor` has the commands on the tensor value of ztcl. A tensor is a typed buffer of numbers with a shape: the dtype is `f32`, `f64`, or `i32`, the shape has at most 8 dimensions, and the elements are in row-major order. A tensor is a kind of value of the interpreter, as a list is, so a command gets the buffer of its argument with no conversion.

<!-- run -->
```tcl
package require ztcl::tensor
set a [ztcl::tensor of {{1 2 3} {4 5 6}}]
puts $a                                  ;# tensor f32 {2 3} {1.0 2.0 3.0 4.0 5.0 6.0}
puts [ztcl::tensor matmul $a [ztcl::tensor transpose $a]]
                                         ;# tensor f32 {2 2} {14.0 32.0 32.0 77.0}
puts [ztcl::tensor flat [ztcl::tensor sum $a -axis 0]]   ;# 5.0 7.0 9.0
```

The module needs no capability. It is in each native build and in each WebAssembly build (`ztcl.wasm`, `ztcl-host.wasm`, `ztcl-shell.wasm`), with the same bits ("Reproducible bits" below). Each subcommand is also the command `ztcl::tensor::NAME`, such as `ztcl::tensor::add`.

## The value

- **The string form** is the list `tensor DTYPE SHAPE VALUES`, for example `tensor f32 {2 2} {1.0 2.5 -3.0 0.1}`. Each element is the shortest decimal text that reads back to the same number of its dtype, in the format of a Tcl double. An f32 element has the shortest digits of the f32, so `0.1` stays `0.1`. A NaN with a sign bit or a payload is `NaN(0xBITS)`. So the string form reads back to the same bits, and two tensors with the same bits have the same string form.
- **One NaN.** Each NaN that a computing command or `map` writes is the plain NaN (`NaN`), so the bits of a result do not depend on the CPU. Only `raw`, the read of a string form, and the commands that copy elements (`reshape`, `slice`, `rows`, `gather`, `concat`, `transpose`, `expand`, `pick`, `unpick`) keep another NaN.
- **Value semantics.** No command changes a tensor that it gets. A command that computes gives a new tensor. `reshape` gives a tensor that shares the elements of its argument, because the elements never change.
- **A string is a tensor.** Each command reads an argument that is not a tensor value from its string form, so `tensor f32 {2} {1 2}` in a script is a tensor. The read pays one compute unit for each 64 elements, and a variable keeps the string. Keep the result of a command in a variable to keep the tensor value.
- **Threads and isolation.** `thread::send`, the pools, and the shared variables copy the buffer of a tensor. An isolated thread (`-isolation process`) gets the dtype, the shape, and the bytes in its protocol, with a check of the byte count. A WebAssembly thread gets the string form.
- **Limits.** The elements are in the heap of the interpreter, so the memory limit counts them. Each command charges the compute limit before the kernel runs, by the count of elements and the kind of operation (the table below). The count depends only on the shapes and the expression, so it is the same with and without the JIT and in each build. A shape whose count of elements or bytes overflows gives an error. Each index of `pick`, `unpick`, `onehot`, `gather`, `slice`, and `rows` is checked before a kernel reads or writes.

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
ztcl::tensor dequant BYTES SHAPE SCALES ?DTYPE?
ztcl::tensor raw DTYPE SHAPE BYTES
ztcl::tensor read CHANNEL DTYPE SHAPE
ztcl::tensor bytes|shape|dtype|rank|size|item|flat|tolist|check TENSOR
ztcl::tensor equal A B
ztcl::tensor reshape TENSOR SHAPE
ztcl::tensor slice TENSOR ?SPEC ...?
ztcl::tensor rows TENSOR FIRST LAST
ztcl::tensor gather TENSOR INDEX
ztcl::tensor concat TENSOR ?TENSOR ...?
ztcl::tensor reserve TENSOR ROWS
ztcl::tensor cast TENSOR DTYPE
ztcl::tensor transpose TENSOR
ztcl::tensor rowbytes TENSOR
ztcl::tensor fromrows DTYPE TAIL ROWS
ztcl::tensor add|sub|mul|div|pow|maximum|minimum|gt|lt|ge|le|eq A B
ztcl::tensor neg|abs|exp|log|sqrt|tanh|sigmoid|relu|step|square|sign|sin|cos|recip TENSOR
ztcl::tensor sum TENSOR ?-axis N? ?-keepdims? ?-fast?
ztcl::tensor mean|max|min|argmax|prod TENSOR ?-axis N? ?-keepdims?
ztcl::tensor matmul A B
ztcl::tensor linear X W
ztcl::tensor tmatmul A B
ztcl::tensor ungather G INDEX N
ztcl::tensor scatter TENSOR INDEX ROWS
ztcl::tensor window X W
ztcl::tensor unwindow G W
ztcl::tensor attention Q K V SCALE
ztcl::tensor causal Q K V ?-spans LENGTHS? ?-stats?
ztcl::tensor causalgrad Q K V G ?-spans LENGTHS? ?-out O -stats L?
ztcl::tensor rmsnorm X W EPS
ztcl::tensor layernorm X W B EPS
ztcl::tensor l2norm X ?EPS?
ztcl::tensor rope X COS SIN
ztcl::tensor argsort TENSOR ?-decreasing?
ztcl::tensor topk TENSOR K ?-smallest?
ztcl::tensor cumsum|where TENSOR
ztcl::tensor above TENSOR X
ztcl::tensor softmax|logsoftmax|gelu TENSOR
ztcl::tensor gelugrad G X
ztcl::tensor pick TENSOR INDEX
ztcl::tensor unpick G INDEX SHAPE
ztcl::tensor onehot INDEX CLASSES ?DTYPE?
ztcl::tensor sumto TENSOR SHAPE
ztcl::tensor expand TENSOR SHAPE
ztcl::tensor axpby A X B Y
ztcl::tensor map ?-interp|-compiled? ?-dtype DTYPE? PARAMS EXPR ?ARG ...?
ztcl::tensor kernel NAME PARAMS EXPR ?OPTION ...?
ztcl::tensor tape
ztcl::tensor graph PARAMS BODY
ztcl::tensor adam P G M V STEP ?-lr LR? ?-beta1 B1? ?-beta2 B2? ?-eps EPS? ?-decay WD?
ztcl::tensor sgd P G M ?-lr LR? ?-momentum MU? ?-decay WD? ?-nesterov BOOL?
ztcl::tensor optimizer KIND ?OPTION VALUE ...?
ztcl::tensor update OPT PARAMS GRADS
ztcl::tensor clip GRADS MAXNORM
ztcl::tensor init KIND SHAPE ?-seed N? ?-dtype DTYPE? ?-fanin N? ?-fanout N? ?-std S?
ztcl::tensor to cpu|gpu|auto TENSOR
ztcl::tensor device ?TENSOR?
ztcl::tensor gpu available|info|configure|sync|stats ?ARG ...?
```

The [command reference](../reference/ztcl-tensor.tcl) has each subcommand with its examples and errors.

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::tensor)

| Command | Description |
|---|---|
| [`ztcl::tensor of LIST ?-dtype DTYPE? ?-shape SHAPE?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/of/) | Makes a tensor of a list of numbers. |
| [`ztcl::tensor full SHAPE VALUE ?DTYPE?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/full/) | Makes a tensor with one value in each element. |
| [`ztcl::tensor zeros SHAPE ?DTYPE?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/zeros/) | Makes a tensor of zeros. |
| [`ztcl::tensor ones SHAPE ?DTYPE?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/ones/) | Makes a tensor of ones. |
| [`ztcl::tensor scalar VALUE ?DTYPE?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/scalar/) | Makes a tensor of rank 0. |
| [`ztcl::tensor arange N ?DTYPE?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/arange/) | Makes the tensor 0, 1, and up to N - 1. |
| [`ztcl::tensor rand SHAPE ?-seed N? ?-dtype DTYPE? ?-lo A? ?-hi B?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/rand/) | Makes a tensor of uniform random numbers from a seed. |
| [`ztcl::tensor randn SHAPE ?-seed N? ?-dtype DTYPE? ?-mean M? ?-std S?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/randn/) | Makes a tensor of normal random numbers from a seed. |
| [`ztcl::tensor perm N SEED`](https://beetlebug.org/ztcl/reference/ztcl-tensor/perm/) | Makes a random order of the numbers 0 to N - 1. |
| [`ztcl::tensor frombytes BYTES SHAPE ?SCALE? ?DTYPE?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/frombytes/) | Makes a tensor of unsigned bytes times a scale. |
| [`ztcl::tensor dequant BYTES SHAPE SCALES ?DTYPE?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/dequant/) | Makes a tensor of signed bytes, each row times its scale. |
| [`ztcl::tensor raw DTYPE SHAPE BYTES`](https://beetlebug.org/ztcl/reference/ztcl-tensor/raw/) | Makes a tensor of the little-endian bytes of its elements. |
| [`ztcl::tensor read CHANNEL DTYPE SHAPE`](https://beetlebug.org/ztcl/reference/ztcl-tensor/read/) | Reads the little-endian bytes of a tensor from a channel. |
| [`ztcl::tensor bytes TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/bytes/) | Gives the little-endian bytes of the elements. |
| [`ztcl::tensor shape TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/shape/) | Gives the shape of a tensor. |
| [`ztcl::tensor dtype TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/dtype/) | Gives the dtype of a tensor. |
| [`ztcl::tensor rank TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/rank/) | Gives the count of dimensions of a tensor. |
| [`ztcl::tensor size TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/size/) | Gives the count of elements of a tensor. |
| [`ztcl::tensor item TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/item/) | Gives the number of a tensor with one element. |
| [`ztcl::tensor flat TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/flat/) | Gives the elements as a flat list of numbers. |
| [`ztcl::tensor tolist TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/tolist/) | Gives the elements as a nested list. |
| [`ztcl::tensor equal A B`](https://beetlebug.org/ztcl/reference/ztcl-tensor/equal/) | Tests that two tensors have the same dtype, shape, and bits. |
| [`ztcl::tensor check TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/check/) | Checks a tensor and gives it as a tensor value. |
| [`ztcl::tensor reshape TENSOR SHAPE`](https://beetlebug.org/ztcl/reference/ztcl-tensor/reshape/) | Gives the elements of a tensor with another shape. |
| [`ztcl::tensor slice TENSOR ?SPEC ...?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/slice/) | Copies a box of a tensor. |
| [`ztcl::tensor rows TENSOR FIRST LAST`](https://beetlebug.org/ztcl/reference/ztcl-tensor/rows/) | Copies a range of rows of the first axis. |
| [`ztcl::tensor gather TENSOR INDEX`](https://beetlebug.org/ztcl/reference/ztcl-tensor/gather/) | Copies the rows of a list of row numbers. |
| [`ztcl::tensor concat TENSOR ?TENSOR ...?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/concat/) | Joins tensors along the first axis. |
| [`ztcl::tensor reserve TENSOR ROWS`](https://beetlebug.org/ztcl/reference/ztcl-tensor/reserve/) | Gives a copy of a tensor with room to append rows in place. |
| [`ztcl::tensor cast TENSOR DTYPE`](https://beetlebug.org/ztcl/reference/ztcl-tensor/cast/) | Converts the elements to another dtype. |
| [`ztcl::tensor transpose TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/transpose/) | Gives the transpose of a matrix. |
| [`ztcl::tensor rowbytes TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/rowbytes/) | Gives the rows of the first axis as a list of tensors. |
| [`ztcl::tensor fromrows DTYPE TAIL ROWS`](https://beetlebug.org/ztcl/reference/ztcl-tensor/fromrows/) | Joins a list of rows into one tensor. |
| [`ztcl::tensor matmul A B`](https://beetlebug.org/ztcl/reference/ztcl-tensor/matmul/) | Gives the matrix product of two matrices. |
| [`ztcl::tensor linear X W`](https://beetlebug.org/ztcl/reference/ztcl-tensor/linear/) | Gives the product of a matrix and the transpose of another. |
| [`ztcl::tensor attention Q K V SCALE`](https://beetlebug.org/ztcl/reference/ztcl-tensor/attention/) | Gives the attention of one query row of each head over a key-value cache. |
| [`ztcl::tensor causal Q K V ?-spans LENGTHS? ?-stats?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/causal/) | Gives the causal self-attention of one head, with no table of n by n. |
| [`ztcl::tensor causalgrad Q K V G ?-spans LENGTHS? ?-out O -stats L?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/causalgrad/) | Gives the gradients of causal for the gradient of its output. |
| [`ztcl::tensor rmsnorm X W EPS`](https://beetlebug.org/ztcl/reference/ztcl-tensor/rmsnorm/) | Gives the root-mean-square norm of each row, times a weight row. |
| [`ztcl::tensor layernorm X W B EPS`](https://beetlebug.org/ztcl/reference/ztcl-tensor/layernorm/) | Gives the layer norm of each row, times a weight row, plus a bias row. |
| [`ztcl::tensor l2norm X ?EPS?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/l2norm/) | Gives each row over its length. |
| [`ztcl::tensor rope X COS SIN`](https://beetlebug.org/ztcl/reference/ztcl-tensor/rope/) | Turns each pair of elements of the last axis by an angle. |
| [`ztcl::tensor argsort TENSOR ?-decreasing?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/argsort/) | Gives the indices that sort a tensor of rank 1. |
| [`ztcl::tensor topk TENSOR K ?-smallest?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/topk/) | Gives the indices of the K largest elements of a tensor of rank 1. |
| [`ztcl::tensor cumsum TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/cumsum/) | Gives the running sum along the last axis. |
| [`ztcl::tensor where TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/where/) | Gives the indices of the elements that are not 0. |
| [`ztcl::tensor above TENSOR X`](https://beetlebug.org/ztcl/reference/ztcl-tensor/above/) | Gives the first index of an element above a number. |
| [`ztcl::tensor softmax TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/softmax/) | Gives the softmax of each row of a matrix. |
| [`ztcl::tensor logsoftmax TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/logsoftmax/) | Gives the log of the softmax of each row of a matrix. |
| [`ztcl::tensor gelu TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/gelu/) | Gives the gelu of each element of a float tensor. |
| [`ztcl::tensor gelugrad G X`](https://beetlebug.org/ztcl/reference/ztcl-tensor/gelugrad/) | Gives G times the derivative of gelu at X. |
| [`ztcl::tensor pick TENSOR INDEX`](https://beetlebug.org/ztcl/reference/ztcl-tensor/pick/) | Gives one element of each row of a matrix. |
| [`ztcl::tensor unpick G INDEX SHAPE`](https://beetlebug.org/ztcl/reference/ztcl-tensor/unpick/) | Makes a zero matrix with one value of G in each row. |
| [`ztcl::tensor onehot INDEX CLASSES ?DTYPE?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/onehot/) | Makes the one-hot rows of a list of classes. |
| [`ztcl::tensor sumto TENSOR SHAPE`](https://beetlebug.org/ztcl/reference/ztcl-tensor/sumto/) | Sums a tensor down to a shape that broadcasts to it. |
| [`ztcl::tensor expand TENSOR SHAPE`](https://beetlebug.org/ztcl/reference/ztcl-tensor/expand/) | Repeats a tensor to a shape by the broadcast rule. |
| [`ztcl::tensor axpby A X B Y`](https://beetlebug.org/ztcl/reference/ztcl-tensor/axpby/) | Gives A * X + B * Y for two numbers and two tensors. |
| [`ztcl::tensor map ?-interp\|-compiled? ?-dtype DTYPE? PARAMS EXPR ?ARG ...?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/map/) | Runs one expression for each element of the broadcast of its arguments. |
| [`ztcl::tensor kernel NAME PARAMS EXPR ?OPTION ...?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/kernel/) | Makes a command that runs one expression for each element of its tensor arguments. |
| [`ztcl::tensor add A B`](https://beetlebug.org/ztcl/reference/ztcl-tensor/add/) | Adds two tensors, element by element. |
| [`ztcl::tensor sub A B`](https://beetlebug.org/ztcl/reference/ztcl-tensor/sub/) | Subtracts two tensors, element by element. |
| [`ztcl::tensor mul A B`](https://beetlebug.org/ztcl/reference/ztcl-tensor/mul/) | Multiplies two tensors, element by element. |
| [`ztcl::tensor div A B`](https://beetlebug.org/ztcl/reference/ztcl-tensor/div/) | Divides two tensors, element by element. |
| [`ztcl::tensor pow A B`](https://beetlebug.org/ztcl/reference/ztcl-tensor/pow/) | Raises to a power two tensors, element by element. |
| [`ztcl::tensor maximum A B`](https://beetlebug.org/ztcl/reference/ztcl-tensor/maximum/) | Gives the larger of two tensors, element by element. |
| [`ztcl::tensor minimum A B`](https://beetlebug.org/ztcl/reference/ztcl-tensor/minimum/) | Gives the smaller of two tensors, element by element. |
| [`ztcl::tensor gt A B`](https://beetlebug.org/ztcl/reference/ztcl-tensor/gt/) | Tests greater than for two tensors, element by element. |
| [`ztcl::tensor lt A B`](https://beetlebug.org/ztcl/reference/ztcl-tensor/lt/) | Tests less than for two tensors, element by element. |
| [`ztcl::tensor ge A B`](https://beetlebug.org/ztcl/reference/ztcl-tensor/ge/) | Tests greater than or equal for two tensors, element by element. |
| [`ztcl::tensor le A B`](https://beetlebug.org/ztcl/reference/ztcl-tensor/le/) | Tests less than or equal for two tensors, element by element. |
| [`ztcl::tensor eq A B`](https://beetlebug.org/ztcl/reference/ztcl-tensor/eq/) | Tests equality for two tensors, element by element. |
| [`ztcl::tensor neg TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/neg/) | Gives the negative of each element. |
| [`ztcl::tensor abs TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/abs/) | Gives the absolute value of each element. |
| [`ztcl::tensor exp TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/exp/) | Gives e to the power of each element. |
| [`ztcl::tensor log TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/log/) | Gives the natural logarithm of each element. |
| [`ztcl::tensor sqrt TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/sqrt/) | Gives the square root of each element. |
| [`ztcl::tensor tanh TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/tanh/) | Gives the hyperbolic tangent of each element. |
| [`ztcl::tensor sigmoid TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/sigmoid/) | Gives 1 / (1 + exp(-x)) for each element. |
| [`ztcl::tensor relu TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/relu/) | Gives the element, or 0 for an element below 0 for each element. |
| [`ztcl::tensor step TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/step/) | Gives 1 for an element above 0, else 0 for each element. |
| [`ztcl::tensor square TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/square/) | Gives the square of each element. |
| [`ztcl::tensor sign TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/sign/) | Gives 1, -1, or 0 by the sign for each element. |
| [`ztcl::tensor sin TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/sin/) | Gives the sine of each element. |
| [`ztcl::tensor cos TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/cos/) | Gives the cosine of each element. |
| [`ztcl::tensor recip TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/recip/) | Gives 1 / x for each element. |
| [`ztcl::tensor sum TENSOR ?-axis N? ?-keepdims? ?-fast?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/sum/) | Gives the sum of a tensor or of one axis. |
| [`ztcl::tensor mean TENSOR ?-axis N? ?-keepdims?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/mean/) | Gives the mean of a tensor or of one axis. |
| [`ztcl::tensor max TENSOR ?-axis N? ?-keepdims?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/max/) | Gives the largest element of a tensor or of one axis. |
| [`ztcl::tensor min TENSOR ?-axis N? ?-keepdims?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/min/) | Gives the smallest element of a tensor or of one axis. |
| [`ztcl::tensor argmax TENSOR ?-axis N? ?-keepdims?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/argmax/) | Gives the index of the largest element of a tensor or of one axis. |
| [`ztcl::tensor prod TENSOR ?-axis N? ?-keepdims?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/prod/) | Gives the product of a tensor or of one axis. |
| [`ztcl::tensor tmatmul A B`](https://beetlebug.org/ztcl/reference/ztcl-tensor/tmatmul/) | Multiplies the transpose of a matrix by a matrix, with no transposed copy. |
| [`ztcl::tensor ungather G INDEX N`](https://beetlebug.org/ztcl/reference/ztcl-tensor/ungather/) | Adds rows into a zero tensor at a list of row numbers. |
| [`ztcl::tensor scatter TENSOR INDEX ROWS`](https://beetlebug.org/ztcl/reference/ztcl-tensor/scatter/) | Gives a copy of a tensor with some rows replaced. |
| [`ztcl::tensor window X W`](https://beetlebug.org/ztcl/reference/ztcl-tensor/window/) | Puts each run of W rows of a matrix side by side. |
| [`ztcl::tensor unwindow G W`](https://beetlebug.org/ztcl/reference/ztcl-tensor/unwindow/) | Adds the parts of each row back to the rows of a window. |
| [`ztcl::tensor tape`](https://beetlebug.org/ztcl/reference/ztcl-tensor/tape/) | Makes a tape of reverse-mode automatic differentiation. |
| [`ztcl::tensor graph PARAMS BODY`](https://beetlebug.org/ztcl/reference/ztcl-tensor/graph/) | Makes a command that runs a step of work on the GPU again with no Tcl for each kernel. |
| [`ztcl::tensor adam P G M V STEP ?-lr LR? ?-beta1 B1? ?-beta2 B2? ?-eps EPS? ?-decay WD?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/adam/) | Does one step of Adam on one parameter tensor. |
| [`ztcl::tensor sgd P G M ?-lr LR? ?-momentum MU? ?-decay WD? ?-nesterov BOOL?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/sgd/) | Does one step of SGD with momentum on one parameter tensor. |
| [`ztcl::tensor optimizer KIND ?OPTION VALUE ...?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/optimizer/) | Makes the state of an optimizer for `update`. |
| [`ztcl::tensor update OPT PARAMS GRADS`](https://beetlebug.org/ztcl/reference/ztcl-tensor/update/) | Does one step of an optimizer on a dict of parameters. |
| [`ztcl::tensor clip GRADS MAXNORM`](https://beetlebug.org/ztcl/reference/ztcl-tensor/clip/) | Scales a dict of gradients to a largest norm. |
| [`ztcl::tensor init KIND SHAPE ?-seed N? ?-dtype DTYPE? ?-fanin N? ?-fanout N? ?-std S?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/init/) | Makes the start values of a weight from a seed. |
| [`ztcl::tensor to DEVICE TENSOR`](https://beetlebug.org/ztcl/reference/ztcl-tensor/to/) | Gives a tensor on the CPU or on the GPU. |
| [`ztcl::tensor device ?TENSOR?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/device/) | Gives the device of a tensor, or the device of `to auto`. |
| [`ztcl::tensor gpu available\|info\|configure\|sync\|stats ?ARG ...?`](https://beetlebug.org/ztcl/reference/ztcl-tensor/gpu/) | Gives the facts and the settings of the GPU backend. |

[//]: # (end commands)

## A model file

`read` puts the bytes of a channel straight into a tensor, so a weight file of 60 MB needs 60 MB of memory, with no string of its bytes. It needs the capability `channels`, and a file also needs `file`. `linear` takes a weight matrix in the layout of the file, one row for each output, so a model needs no transposed copy. `reserve` gives a key-value cache room for its rows, and each `concat` of one row then copies only the new row. `rmsnorm` and `rope` are the norm and the rotary embedding of a transformer in one command each. `attention` computes the attention of all heads of one token over that cache in one command, with the bits of the separate commands. `argsort`, `cumsum`, `where`, and `above` do the top-p sampling of a language model on the tensor, with the uniform number of the random generator of the script.

## A search in the browser

A small model of text search runs in a page with `ztcl-host.wasm`. These commands do each step:

1. `dequant` makes the embedding table of f32 from int8 bytes and one scale for each row. The file of the model is then a quarter of the size.
2. `gather` takes the rows of the token ids of the query.
3. `linear` or `matmul`, with `relu` or another function, runs each layer. `layernorm` is the norm between two layers.
4. `mean X -axis 0 -keepdims` gives the mean of the token rows: one row for the query.
5. `l2norm` gives the row a length of 1. Each row of the document table has a length of 1 too, so a dot product is the cosine.
6. `linear Q DOCS` gives the cosine of the query with each document row in one command.
7. `topk SCORES 10` gives the indices of the 10 best documents, the best first.

```tcl
proc query {ids} {
    set T ::ztcl::tensor
    set x [$T gather $::emb $ids]
    set x [$T relu [$T linear $x $::w1]]
    set x [$T linear $x $::w2]
    set q [$T l2norm [$T mean $x -axis 0 -keepdims]]
    $T topk [$T reshape [$T linear $q $::docs] [lindex [$T shape $::docs] 0]] 10
}
```

The test `tests/web/wasm-tensor.mjs` runs such a query with 16 tokens, two layers of 64 by 64, and 4,096 documents of 64. It checks that each build gives the bits of the native program.

## Arithmetic

The binary commands broadcast their operands: the shapes align at the right, and a dimension of size 1 repeats. A plain number for one operand is a scalar of the dtype of the other operand. The two operands need one dtype. `gt`, `lt`, `ge`, `le`, and `eq` give 1 or 0 in the dtype of the operands. An i32 division by zero gives 0, and an i32 operation wraps.

The functions `exp`, `log`, `sqrt`, `tanh`, `sigmoid`, `sin`, `cos`, and `recip` need a float dtype. `pow` and `tanh` are the Zig code of the standard library. `exp`, `log`, `sin`, and `cos` are the code of compiler-rt in a build with no libc. A build that links libc (libztcl, `-Dcext`) calls the libm of the host for them, as `expr` does, so in such a build their bits can differ between two hosts.

## Kernels

`map` runs one `expr` expression for each element of the broadcast of its arguments, and `kernel` makes a command of such an expression:

```tcl
ztcl::tensor kernel swish {x} {$x / (1 + exp(-$x))}
set y [swish [ztcl::tensor randn 1000 -seed 1]]
```

Each parameter is the element of its argument as a double, and the result rounds once to the dtype of the first tensor argument, or to `-dtype`. The interpreter is the reference: `-interp` calls `apply {PARAMS {expr {EXPR}}}` for each element, so the expression can use each command. The compiled path runs the expression as the vector program of a point proc over blocks of 1,024 elements, with the same bits. It accepts the operators, the math functions, and at most 10 parameters. With no option, `map` uses the compiled path when its check accepts the expression. When the compiled program makes a NaN, or divides integers by zero, the reference path runs, so a domain error gives the error of Tcl on each path. For an expression that the check accepts, both paths charge the same compute units: the count of elements times the cost of the operations of the expression. An expression that the check refuses charges the units of the commands of each call.

## Training

A tape records the ops of a forward pass and gives the gradients of a loss with respect to each parameter (reverse-mode automatic differentiation). So a model needs no backward pass by hand:

```tcl
package require ztcl::tensor
namespace path ::ztcl::tensor
set x [randn {64 8} -seed 1]
set y [argmax [matmul $x [randn {8 3} -seed 9]] -axis 1]
set p [dict create w1 [init he {8 16} -seed 2] b1 [zeros 16] w2 [init he {16 3} -seed 3]]
set opt [optimizer adamw -lr 0.01 -clip 1.0]
for {set step 0} {$step < 100} {incr step} {
    set t [tape]
    set n [$t params $p]
    set h [$t relu [$t add [$t matmul [$t const $x] [dict get $n w1]] [dict get $n b1]]]
    set loss [$t xent [$t matmul $h [dict get $n w2]] $y]
    $t backward $loss
    lassign [update $opt $p [$t grads $n]] opt p
    $t destroy
}
```

- **The tape.** `tape` gives a command. `$t param` and `$t const` make the leaf nodes, and each op of the tape (`$t matmul`, `$t relu`, `$t xent`, ...) records a node. `$t backward LOSS` walks the nodes from the last to the first. The [reference](../reference/ztcl-tensor.tcl) lists the ops.
- **Attention.** `$t causal Q K V ?-spans LENGTHS?` is the causal self-attention of one head. A model with H heads uses one `causal` for each head, each with its own weights. With `-spans`, the rows of a batch of examples, stacked, are one node, and each example reads only its own rows. On the CPU the node is the command `causal`, with no table of n by n, and its backward is `causalgrad`: the bits are those of the steps of linear, mul, add, softmax, and matmul, which Metal and other shapes still use. On CUDA, for f32 and a head width of 32, 64, or 128, the node is a fused kernel within 2e-6 of the CPU.
- **The losses.** `xent` is the cross-entropy of the softmax of each row, in one node, with optional weights for each row (for example a mask). `infonce` is the contrastive loss with in-batch negatives. `mse` is the mean square error, and `cosine` the cosine of each pair of rows.
- **The optimizers.** `optimizer` makes the state of SGD with momentum, Adam, or AdamW, and `update` steps a dict of parameters. `adam` and `sgd` are the native kernels of one tensor, and `clip` scales a dict of gradients to a largest norm.
- **A step with no Tcl for each kernel.** On a CUDA GPU, a step of training is hundreds of nodes, and each node costs time on the host in Tcl. `graph {P opt batch} {...}` captures the kernels of the step one time, then each `$g run $P $opt $batch` copies the new tensors in and runs the kernels again, with the bits of the step. Put the step of the optimizer on the GPU (`dict set opt step [to gpu [of {0} -dtype i32]]`), and a learning rate that changes as a tensor in `-lr`, as the step keeps each other value of its first run. The body must not read a tensor on the host, so it gives the loss as a tensor. On the CPU and on Metal the step runs as written.
- **A convolution.** `window` puts each run of W rows side by side, so a convolution over the rows of a sequence is one `matmul`. Its gradient is `unwindow`.
- **An embedding.** `$t gather` takes rows of a table, and its gradient is `ungather`: the sum of the gradient rows at their index. To step only the rows of a batch, gather the rows of the batch as a param, step them with `adam`, and write them back with `scatter`.
- **The start values.** `init` makes the weights of He or Glorot, or a normal of a given deviation, from a seed.
- **The bits.** Each gradient comes from the tensor commands in one order: a rule adds the gradient of each input in the order of the inputs, and a node that two ops read adds the two parts in the order of the nodes. The optimizers compute each element in f64 and round once. So two runs of a training script give the same bits, in each build and with each count of threads, and a native build and the WebAssembly build give the same bits.
- **The limits.** Each op of the tape is a tensor command, so it charges the compute limit, and the tape holds its values in the heap of the interpreter, so the memory limit counts them. Destroy each tape after its step.

## Threads

`matmul`, `tmatmul`, `linear`, and the element ops of one shape split their work between at most `--tensor-threads` threads (the field `tensor_threads` of the interpreter for an embedder, 1 by default). `matmul` and `tmatmul` split the output rows, `linear` the output columns, and an element op the elements, in fixed parts. Each output element is computed on one thread in the order of the kernel, so the bits and the compute units do not depend on the count of threads. A small op stays on one thread.

## The GPU

ztcl has two GPU backends, with the same commands:

- **Metal on macOS.** Each macOS build has it, with no build option. It loads Metal at run time and compiles kernels that ztcl has in its source, in the Metal Shading Language. It needs Metal 3: a Mac with Apple silicon, or an AMD GPU of 2019 or later. Metal has no f64, so `to gpu` of an f64 tensor gives the error `the Metal GPU has no f64: use f32`.
- **CUDA on Linux.** A build with `-Dgpu=true` has a backend on an NVIDIA GPU. It loads the driver library `libcuda.so.1` at run time and runs kernels that ztcl has in its source, so the build needs no CUDA toolkit. `-Dgpu=true` links the C library of the host (glibc, dynamic), because the load needs `dlopen`. The default runner of Linux and the release runner stay static and have no GPU code. A `-Dgpu=true` build is for a host that trains models.

The WebAssembly builds never have a backend. `gpu info` gives the backend in its key `backend`: `Metal` or `CUDA`.

The backend is the capability `gpu`. It is off by default. An embedder turns it on with `Interp.allow` and gives the GPU memory limit in `Interp.gpu_memory_limit` (0 by default, so no GPU memory). The runner turns it on with `--allow gpu` and gives 2 GiB, and `--gpu-memory BYTES` changes the limit. With the capability off, the command `ztcl::tensor gpu` does not exist and `to gpu` gives an error.

```tcl
package require ztcl::tensor
namespace path ::ztcl::tensor
set a [to auto [randn {1024 1024} -seed 1]]
set b [to auto [randn {1024 1024} -seed 2]]
set c [matmul $a $b]             ;# on the GPU when `device` is gpu
puts [device $c]
puts [shape [to cpu $c]]
```

- **Placement.** `to gpu T` copies T to the GPU, and `to cpu T` copies it back. `to auto T` goes to the GPU when the capability is on and a GPU is usable, and else gives T on the CPU, so one script runs on each host. `device` gives the device of a tensor.
- **No GPU.** When the build has no backend, `libcuda.so.1` is missing, or the driver finds no GPU, `gpu available` is 0, `gpu info` gives the reason, `to gpu` gives an error with the reason, and `to auto` stays on the CPU. A command never moves a tensor between the devices by itself.
- **The commands on the GPU.** A command with its tensors on the GPU gives a tensor on the GPU. These commands have a GPU kernel:
  - The element ops: `add`, `sub`, `mul`, `div`, `maximum`, `minimum`, `gt`, `lt`, `ge`, `le`, `eq` (with broadcast and a plain number as a scalar), `neg`, `abs`, `relu`, `step`, `square`, `sign`, `sqrt`, `recip`, `exp`, `log`, `tanh`, `sigmoid`, `gelu`, and `gelugrad`.
  - The matrix ops: `matmul`, `linear`, and `tmatmul`, also on a batch of matrices (rank 3).
  - The reductions: `sum`, `mean`, `max`, and `min` (each with `-axis` and `-keepdims`), and `sumto`.
  - The rows and the shape: `reshape`, `transpose`, `expand`, `rows`, `concat`, `gather`, `ungather`, `scatter`, `pick`, `unpick`, `onehot`, `window`, and `unwindow`. An index can be a list, a tensor on the CPU, or a tensor on the GPU.
  - The training ops: `softmax`, `logsoftmax`, `layernorm`, `adam`, and `sgd`.

  So a tape (the section Training) runs on the GPU when its params are on the GPU. Each rule makes its new tensors on the device of its node, and `update` keeps the moments of the optimizer on the device of each parameter. `shape`, `dtype`, `rank`, `size`, `device`, and `check` read only the facts. `flat`, `item`, `tolist`, `bytes`, `equal`, and the string form copy the elements to the host. Each other command gives the error `tensor: the command has no GPU kernel`, and a command with tensors on both devices gives the error `the tensors are on cpu and gpu`.
- **The bits.** The element ops and `matmul`, `linear`, and `tmatmul` in the precision `fp32` give the same bits as on the CPU: each output adds its products in the order of the CPU kernel, with a multiply and then an add. `gpu configure -matmul` sets another precision for f32 tensors: `fma` uses fused multiply-adds, within 2 K u (|A| |B|) of the CPU for an inner size K and u = 2^-24. `bf16` and `fp16` round each input to 16 bits and use the tensor cores with an f32 sum, within (2 r + 2 K u) (|A| |B|), with r = 2^-8 for bf16 and 2^-11 for fp16. They need a GPU of compute capability 8.0 or more. Two runs on one GPU give the same bits.
- **The bits of the training ops.** These ops give the bits of the CPU: the reductions with an axis, `sumto`, the copies, the index ops, `adam`, `sgd`, and `gelu` and `gelugrad` in f32. `sum` and `mean` of 1,024 or more elements in a row add in a tree of f64 sums in place of one chain, so an f64 result can differ in the last places (an f32 result rounds the f64 sum, so it almost always has the bits of the CPU). `exp`, `log`, `tanh`, and `sigmoid` compute in f64 with the code of ztcl and round once: within 4 ulp of the CPU. `gelu` and `gelugrad` in f64 are within 4 ulp of the size of x. `softmax` and `logsoftmax` add each row in f64 in a tree, and the CPU adds an f32 row in f32: within 32 ulp. `layernorm` adds in a tree of f64 sums too. The tests check each bound.
- **The limits.** A command on the GPU charges the same compute units as on the CPU. The GPU memory of the tensors counts against the GPU memory limit, and not against the memory limit of the interpreter. The collector frees the GPU memory of a tensor that no value holds. A tensor on the GPU stays in its interpreter: `thread::send` and the pools copy it to the host.
- **The driver.** The driver of NVIDIA compiles the kernels at the first use (a few seconds) and keeps the code in `~/.nv/ComputeCache`. ztcl does not control that cache.
- **The bits on Metal.** The element ops, the copies, the index ops, the reductions with an axis, `sumto`, `sum`, `mean`, and `matmul`, `linear`, and `tmatmul` in `fp32` give the bits of the CPU, as on CUDA. Metal has no f64, so the steps that the CPU computes in f64 use two floats (about 48 bits) or a fused multiply-add: `adam`, `sgd`, `layernorm`, `gelu`, and `gelugrad` are within 8 u of the size of their inputs and their result (u = 2^-24), and `exp`, `log`, `tanh`, `sigmoid`, `softmax`, and `logsoftmax` are within the bounds of CUDA above. `bf16` and `fp16` round each input to 16 bits and add the exact products in f32, within the bounds of CUDA. A training run gives the losses of the CPU within 1e-5 in the tests.

`gpu stats` gives the counts of the backend, and `bench/tensor-gpu.tcl` measures the matmul of each precision. [The design](../dev/tensor-gpu.md) has the kernels and the plan.

## The compute cost

| Kind | Operations | Work for each element | Time on x86-64 (ReleaseFast) |
|---|---|---|---|
| copy | `zeros`, `full`, `cast`, `frombytes`, `slice`, `rows`, `gather`, `concat`, `transpose`, `expand`, `pick`, `equal` | 128 bytes | 1.5 ns |
| cheap | `add`, `sub`, `mul`, the compares, `maximum`, `minimum`, `neg`, `abs`, `relu`, a reduction, `dequant`; `l2norm` costs 3 of these, `rmsnorm` 4, and `layernorm` 7 | 256 bytes | 2.3 to 2.6 ns |
| div | `div`, `sqrt`, `recip` | 256 bytes | 2.4 to 2.8 ns |
| math | `exp`, `log`, `tanh`, `sigmoid`, `sin`, `cos`, `rand`, `randn` | 1,536 bytes | 6.4 to 16.8 ns |
| pow | `pow` | 6,144 bytes | 59 ns |
| madd | one multiply-add of `matmul`, `tmatmul`, and `linear` | 16 bytes | 0.16 ns |

One compute unit is 4,096 bytes of work. So one compute unit of a tensor command takes about the time of one compute unit of plain Tcl code, 40 to 50 ns. `map` adds the cost of each operation of its program, and `noise2` and `noise3` cost 1,024 bytes.

## Reproducible bits

Each kernel has one order of operations in each build:

- A matmul adds the products of one output element in rising order, with a multiply and then an add. The vector code and the scalar code give the same bits. `linear X W` has the bits of `matmul X [transpose W]`.
- `tmatmul A B` has the bits of `matmul [transpose A] B`.
- The threads of a kernel do not change its bits (the section Threads).
- A sum goes from the first element to the last, in an f64 accumulator for f32 and f64. `sum -fast` adds in 16 lanes and then a fixed tree. Its order is fixed too, so its bits are the same in each build, but they can differ from the bits of the plain sum in the last place.
- `layernorm` computes the mean of a row in f64 and rounds it to the dtype. Then each step (the difference, the mean of the squares, the factor, the multiplies, and the add) rounds to the dtype, in that order. `l2norm` adds the squares in f64, rounds the sum to the dtype, and rounds the factor 1 / max(norm, EPS) to the dtype.
- `dequant` multiplies each byte by the scale of its row in f64. The product of a byte and an f32 scale is exact in f64, so the result has the bits of the product in f32.
- `topk` gives the first K indices of `argsort`, with the same order for equal elements and for a NaN.
- The WebAssembly builds run the scalar form of each kernel. The vector code and the scalar code add in the same order, so the bits are the same as in a native build. The math functions are the code of compiler-rt in both.
- `rand`, `randn`, and `perm` use splitmix64 with the seed of the call, and no global state.

[References](../references/tensor.md) lists the sources.
