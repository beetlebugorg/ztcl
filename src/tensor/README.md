# Tensors, training, and the GPU

A tensor is a block of numbers with a shape, such as a matrix. This folder makes it a kind of Tcl value and gives scripts the fast math on it: matrix products, softmax, sums, and the rest of what a neural network needs. On top of that it can train small models. The same commands run on the CPU, on an NVIDIA GPU (CUDA), or on a Mac GPU (Metal).

The commands are `ztcl::tensor` and `ztcl::train`.

## How it works

Follow `ztcl::tensor matmul $a $b`:

1. `cmdMatmul` in [cmd.zig](cmd.zig) looks at where the tensors live. If one is on the GPU, it goes to step 5.
2. It gets the two values ([value.zig](value.zig)), checks their number type and shape, and makes a new tensor for the result.
3. `charge` pays the compute units. The count depends only on the shapes.
4. `pool.run` in [pool.zig](pool.zig) splits the rows over the allowed threads, and `matmul` in [kernels.zig](kernels.zig) does the arithmetic.
5. On the GPU, `devGemm` launches a kernel through [gpu.zig](gpu.zig) instead. The kernel is text that the driver compiles: PTX for CUDA ([ptx.zig](ptx.zig)), or Metal's language ([msl.zig](msl.zig)). [cuda.zig](cuda.zig) and [metal.zig](metal.zig) talk to the two drivers.

Training is Tcl code. [grad.tcl](grad.tcl) records each operation on a "tape", then walks the tape backward to get the gradients. [train.tcl](train.tcl) builds a small GPT, its tokenizer, and its trainer from those parts.

## Where to look

| To change | Open |
|---|---|
| Add or change a tensor command | the table `subs` and its function in [cmd.zig](cmd.zig), then the loop in [kernels.zig](kernels.zig) |
| How a tensor prints or is read from text | [value.zig](value.zig) |
| The gradient of an operation, or an optimizer | [grad.tcl](grad.tcl) |
| The model, the tokenizer, or the trainer | [train.tcl](train.tcl) |
| A GPU kernel | [ptx.zig](ptx.zig) or [ptx_train.zig](ptx_train.zig) for CUDA, and [msl.zig](msl.zig) for Metal |
| Fast causal attention | [causal.zig](causal.zig) on the CPU, [ptx_attn.zig](ptx_attn.zig) on CUDA |
| GPU memory and its limit | [gpu.zig](gpu.zig) |

## What to watch out for

- The result must have the same bits on each run, for any number of threads. Floating point addition depends on its order, so a "harmless" reorder of a loop changes results. The top of `kernels.zig` gives the order of each kernel.
- A command never changes a tensor that it received. It makes a new one.
- Check each shape and index in the command, before the kernel. The kernels work on raw pointers and have no checks.
- Pay the compute units before the work starts. The CPU and the GPU pay the same.
- A Metal kernel has the same name and parameters as its CUDA twin, because `gpu.zig` launches both with one call. Change them together. Metal has no 64-bit floats, so those tensors stay on the CPU.
- The memory of a GPU buffer is freed by the garbage collector. The top of `gpu.zig` has the rules.
- The GPU needs the capability `gpu`. On Linux it also needs a build with `-Dgpu=true`.

## How to test it

`zig build test` runs [tests.zig](tests.zig) and the Tcl tests [tests/unit/tensor-grad.tcl](../../tests/unit/tensor-grad.tcl) and [tests/unit/train.tcl](../../tests/unit/train.tcl). `zig build tcl-tests` runs only the Tcl tests. The tests that compare the GPU with the CPU skip on a machine with no GPU.

## Read more

- [The module page](../../docs/modules/tensor.md) and [the page of `ztcl::train`](../../docs/modules/train.md)
- [The GPU design](../../docs/dev/tensor-gpu.md), with how close the GPU and CPU results must be
- [Training](../../docs/dev/tensor-training.md)
- [The sources](../../docs/references/tensor.md)
