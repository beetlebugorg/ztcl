# A GPU backend for ztcl::tensor

This page has the design of an optional backend of `ztcl::tensor` on an NVIDIA GPU: the capability, the build, the subset of the driver API, the tensors on the device, the commands, the kernels, the agreement with the CPU, and the limits. The last section has the steps, one pull request for each.

The owner chose CUDA through `dlopen` (2026-12-06). The backend loads the library of the NVIDIA driver at run time and runs kernels in PTX that ztcl has in its own source. The build needs no CUDA toolkit, no header of NVIDIA, and no library of NVIDIA. cuBLAS and cuDNN are not used.

## The goal

A training script of `ztcl::tensor` (the tape, the losses, and the optimizers of `src/tensor/grad.tcl`) runs its matmuls, its element ops, and its optimizer step on the GPU, with no change to the code of the tape. The first target is the two models of Flight Manual (the search by meaning and text to UI) and then a small decoder-only transformer.

## The capability and the build

- **The capability `gpu`.** It is a bit of `Capability` in `src/caps.zig` (1073741824). It is off by default. An embedder turns it on with `Interp.allow`, and the runner turns it on with `--allow gpu`. With the capability off, the command `ztcl::tensor::gpu` does not exist, and `ztcl::tensor to gpu T` gives the error `ztcl::tensor to: the capability gpu is off`. A unit test proves both. A child interp gets the capability only from its parent, as each other capability.
- **The library.** On Linux the backend calls `dlopen("libcuda.so.1")`. `dlopen` needs libc. The default runner of Linux is static with no libc, as `src/audio/alsa.zig` says, so the backend is in a build with libc only. The build option `-Dgpu=true` links libc on Linux (glibc, dynamic), as `-Dcext` does, and compiles the backend. The default runner and the release runner stay static and have no GPU code. A `-Dgpu=true` build is for a host that trains models (the decision of the owner, 2026-12-06). A build with no backend has `gpu available` equal to 0, and `gpu info` gives the reason `this build has no GPU backend`. On Windows the backend calls `LoadLibraryW("nvcuda.dll")`, which needs no libc. The first steps test Linux only.
- **No WebAssembly.** The backend is not in a wasm build. The file of the backend checks `builtin.cpu.arch.isWasm()` at comptime and gives an empty backend, so a wasm build has no code of it and no symbol of it.
- **No GPU at run time.** When the library or a device is missing, `cuInit` fails, or the device has a compute capability below 5.2, the backend is absent for the process. Then `gpu available` is 0, `gpu info` gives the reason, `to gpu` gives the error `ztcl::tensor to: no GPU: REASON`, and `to auto` gives the tensor on the CPU. So a script that wants a fallback to the CPU uses `auto`, and a script that needs the GPU uses `gpu` and gets a clear error. The backend never falls back to the CPU in the middle of a computation.

## The driver API subset

The backend loads these functions with `dlsym`. The names with `_v2` are the names of the current ABI of the driver. Each call checks the result, and an error gives the Tcl error `ztcl::tensor: CUDA error NAME (CODE) in FUNCTION`, with the text of `cuGetErrorName`.

| Group | Functions |
|---|---|
| Start | `cuInit`, `cuDriverGetVersion`, `cuDeviceGetCount`, `cuDeviceGet`, `cuDeviceGetName`, `cuDeviceGetAttribute`, `cuDeviceTotalMem_v2` |
| Context | `cuDevicePrimaryCtxRetain`, `cuDevicePrimaryCtxRelease`, `cuCtxSetCurrent`, `cuCtxSynchronize` |
| Modules | `cuModuleLoadDataEx`, `cuModuleGetFunction`, `cuModuleUnload` |
| Memory | `cuMemAlloc_v2`, `cuMemFree_v2`, `cuMemcpyHtoDAsync_v2`, `cuMemcpyDtoHAsync_v2`, `cuMemcpyDtoDAsync_v2`, `cuMemsetD32Async`, `cuMemGetInfo_v2` |
| Streams | `cuStreamCreate`, `cuStreamDestroy_v2`, `cuStreamSynchronize` |
| Launch | `cuLaunchKernel`, `cuFuncSetAttribute` (for more than 48 KiB of shared memory) |
| Errors | `cuGetErrorName`, `cuGetErrorString` |

