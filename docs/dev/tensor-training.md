# Training with ztcl::tensor: profile and results

This page has the profile of the two trainers of Flight Manual before the tape of `ztcl::tensor` (ztcl#1828, ztcl#1829, ztcl#1830), and the results after it. The trainers are the model of the search by meaning (`lib/meaning.tcl`) and the model of text to UI (`lib/text2ui/model.tcl`). Each wrote its backward pass by hand in Tcl.

The machine is an i7-6700K (4 cores, 8 threads) with a ReleaseFast runner. The load of other jobs on the machine was high during the runs, so the times have a large spread. The parts of each profile are more exact than the totals.

## Text to UI: the profile before

Size S, 1,500 requests, one epoch: 188 steps. Each step had about 320 tensor commands. The time of a step went to:

| Part | Share | Cause |
|---|---|---|
| The rest of the step | 43% | The gradient of the embedding (`onehot` and a matmul for each feature), Adam with 8 commands for each weight, and the update of a list of row tensors |
| `batch` | 22% | The masks Pn and Pm, built element by element in Tcl, and `of` |
| `convBack` | 16% | 5 products, 5 zero pads with `concat`, and 5 adds for each convolution |
| `forward` | 15% | The sum of the K feature rows and the 5 products of each convolution |
| `convGradW` | 4% | 5 transposes and 5 products for each convolution |

The commands that took the most time were `transpose` (557 ms), `matmul` (398 ms), `onehot` (327 ms), `add` (293 ms), and `of` (250 ms). Most commands work on small tensors, so the cost of each call is larger than the cost of its elements.

## The search model: the profile before

The full build of the ztcl site. The model trains in about 110 s: 81 s for the token vectors (`train`, 60 full-batch steps on a vocabulary of 4,096) and 49 s for the model of the entries (`model`).

| Part | Time | Cause |
|---|---|---|
| `matmul` | 26.9 s | The products of the 4,096 by 4,096 gradient with the 4,096 by 64 vectors, on one thread |
| `linear` | 22.9 s | The 4,096 by 4,096 scores of each step, and the scores of the entries |
| The element ops of `train` | 27.7 s | `sigmoid`, `mul`, and `sub` on 16.8 M elements, 60 times, on one thread |
| `spread` | 17.0 s | The gradient of the rows of E: a sort, a running sum, and a gather in Tcl |
| `transpose` | 10.8 s | The transposes of W, of the gradient of C, and of the batch gradients |

## What changed in ztcl

- The tape (`ztcl::tensor tape`) records the forward pass, and `backward` gives the gradients. A trainer has no backward pass by hand.
- `tmatmul` computes the transpose of A times B with no transposed copy. It replaces each `matmul [transpose A] B`.
- `ungather` is the gradient of `gather` in one command. It replaces `spread` and the `onehot` products.
- `window` makes the input of a convolution of width W in one copy, so a convolution is one `matmul`, and its gradient is one `unwindow`.
- `adam` and `sgd` step a tensor in one command, and `scatter` writes back the rows of an embedding.
- `matmul`, `tmatmul`, and the element ops of one shape use the threads of `--tensor-threads` with the same bits.

## Results

Text to UI, size S, 1,500 requests, one epoch, the same ReleaseFast runner. The runs of the two trainers took turns, so each pair had about the same load.

| Run | Before (hand pass) | After (tape) |
|---|---|---|
| 1 | 19.5 s | 2.4 s |
| 2 | 14.5 s | 2.9 s |
| 3 | 8.6 s | 2.6 s |

The tape trainer is 3 to 7 times faster on one thread. Its gradients agree with the hand pass to the same error in the gradient check.

The step of the token vectors of the search model (a vocabulary of 4,096, 64 dimensions) went from about 610 ms to about 270 ms with `--tensor-threads 8`. On one thread it has the same time. The bits are the same for each count of threads.

A tape first made a namespace and a proc for each step. Each new namespace makes later ones slower (ztcl#1840), so a run of 12,000 steps got 4 times slower from start to end. A destroyed tape now goes to a free list.
