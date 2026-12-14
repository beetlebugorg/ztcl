# The command reference: ztcl::train::model. The format is in
# docs/dev/reference-format.md.

command ztcl::train::model {
    area ztcl
    since 1.0.0-beta.12
    setup {package require ztcl::train}
    synopsis {ztcl::train::model SUBCOMMAND ?ARG ...?}
    summary {Makes and runs a decoder-only transformer.}
    description {
        A model is a dict with the keys `config` (vocab, ctx, dim, heads, layers) and `params` (a dict of tensors). Each layer has a layernorm, one causal self-attention for each head with its own Q, K, V, and output matrices, a layernorm, and an MLP of 4 dim with gelu, each with a residual add. A last layernorm and the token embedding again (tied weights) give the logits.

        The device of a model is the device of its params. A command runs on that device, and a sequence is a list of ids or an i32 tensor.
    }
    returns {The result of the subcommand.}
    page modules/train/
    example {ztcl::train::model config [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 2 -layers 1]} {vocab 16 ctx 4 dim 4 heads 2 layers 1}
    error {ztcl::train::model bogus} {unknown or ambiguous subcommand "bogus": must be config, create, device, embed, generate, hidden, loss, params, or size} {TCL LOOKUP SUBCOMMAND bogus}

    subcommand create {
        synopsis {ztcl::train::model create ?-vocab N? ?-ctx N? ?-dim N? ?-heads N? ?-layers N? ?-seed N? ?-device cpu|gpu|auto?}
        summary {Makes a model with random weights from a seed.}
        description {The defaults are vocab 512, ctx 128, dim 128, heads 4, layers 2, seed 1, and device auto. The weights are normal with std 0.02, and the output matrices of each residual branch have std 0.02 / sqrt(2 layers). The gains of the layernorms are 1 and the biases 0. A seed gives the same weights in each build. `-device auto` puts the params on the GPU when the capability `gpu` is on and a GPU is usable.}
        returns {A model.}
        example {ztcl::train::model size [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 2 -layers 1]} {320}
        error {ztcl::train::model create -dim 6 -heads 4} {train model create: -dim 6 is not a multiple of -heads 4} {ZTCL TRAIN}

        option -vocab {
            value N
            type {integer}
            default {512}
            summary {Sets the count of tokens of the vocabulary.}
            description {It is the count of rows of the embedding matrix.}
            example {dict get [ztcl::train::model config [ztcl::train::model create -vocab 20 -ctx 4 -dim 4 -heads 1 -layers 1]] vocab} {20}
            error {ztcl::train::model create -vocab x} {train model create: the option -vocab needs a number, not "x"} {ZTCL TRAIN}
        }

        option -ctx {
            value N
            type {integer}
            default {128}
            summary {Sets the most tokens of a sequence.}
            description {It is the count of rows of the table of positions.}
            example {dict get [ztcl::train::model config [ztcl::train::model create -vocab 16 -ctx 8 -dim 4 -heads 1 -layers 1]] ctx} {8}
            error {ztcl::train::model create -ctx x} {train model create: the option -ctx needs a number, not "x"} {ZTCL TRAIN}
        }

        option -dim {
            value N
            type {integer}
            default {128}
            summary {Sets the width of the vectors of the model.}
            description {It is a multiple of `-heads`.}
            example {dict get [ztcl::train::model config [ztcl::train::model create -vocab 16 -ctx 4 -dim 8 -heads 1 -layers 1]] dim} {8}
            error {ztcl::train::model create -dim 6 -heads 4} {train model create: -dim 6 is not a multiple of -heads 4} {ZTCL TRAIN}
        }

        option -heads {
            value N
            type {integer}
            default {4}
            summary {Sets the count of attention heads.}
            description {Each head has `-dim` divided by N values, so `-dim` is a multiple of N.}
            example {dict get [ztcl::train::model config [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 2 -layers 1]] heads} {2}
            error {ztcl::train::model create -dim 6 -heads 4} {train model create: -dim 6 is not a multiple of -heads 4} {ZTCL TRAIN}
        }

        option -layers {
            value N
            type {integer}
            default {2}
            summary {Sets the count of layers of the model.}
            description {Each layer has an attention block and a feed-forward block.}
            example {dict get [ztcl::train::model config [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 3]] layers} {3}
            error {ztcl::train::model create -layers x} {train model create: the option -layers needs a number, not "x"} {ZTCL TRAIN}
        }

        option -seed {
            value N
            type {integer}
            default {1}
            summary {Sets the seed of the random weights.}
            description {A seed gives the same weights in each build.}
            example {expr {[ztcl::train::model params [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1 -seed 3]] eq [ztcl::train::model params [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1 -seed 3]]}} {1}
            error {ztcl::train::model create -seed x} {train model create: the option -seed needs a number, not "x"} {ZTCL TRAIN}
        }

        option -device {
            value cpu|gpu|auto
            type {cpu, gpu, or auto}
            default {auto}
            summary {Sets the device of the params.}
            description {`auto` puts the params on the GPU when the capability `gpu` is on and a GPU is usable.}
            example {ztcl::train::model device [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1 -device cpu]} {cpu}
            error {ztcl::train::model create -device tpu} {train model create: -device must be cpu, gpu, or auto} {ZTCL TRAIN}
        }
    }

    subcommand config {
        synopsis {ztcl::train::model config MODEL}
        summary {Gives the config of a model.}
        description {Gives the dict of vocab, ctx, dim, heads, and layers.}
        returns {A dict.}
        example {ztcl::train::model config [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 2 -layers 1]} {vocab 16 ctx 4 dim 4 heads 2 layers 1}
        error {ztcl::train::model config {}} {train model config: the value is not a model} {ZTCL TRAIN}
    }

    subcommand params {
        synopsis {ztcl::train::model params MODEL}
        summary {Gives the dict of the param tensors of a model.}
        description {The names are `emb`, `pos`, `gf`, `bf`, and for each layer l the names `lL.g1`, `lL.b1`, `lL.qH`, `lL.kH`, `lL.vH`, `lL.oH` (for each head H), `lL.bo`, `lL.g2`, `lL.b2`, `lL.w1`, `lL.c1`, `lL.w2`, and `lL.c2`. A script can add its own params to the dict, such as a head, and use them in a loss of `trainer step`.}
        returns {A dict of tensors.}
        example {lsort [dict keys [ztcl::train::model params [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1]]]} {bf emb gf l0.b1 l0.b2 l0.bo l0.c1 l0.c2 l0.g1 l0.g2 l0.k0 l0.o0 l0.q0 l0.v0 l0.w1 l0.w2 pos}
        error {ztcl::train::model params {}} {train model params: the value is not a model} {ZTCL TRAIN}
    }

    subcommand device {
        synopsis {ztcl::train::model device MODEL}
        summary {Gives the device of a model.}
        description {Gives `cpu` or `gpu`: the device of its params.}
        returns {cpu or gpu.}
        example {ztcl::train::model device [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1 -device cpu]} {cpu}
        error {ztcl::train::model device} {wrong # args: should be "ztcl::train::model device m"} {TCL WRONGARGS}
    }

    subcommand size {
        synopsis {ztcl::train::model size MODEL}
        summary {Gives the count of params of a model.}
        description {Gives the sum of the element counts of the param tensors.}
        returns {An integer.}
        example {ztcl::train::model size [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 2 -layers 1]} {320}
        error {ztcl::train::model size {}} {train model size: the value is not a model} {ZTCL TRAIN}
    }

    subcommand hidden {
        synopsis {ztcl::train::model hidden TAPE PARAMS CONFIG IDS}
        summary {Records the forward pass of a sequence on a tape.}
        description {Records the layers on TAPE with PARAMS, a dict of param nodes of the tape (`$tape params` or `$tape const` of each param), and gives the node of the hidden states (n by dim) after the last layernorm. A loss or a head of a script starts from this node.}
        returns {A node of the tape.}
        example {set m [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1]; set t [ztcl::tensor tape]; set P [dict map {k x} [ztcl::train::model params $m] {$t const $x}]; ztcl::tensor shape [$t value [ztcl::train::model hidden $t $P [ztcl::train::model config $m] {1 2 3}]]} {3 4}
        error {set m [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1]; set t [ztcl::tensor tape]; set P [dict map {k x} [ztcl::train::model params $m] {$t const $x}]; ztcl::train::model hidden $t $P [ztcl::train::model config $m] {1 2 3 4 5}} {train model hidden: the sequence has 5 tokens, and the context is 1 to 4} {ZTCL TRAIN}
    }

    subcommand embed {
        synopsis {ztcl::train::model embed TAPE PARAMS CONFIG IDS ?MASK?}
        summary {Records the mean of the hidden states of a sequence: one vector.}
        description {Gives the node of the mean of the rows of `hidden` (1 by dim), or with MASK (one weight for each token, such as 1 for a token and 0 for a pad) the sum of the rows times the weights over the sum of the weights.}
        returns {A node of the tape.}
        example {set m [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1]; set t [ztcl::tensor tape]; set P [dict map {k x} [ztcl::train::model params $m] {$t const $x}]; ztcl::tensor shape [$t value [ztcl::train::model embed $t $P [ztcl::train::model config $m] {1 2 3} {1 1 0}]]} {1 4}
        error {set m [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1]; set t [ztcl::tensor tape]; set P [dict map {k x} [ztcl::train::model params $m] {$t const $x}]; ztcl::train::model embed $t $P [ztcl::train::model config $m] {1 2 3} {0 0 0}} {train model embed: the mask has no weight} {ZTCL TRAIN}
    }

    subcommand loss {
        synopsis {ztcl::train::model loss MODEL BATCH ?-masks MASKS?}
        summary {Gives the mean loss of a batch, with no gradient: the eval loss.}
        description {BATCH is a list of sequences of at most ctx + 1 ids. The loss of a sequence is the mean cross-entropy of each next token, or with a mask of MASKS (one list of weights for the targets of each sequence) the weighted mean. Gives the mean over the sequences.}
        returns {A number.}
        example {format %.4f [ztcl::train::model loss [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] {{1 2 3 4 5}}]} {2.7827}
        error {ztcl::train::model loss [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] {{1 2 3 4 5 6}}} {train model loss: the sequence has 6 tokens, and the context is 1 to 5} {ZTCL TRAIN}
        option -masks {
            type {list of lists}
            summary {Sets the weight of the target of each sequence.}
        }
    }

    subcommand generate {
        synopsis {ztcl::train::model generate MODEL IDS COUNT ?-temp T? ?-topk K? ?-seed N?}
        summary {Adds COUNT ids after IDS, one at a time.}
        description {Runs the model on the last ctx ids and picks the next id: the most likely with `-temp 0`, else a sample of the softmax of the logits over T (1 by default), from the K most likely with `-topk K`. The sample of step i uses the seed N * 7919 + i, so a seed gives the same ids in each build.}
        returns {The list IDS with the new ids.}
        example {ztcl::train::model generate [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] {1 2} 3 -temp 0} {1 2 2 4 11}
        error {ztcl::train::model generate [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1] {1 99} 3} {train model hidden: a token is outside 0..15} {ZTCL TRAIN}
        option -temp {
            type {number}
            summary {Sets the temperature of the sample, and 0 picks the most likely id.}
        }
        option -topk {
            type {integer}
            summary {Samples from the K most likely ids.}
        }
        option -seed {
            type {integer}
            summary {Sets the seed of the sample.}
        }
    }
}