The process has one context: the primary context of device 0. A thread calls `cuCtxSetCurrent` before its first call. Each interpreter has its own stream, so the kernels of one interpreter run in the order of its commands. A spike on this machine (RTX 4070, driver 615.78.08, Zig 0.17.0, a test program linked with libc) ran this sequence: `dlopen`, `cuInit`, a context, `cuModuleLoadData` of a PTX text, `cuLaunchKernel` of an add kernel, and a copy back. The result was correct.

The driver compiles the PTX for the device at `cuModuleLoadDataEx`. The driver keeps a cache of the compiled code in `~/.nv/ComputeCache` of the user. ztcl does not control that cache, and the docs of the module say so.

## The kernels in PTX

Each kernel is PTX text in the source of ztcl. Zig code at comptime makes the text from templates: for example one template of an element op gives the kernel of each op and each dtype. The text goes into the binary, and the backend loads each module at the first use.

The spike also compiled a kernel in Zig to PTX (`-target nvptx64-cuda`). That works for a kernel with no barrier. A kernel with `bar.sync` in an `asm volatile` block deadlocked: LLVM copied the barrier into the two arms of a branch, because Zig cannot mark inline assembly as convergent. GEMM, softmax, layernorm, the reductions, and attention need barriers. So the kernels are PTX text, written by hand from templates, and no kernel comes from the nvptx target of Zig.

The modules:

| Module | Target | Kernels |
|---|---|---|
| `elem` | `sm_52` | The unary and binary ops of `ztcl::tensor` with broadcast of up to 8 dimensions, `cast`, `fill`, `copy`, the compares, `where`-style selects, and `axpby`. f32, f64, and i32. |
| `reduce` | `sm_52` | `sum`, `mean`, `max`, `min`, `argmax` over one axis or all, `sumto`. |
| `rows` | `sm_52` | `softmax`, `logsoftmax`, `layernorm`, `rmsnorm`, `l2norm` and their backward, one block for each row. `xent` forward and backward. `gather`, `ungather`, `scatter` (the embedding). |
| `gemm32` | `sm_52` | fp32 GEMM: `matmul`, `linear` (B transposed), and `tmatmul` (A transposed), with an optional batch dimension. |
| `gemmtc` | `sm_80` | GEMM on the tensor cores with `mma.sync.aligned.m16n8k16` for bf16 and fp16 and `m16n8k8` for tf32, with an fp32 accumulator. |
| `attn` | `sm_80` | Causal attention forward and backward in tiles, with the online softmax (the method of FlashAttention-2). |
| `optim` | `sm_52` | `adam` (with decay: AdamW), `sgd`, and the sum of squares of `clip`. |

The two GEMMs:

- **`gemm32`.** A block computes a tile of 128 by 128 of the output with 256 threads. Each thread has a tile of 8 by 8 in registers. The tiles of A and B go through shared memory, 8 columns of K at a time, with two buffers. Each thread adds the products of K in rising order with `mul.rn.f32` and then `add.rn.f32`, and no FMA. That is the order and the rounding of the CPU kernel (`docs/modules/tensor.md`, Reproducible bits). So `matmul` in fp32 on the GPU gives the same bits as on the CPU. An option `-fma` uses `fma.rn.f32` for about twice the speed, with the tolerance below.
- **`gemmtc`.** A block computes a tile of 128 by 128 with 8 warps. The loads of the tiles use `cp.async` into shared memory with 3 stages, and `ldmatrix` gives the fragments to `mma.sync`. The input is f32 in memory. The load converts each element to bf16, fp16, or tf32 with round to nearest even. The accumulator is fp32 and the output is f32. So the weights stay f32 (the master copy of mixed precision), and the tensor cores do the products.

A dimension that is not a multiple of the tile goes through a guarded edge path in the same kernel. Each kernel has its barriers in code that all threads of the block reach.

