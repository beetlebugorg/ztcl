# Module `ztcl::train`

`ztcl::train` trains a decoder-only transformer (GPT style) on text. It has a byte-level BPE tokenizer, the model, a trainer with AdamW, and the tools around them: batches, checkpoints, distillation, and int8 export. It is Tcl code on the commands of [`ztcl::tensor`](tensor.md), so it runs where `ztcl::tensor` runs, with the same bits.

<!-- run -->
```tcl
package require ztcl::train
namespace path ::ztcl::train
set text [string repeat "the cat sat on the mat. the dog sat on the log. " 8]
set tok [bpe learn $text -vocab 280]
set ids [bpe encode $tok $text]
set m [model create -vocab [bpe size $tok] -ctx 16 -dim 32 -heads 2 -layers 1 -seed 1]
set tr [trainer create $m -lr 3e-3 -warmup 5 -steps 30]
for {set s 0} {$s < 30} {incr s} {
    lassign [trainer step $tr [sample $ids 16 4 $s]] tr loss
}
puts [format "loss %.2f" $loss]
set m [trainer model $tr]
puts [bpe decode $tok [model generate $m [bpe encode $tok "the cat"] 6 -temp 0]]
```

The module needs no capability. Load it with `package require ztcl::train`, which also loads `ztcl::tensor`.

## The device

A model runs on the device of its params. `model create -device auto` (the default) puts them on the GPU when the interpreter has the capability `gpu` and a GPU is usable, and else on the CPU. So one script trains on a laptop and on a GPU host. `-device cpu` and `-device gpu` choose one. On the GPU, `trainer create -precision bf16` runs the matmuls on the tensor cores with an f32 sum, and the params and the moments stay f32. The section "The GPU" of [`ztcl::tensor`](tensor.md) has the bounds of each kernel.

On the CPU, a seed gives the same bytes in each run and in each build: the weights, the batches of `sample`, the steps, the checkpoints, and the samples of `generate`. On the GPU, two runs on one GPU give the same bits.

## Synopsis

```tcl
package require ztcl::train
ztcl::train::bpe learn TEXT ?-vocab N?
ztcl::train::bpe encode|decode TOKENIZER TEXT|IDS
ztcl::train::bpe size TOKENIZER
ztcl::train::model create ?-vocab N? ?-ctx N? ?-dim N? ?-heads N? ?-layers N? ?-seed N? ?-device cpu|gpu|auto?
ztcl::train::model config|params|device|size MODEL
ztcl::train::model hidden TAPE PARAMS CONFIG IDS
ztcl::train::model embed TAPE PARAMS CONFIG IDS ?MASK?
ztcl::train::model loss MODEL BATCH ?-masks MASKS?
ztcl::train::model generate MODEL IDS COUNT ?-temp T? ?-topk K? ?-seed N?
ztcl::train::trainer create MODEL ?-lr X? ?-minlr X? ?-warmup N? ?-steps N? ?-clip X? ?-decay X? ?-beta1 X? ?-beta2 X? ?-eps X? ?-precision fp32|bf16|fp16?
ztcl::train::trainer step TRAINER BATCH ?-masks MASKS? ?-loss PROC? ?-batchloss PROC? ?-teacher MODEL? ?-alpha A? ?-tau T?
ztcl::train::trainer lr TRAINER ?STEP?
ztcl::train::trainer model TRAINER
ztcl::train::checkpoint save TRAINER
ztcl::train::checkpoint load DATA ?-device cpu|gpu|auto?
ztcl::train::sample TOKENS N COUNT SEED
ztcl::train::quant MATRIX
```

## The parts

- **The tokenizer.** `bpe learn` counts the words of a text and merges the most frequent pair of ids again and again, as GPT-2 does, on the bytes of UTF-8. A tie goes to the lower ids, so a text gives one tokenizer. The tokenizer is a dict, so a script keeps it in a file as text.
- **The model.** Each layer is pre-norm: a layernorm, the causal self-attention of each head (`$tape causal` of `ztcl::tensor`, with its own Q, K, V, and output matrices), a residual add, a layernorm, an MLP of 4 dim with gelu, and a residual add. The output uses the token embedding again. A model of 6 to 12 layers with dim 256 to 512 has 5 to 50 million params.
- **The trainer.** `trainer step` adds the gradients of each sequence of a batch, so a large batch needs the memory of one sequence: that is the accumulation of gradients. Then it clips the global norm, and does one step of AdamW with the rate of a warmup and a cosine schedule. Biases and gains get no weight decay.
- **Other losses.** `-loss PROC` gives the loss of each sequence, and `-batchloss PROC` gives one loss for the whole batch on one tape, such as a contrastive loss with in-batch negatives. `model hidden` and `model embed` give the nodes that such a loss starts from. A script can add its own params, such as a head or a table of rows, to the params dict of the model, and use them in its loss.
- **Distillation.** `trainer step -teacher BIG` trains a small model on the labels and on the softmax of a big model at a temperature.
- **Checkpoints.** `checkpoint save` gives the data of a trainer, and `checkpoint load` gives the trainer back with the same bits. The module writes no file: a script with the capability `file` writes the data in binary mode.
- **Export.** `quant` gives the int8 form of a matrix with an f32 scale for each row, the form of `ztcl::tensor dequant`. A browser build loads it with a quarter of the bytes of f32.

## Limits

Each step runs the commands of `ztcl::tensor`, so the compute limit and the memory limit of the interpreter count the work and the tensors, and the GPU memory limit counts the tensors on the GPU. Each tape lives for one sequence (or one batch with `-batchloss`).

The reference has each command: [bpe](../reference/ztcl-train-bpe.tcl), [model](../reference/ztcl-train-model.tcl), [trainer](../reference/ztcl-train-trainer.tcl), [checkpoint](../reference/ztcl-train-checkpoint.tcl), [sample](../reference/ztcl-train-sample.tcl), and [quant](../reference/ztcl-train-quant.tcl).
