# The command reference: ztcl::train::trainer. The format is in
# docs/dev/reference-format.md.

command ztcl::train::trainer {
    area ztcl
    since 1.0.0-beta.12
    setup {package require ztcl::train}
    synopsis {ztcl::train::trainer SUBCOMMAND ?ARG ...?}
    summary {Trains a model with AdamW, a warmup and a cosine schedule, and a clip of the gradient.}
    description {
        A trainer is a dict with the keys `model`, `opts`, `step`, and `state` (the moments of AdamW for each param, on the device of the param). `step` gives a new trainer, so a script keeps it in a variable.
    }
    returns {The result of the subcommand.}
    page modules/train/
    example {dict get [ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1]] step} {0}
    error {ztcl::train::trainer bogus} {unknown or ambiguous subcommand "bogus": must be create, lr, model, or step} {TCL LOOKUP SUBCOMMAND bogus}

    subcommand create {
        synopsis {ztcl::train::trainer create MODEL ?-lr X? ?-minlr X? ?-warmup N? ?-steps N? ?-clip X? ?-decay X? ?-beta1 X? ?-beta2 X? ?-eps X? ?-precision fp32|bf16|fp16?}
        summary {Makes a trainer of a model.}
        description {The defaults are lr 3e-4, minlr 3e-5, warmup 100, steps 10000, clip 1.0, decay 0.1, beta1 0.9, beta2 0.95, eps 1e-8, and precision fp32. On the GPU, `-precision bf16` or `fp16` runs the matmuls of each step on the tensor cores with an f32 sum, and the params and the moments stay f32. On the CPU, the precision is always fp32.}
        returns {A trainer.}
        example {dict get [ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1]] step} {0}
        error {ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] -precision tf32} {train trainer create: -precision must be fp32, bf16, or fp16} {ZTCL TRAIN}
        error {ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] -lr fast} {train trainer create: the option -lr needs a number, not "fast"} {ZTCL TRAIN}

        option -minlr {
            value X
            type {number}
            default {3e-5}
            summary {Sets the learning rate that stays after the cosine.}
            description {The rate falls from `-lr` to X at `-steps`.}
            example {ztcl::train::trainer lr [ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] -lr 0.01 -warmup 1 -steps 20 -minlr 0.001] 30} {0.001}
            error {ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] -minlr x} {train trainer create: the option -minlr needs a number, not "x"} {ZTCL TRAIN}
        }

        option -warmup {
            value N
            type {integer}
            default {100}
            summary {Sets the count of steps of the warmup.}
            description {The rate rises from 0 to `-lr` in N steps.}
            example {ztcl::train::trainer lr [ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] -lr 0.01 -warmup 10] 5} {0.005}
            error {ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] -warmup x} {train trainer create: the option -warmup needs a number, not "x"} {ZTCL TRAIN}
        }

        option -steps {
            value N
            type {integer}
            default {10000}
            summary {Sets the step where the rate reaches `-minlr`.}
            description {The rate follows a cosine from `-lr` to `-minlr` at step N.}
            example {ztcl::train::trainer lr [ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] -lr 0.01 -warmup 1 -steps 20 -minlr 0.001] 20} {0.001}
            error {ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] -steps x} {train trainer create: the option -steps needs a number, not "x"} {ZTCL TRAIN}
        }

        option -clip {
            value X
            type {number}
            default {1.0}
            summary {Sets the largest global norm of the gradient.}
            description {Each step scales a larger gradient down to this norm.}
            example {dict get [ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] -clip 0.5] opts} {-lr 3e-4 -minlr 3e-5 -warmup 100 -steps 10000 -clip 0.5 -decay 0.1 -beta1 0.9 -beta2 0.95 -eps 1e-8 -precision fp32}
            error {ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] -clip x} {train trainer create: the option -clip needs a number, not "x"} {ZTCL TRAIN}
        }

        option -decay {
            value X
            type {number}
            default {0.1}
            summary {Sets the weight decay of AdamW.}
            description {The decay applies to the matrices.}
            example {dict get [ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] -decay 0.2] opts} {-lr 3e-4 -minlr 3e-5 -warmup 100 -steps 10000 -clip 1.0 -decay 0.2 -beta1 0.9 -beta2 0.95 -eps 1e-8 -precision fp32}
            error {ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] -decay x} {train trainer create: the option -decay needs a number, not "x"} {ZTCL TRAIN}
        }

        option -beta1 {
            value X
            type {number}
            default {0.9}
            summary {Sets the decay rate of the first moment of AdamW.}
            description {The first moment is the mean of the gradients.}
            example {dict get [ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] -beta1 0.8] opts} {-lr 3e-4 -minlr 3e-5 -warmup 100 -steps 10000 -clip 1.0 -decay 0.1 -beta1 0.8 -beta2 0.95 -eps 1e-8 -precision fp32}
            error {ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] -beta1 x} {train trainer create: the option -beta1 needs a number, not "x"} {ZTCL TRAIN}
        }

        option -beta2 {
            value X
            type {number}
            default {0.95}
            summary {Sets the decay rate of the second moment of AdamW.}
            description {The second moment is the mean of the squares of the gradients.}
            example {dict get [ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] -beta2 0.9] opts} {-lr 3e-4 -minlr 3e-5 -warmup 100 -steps 10000 -clip 1.0 -decay 0.1 -beta1 0.9 -beta2 0.9 -eps 1e-8 -precision fp32}
            error {ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] -beta2 x} {train trainer create: the option -beta2 needs a number, not "x"} {ZTCL TRAIN}
        }

        option -eps {
            value X
            type {number}
            default {1e-8}
            summary {Sets the small number that AdamW adds to its divisor.}
            description {It keeps the division finite.}
            example {dict get [ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] -eps 1e-6] opts} {-lr 3e-4 -minlr 3e-5 -warmup 100 -steps 10000 -clip 1.0 -decay 0.1 -beta1 0.9 -beta2 0.95 -eps 1e-6 -precision fp32}
            error {ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] -eps x} {train trainer create: the option -eps needs a number, not "x"} {ZTCL TRAIN}
        }

        option -precision {
            value fp32|bf16|fp16
            type {fp32, bf16, or fp16}
            default {fp32}
            summary {Sets the precision of the matmuls on the GPU.}
            description {`bf16` and `fp16` run the matmuls of each step on the tensor cores with an f32 sum. The params and the moments stay f32. On the CPU, the precision is always fp32.}
            example {dict get [ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] -precision bf16] opts} {-lr 3e-4 -minlr 3e-5 -warmup 100 -steps 10000 -clip 1.0 -decay 0.1 -beta1 0.9 -beta2 0.95 -eps 1e-8 -precision bf16}
            error {ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] -precision tf32} {train trainer create: -precision must be fp32, bf16, or fp16} {ZTCL TRAIN}
        }
        option -lr {
            type {number}
            summary {Sets the learning rate after the warmup.}
        }
    }

    subcommand step {
        synopsis {ztcl::train::trainer step TRAINER BATCH ?-masks MASKS? ?-loss PROC? ?-batchloss PROC? ?-teacher MODEL? ?-alpha A? ?-tau T?}
        summary {Does one update of the params on a batch.}
        description {
            Runs one tape for each sequence of BATCH, adds the gradients (the accumulation of gradients: a batch of many sequences needs the memory of one), takes their mean, clips their global norm to `-clip`, and does one step of AdamW with the learning rate of `lr`. The matrices get the weight decay, and the biases and the gains do not.

            The loss of a sequence is the loss of the next token, with the weights of MASKS as in `model loss`. `-loss PROC` gives another loss: the call `PROC TAPE PARAMS CONFIG SEQ` gives the loss node of one sequence. `-batchloss PROC` gives one tape for the whole batch: `PROC TAPE PARAMS CONFIG BATCH`, for a loss over the batch such as a contrastive loss with in-batch negatives. `-teacher MODEL` gives the loss of distillation: A times the loss of the labels plus (1 - A) T^2 times the cross-entropy of the softmax of the teacher at the temperature T with the student. The defaults are A 0.5 and T 2. The teacher needs the vocabulary of the model.
        }
        returns {A list of the new trainer and the mean loss of the batch.}
        example {set tr [ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] -warmup 1]; lassign [ztcl::train::trainer step $tr {{1 2 3 4 5} {5 4 3 2 1}}] tr loss; list [dict get $tr step] [format %.4f $loss]} {1 2.7944}
        error {ztcl::train::trainer step [ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1]] {}} {train trainer step: the batch is empty} {ZTCL TRAIN}
        option -masks {
            type {list of lists}
            summary {Sets the weight of the target of each sequence, as in `model loss`.}
        }
        option -loss {
            type {script}
            summary {Sets a command that gives the loss node of one sequence.}
        }
        option -batchloss {
            type {script}
            summary {Sets a command that gives one tape for the whole batch.}
        }
        option -teacher {
            type {model}
            summary {Sets the teacher model for the loss of distillation.}
        }
        option -alpha {
            type {number}
            summary {Sets the weight of the loss of the labels in the loss of distillation.}
        }
        option -tau {
            type {number}
            summary {Sets the temperature of the teacher in the loss of distillation.}
        }
    }

    subcommand lr {
        synopsis {ztcl::train::trainer lr TRAINER ?STEP?}
        summary {Gives the learning rate of a step.}
        description {Gives lr times STEP / warmup up to the warmup, then a cosine from lr down to minlr at `-steps`, then minlr. STEP counts from 1, and the default is the next step of TRAINER.}
        returns {A number.}
        example {ztcl::train::trainer lr [ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] -lr 0.01 -warmup 10] 5} {0.005}
        example {ztcl::train::trainer lr [ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] -lr 0.01 -warmup 10 -steps 100 -minlr 0.001] 100} {0.001}
        error {ztcl::train::trainer lr {}} {train trainer lr: the value is not a trainer} {ZTCL TRAIN}
    }

    subcommand model {
        synopsis {ztcl::train::trainer model TRAINER}
        summary {Gives the model of a trainer.}
        description {Gives the model with the params of the last step.}
        returns {A model.}
        example {ztcl::train::model config [ztcl::train::trainer model [ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1]]]} {vocab 16 ctx 4 dim 4 heads 1 layers 1}
        error {ztcl::train::trainer model {}} {train trainer model: the value is not a trainer} {ZTCL TRAIN}
    }
}