## Tensors on the device

A tensor on the GPU is a value of the tensor kind with its elements in device memory. `Tensor` gets one field `dev: ?*DevBuf`. When `dev` is set, `data` is null until a read on the host copies the elements back.

- **The commands.** Each command of `ztcl::tensor` that gets tensors on the GPU runs its GPU kernel and gives a tensor on the GPU. So the tape of `grad.tcl` runs on the GPU with no change: its ops call the same commands. A command with tensors on the CPU and on the GPU gives the error `tensor OP: the tensors are on cpu and gpu`. A plain number is a scalar and goes to each device. An op of the element commands with no GPU kernel yet gives the error `tensor OP: no GPU kernel`, and each other command gives `tensor: the command has no GPU kernel`. `docs/modules/tensor.md` lists the commands with a GPU kernel.
- **The string form.** The string form of a tensor on the GPU copies the elements to the host and has the same text as on the CPU. The device is not in the text, so a read of the text gives a tensor on the CPU. `ztcl::tensor device T` gives `cpu` or `gpu`.
- **Value semantics.** No command changes a tensor on the GPU that it gets. The optimizers give new tensors, as on the CPU.
- **The lifetime.** The collector frees the host block of a dead tensor. The backend has a table of each device buffer and the address of its `Tensor`. The table is outside the heap, so it keeps no block live. The sweep (`sweepCaches` in `gc.zig`) frees each device buffer whose `Tensor` is not marked. A tensor that `reshape` makes shares the `DevBuf` of its argument, and a count of the tensors on a `DevBuf` frees it after the last one.
- **The pressure.** A tensor on the GPU has a small host block, so the host memory does not start a collection. The bytes of the device that the backend allocated since the last collection go into the check of `Interp.memPoint`. When they pass a quarter of the GPU memory limit, the next safe point starts a collection.
- **Threads and isolation.** A device tensor stays in its interpreter. `thread::send`, the pools, and the shared variables copy it to the host first, so the other thread gets a tensor on the CPU.

## The commands

The capability adds the ensemble `ztcl::tensor gpu` and the device `gpu` of `to`:

```tcl
ztcl::tensor gpu available                ;# 1 or 0
ztcl::tensor gpu info                     ;# dict: name, cc, memory, driver, limit, used, peak, reason
ztcl::tensor gpu configure ?-matmul fp32|fma|bf16|fp16? ?-memory BYTES?
ztcl::tensor gpu sync
ztcl::tensor gpu stats                    ;# dict: buffers, bytes, peak, launches, copies
ztcl::tensor to cpu|gpu|auto TENSOR       ;# a copy on the device, or TENSOR when it is there
ztcl::tensor device ?TENSOR?              ;# the device of TENSOR, or the device of auto
ztcl::tensor gelu X                       ;# step 3: gelu, on each device
ztcl::tensor gelugrad G X                 ;# step 3: G times the derivative of gelu
$tape causal Q K V                        ;# step 3: causal attention of one head
```

`to`, `device`, `gelu`, and `gelugrad` are in each build, so a script runs on each device with the same code. `$tape causal` records the nodes of `linear`, `mul`, `add`, `softmax`, and `matmul` with a cached mask, so it needs no kernel of its own and runs on the device of Q. `-matmul` of `configure` gives the precision of each `matmul`, `linear`, and `tmatmul` of f32 tensors of the interpreter on the GPU. The default is `fp32`, which has the bits of the CPU. A tf32 precision (`m16n8k8`) can come later. `-memory` can only lower the limit of the embedder.

Step 3 gives each command of the rules of a transformer a GPU kernel (the module `train`, `src/tensor/ptx_train.zig`): `exp`, `log`, `tanh`, `sigmoid`, `gelu`, `gelugrad`, `sum`, `mean`, `max`, `min`, `sumto`, `expand`, `transpose`, `rows`, `concat`, `gather`, `ungather`, `pick`, `unpick`, `onehot`, `softmax`, `logsoftmax`, `layernorm`, `adam`, and `sgd`. The rules of the tape make each new tensor on the device of its node. A fused `xent` and a fused `causal` kernel can come later, when a profile shows the need.

## The data layout

The elements are in row-major order, as on the CPU, in one buffer of `cuMemAlloc` (aligned to 256 bytes). A view such as `reshape` shares the buffer. `transpose`, `slice`, and `rows` make a copy on the device. The dtypes on the device are f32, f64, and i32. bf16, fp16, and tf32 exist only inside `gemmtc`, between the load of a tile and the tensor cores. A later step can add a bf16 dtype for the storage of activations. This design does not need it.

## The agreement with the CPU

The tests compare each GPU command with the CPU command on random inputs of many shapes, edge sizes, and seeds.

| Commands | Agreement |
|---|---|
| The copies, `add`, `sub`, `mul`, `div`, `sqrt`, `neg`, `abs`, `relu`, `maximum`, `minimum`, the compares, `cast`, `gather`, `ungather`, `scatter` | The same bits. PTX has `add.rn`, `mul.rn`, `div.rn`, and `sqrt.rn` with the rounding of IEEE 754. |
| `matmul`, `linear`, `tmatmul` with `fp32` | The same bits (the order of `gemm32` above). |
| `adam`, `sgd` | The same bits. The kernels compute each element in f64 with `.rn` ops and round once, as the CPU does. |
| `exp`, `log`, `tanh`, `sigmoid` | At most 4 ulp of the dtype. The GPU computes them in f64 with the functions of `ptx_train.zig` and rounds once. |
| `gelu`, `gelugrad` | The same bits in f32. In f64, at most 4 ulp of \|x\|. |
| `sum`, `mean` with an axis, `max`, `min`, `sumto` | The same bits: one thread for each output adds in the order of the CPU. A `sumto` of the rows of a matrix (the gradient of a bias) runs `colsum`, which loads 16 rows at a time and adds them in order. |
| `sum`, `mean` of 1,024 or more elements in a row, `layernorm` | The GPU adds in f64 in a fixed tree, and the CPU adds in f64 in order. Only the f64 rounding differs, so an f32 result almost always has the same bits. |
| `softmax`, `logsoftmax` | At most 32 ulp. The CPU adds an f32 row in f32, and the GPU in f64. |
| `matmul` with `fma` | \|gpu - cpu\| <= 2 K u (\|A\| \|B\|)ij, with u = 2^-24. |
| `matmul` with `tf32`, `bf16`, `fp16` | \|gpu - cpu\| <= (2 r + 2 K u) (\|A\| \|B\|)ij, with r = 2^-11 for tf32 and fp16 and 2^-8 for bf16. The test also checks that the result is exact for inputs that the format holds with no rounding. |
| `causal`, `causalgrad` (CUDA, f32, a head width of 32, 64, or 128) | Within 2e-6 of the largest element of each output. The kernels of `ptx_attn.zig` use an online softmax with `ex2.approx` and `fma.rn`, in a fixed order, with no table of n by n. On Metal and for other shapes the commands give the error code `ZTCL TENSOR NOKERNEL`, and the tape uses its steps. |
| `$tape causal` | The bounds of its nodes, or of `causal` where the GPU has the kernel. A test trains a small transformer for 5 steps on each device: the losses agree within 1e-5. |

The test computes the bound of each element from the inputs, so a test does not pass by a loose fixed number.

## Reproducible bits

- A GPU kernel has one order of operations for each shape. No kernel uses an atomic add, and no GEMM splits K between blocks. So two runs of a script on the same GPU model and driver give the same bits.
- The seeds of `rand`, `randn`, `init`, and `perm` run on the CPU. `to gpu` copies the result. So a seed gives the same start values on each device.
- The commands with the same bits as the CPU (the table above) give the same bits on each GPU.

## Graphs

A step of training on a GPU is several hundred tape nodes, and each node costs about 37 us of Tcl on the host. A batch of 4 by 900 tokens on an A10G took 186 ms a step, and the GPU waited for the host for part of it. `ztcl::tensor graph` captures the kernels of a step one time with the stream capture of the driver (`cuStreamBeginCapture` in the relaxed mode), and launches the graph for each later step: 140 ms a step, with the same bits.

- **The buffers.** A buffer that the capture touches is pinned to the graph (`Buf.pins`): a buffer that a kernel of the capture writes or reads, and each tensor of `graph begin`. A pinned buffer never goes to the cache of free buffers while the graph lives. A buffer that the capture frees can serve a later allocation of the same capture, as the order of the stream keeps the two uses apart.
- **The uploads.** An upload during the capture runs at once on a second stream into a new buffer, a constant of the graph. That buffer never comes from the free list of the capture, as an earlier kernel of the graph may write the buffers of that list when it runs.
- **Reads on the host.** A read on the host during the capture fails, and `graph end` names the error. So `clip` keeps its sums and its factor on the GPU in a capture (the same bits: the sums in f64 in the same order, and MAXNORM / max(NORM, MAXNORM)), `onehot` uses its index of the GPU as it is (a row out of range gets no 1), and `adam` reads its step and its learning rate from tensors with `adamf`, which follows `std.math.pow` of an integer power for the bias corrections.
- **The arguments.** The Tcl command walks the arguments of each run. Each tensor of the GPU is an input: the run copies it into the copy that the capture read. Each other leaf is a constant; when one changes, or the count or a shape of the tensors, the run captures again.
- **The limits.** A launch uses the compute units that the capture used, so a run of a graph uses as many units as a run of its body.
- **Metal** has no graphs: `ztcl::tensor graph` runs its body each time.

## The limits

- **The compute limit.** A command on the GPU charges the same compute units as the same command on the CPU, before the launch. So the count of a script does not depend on the device, and the limit bounds the work that a script can give the GPU.
- **The GPU memory limit.** `Interp.gpu_memory_limit` is the most bytes of device memory of the interpreter and its children. The default of an embedder is 0, so a script with the capability gets no device memory until the embedder gives a limit. The runner gives 2 GiB, and `--gpu-memory BYTES` changes it. An allocation above the limit starts a collection and tries again one time. Then it gives the error `ztcl::tensor: GPU memory limit of N bytes`. The device memory of the backend never goes into the host memory limit.
- **The memory of the host.** The copy of a device tensor to the host (the string form, `to cpu`) is in the heap, so the memory limit counts it.
- **The time of a kernel.** No launch can stop in the middle. A kernel of `gemm32` with the largest shape that the compute limit permits runs below one second on this GPU. The driver of a GPU with a display can stop a kernel after some seconds. Then each later command gives the error `ztcl::tensor: the GPU context was lost`, and the host stays up.
- **Checks before the launch.** Each shape, index, and count is checked on the host before the launch, with the same checks as the CPU command. A kernel reads and writes only inside its buffers. An index of `gather` and `scatter` is checked on the host when it is on the host, and by the kernel when it is on the device: the kernel writes a flag, and the command gives the error of the CPU command.
- **A crash of the driver.** An error of the driver gives a Tcl error. The process does not stop.

## Tests

- Absent by default: no command `ztcl::tensor::gpu`, and `to gpu` gives the error of the capability, in a unit test.
- With the capability and no GPU (a fake loader that fails): `gpu available` is 0, `to auto` stays on the CPU, `to gpu` gives the error with the reason.
- The agreement tests of the table above, with the bound of each element. They run when a GPU is there and skip with one line when none is there, so CI with no GPU passes.
- The lifetime: a loop of 10,000 steps of a tape on the GPU keeps the device memory below the limit.
- The limits: the GPU memory limit, and the compute units of a GPU command equal to those of the CPU command.
- A benchmark `bench/tensor-gpu.tcl`: GEMM of 512 to 4096 for each precision, in GFLOP/s, with the CPU path at 1 thread and 8 threads.

## The steps

Each step is one pull request on main.

1. This design.
2. The loader, the context, the memory, the table of device buffers and the sweep, `to`, `device`, `gpu available|info|configure|sync|stats`, the `elem` module, and the tests. Then `gemm32` and `gemmtc` with the benchmark.
3. The kernels of the tape: the backward of each op of `grad.tcl` that a transformer uses, `causal` on each device, the fused `xent`, `adam` and `clip`. The agreement tests.
4. A decoder-only transformer trainer in Tcl in Flight Manual, with the owners of its two models: a BPE tokenizer on the corpus, causal LM pretraining, warmup and a cosine schedule of the learning rate, the gradient clip, bf16 matmuls with f32 master weights, the accumulation of gradients, and the loss on a held-out split. Then the heads for the search (embeddings) and for text to UI. The browser gets only small distilled int8 models.

## Metal

The owner asked for training on the GPU of a Mac (2026-12-09). The Metal driver (`src/tensor/metal.zig`) has the calls of `cuda.zig` that `gpu.zig` makes, so `gpu.zig` runs both with the same code: `gpu.drv` is `metal.zig` on macOS and `cuda.zig` elsewhere.

- **The load.** `metal.zig` loads Metal and the Objective-C runtime with `dlopen`, as `vz.zig` does, so each macOS build has the backend and needs no SDK. It needs the family Metal 3, for the GPU addresses of buffers. `gpu info` gives `backend Metal`, the Apple family as `cc` (such as `apple7` for an M1), and `recommendedMaxWorkingSetSize` as `memory`.
- **Memory.** A device pointer is a GPU address in a chunk: a shared buffer of 256 MiB, or of the size of a larger allocation, with a list of free ranges that merge. A chunk stays until the end of the process, so no command on the GPU reads a released buffer. Each compute encoder makes each chunk resident with `useResource:usage:`.
- **Order.** A stream is a command queue with one open command buffer. The launches go into one compute encoder with serial dispatch. A copy and a fill go into a blit encoder of the same command buffer, so each runs in the order of the commands. A copy from the host goes through a staging buffer. A command buffer goes to the GPU after 64 dispatches and at each sync, and a copy to the host waits for the queue.
- **Kernels.** `msl.zig` has the kernels in the Metal Shading Language, with the names, the parameters, and the grids of the PTX kernels. The library compiles with the fast math off. A kernel takes its parameters as one struct; `metal.zig` packs them with the layout that it reads from the PTX entry of the same name, so the PTX stays the one source of the parameters.
- **GEMM tiles.** The GEMM of Metal has tiles of 128, 64, 32, and 16 (`msl.tileFor`): the largest tile with 64 groups or more. A tape runs one sequence at a time, so its products are small (128 by 128 for a context of 128), and one tile of 128 used one core of eight on an M1. Each output still adds its products in rising K from +0, so each tile gives the same bits.
- **No f64.** Metal has no double type. `newDev` refuses f64 on Metal. The steps that the PTX kernels compute in f64 use two floats (`df` in `msl.zig`) for the sums, `fma` for the moments of `adam` and `sgd`, and the precise functions of Metal for `exp`, `log`, and `tanh`. `gelu` uses 2 sigmoid(2z) in place of 1 + tanh(z), which has no cancellation in f32. The tests take a Metal branch with the bounds of the section on the bits of [the module page](../modules/tensor.md).
- **Syncs.** A read on the host waits for the queue, which costs about 100 to 500 us on an M1. The tape and the trainer read the host less for it: `clip` reads the sums of all the gradients in one `flat`, `trainer step` reads the losses after its loop, and a test of a tensor against `""` in `expr` makes no text of the tensor.

Speed on an M1 (8 GPU cores), `ztcl::train` in ReleaseFast, against the CPU with 8 threads:

| Model | CPU | Metal |
|---|---|---|
| dim 128, 4 layers, ctx 128, batch 8 (0.85M params) | 724 ms a step | 162 ms a step |
| dim 256, 6 layers, ctx 256, batch 8 (4.9M params) | 1,984 ms a step | 627 ms a step |

## Decisions

- The owner chose `-Dgpu=true` with glibc linked dynamically (2026-12-06). The default runner and the release runner stay static with no GPU code. `-Dgpu=true` builds are for the hosts that train.
- Windows (`nvcuda.dll`) comes after the steps on Linux.
