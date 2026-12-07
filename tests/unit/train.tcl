# Tests of the module ztcl::train (src/tensor/train.tcl): the tokenizer,
# the model, the trainer, the checkpoints, and the export. The format and
# the options of `test` are at the top of src/testhost.zig.

set setup {
    package require ztcl::train
    namespace path ::ztcl::train
    set text [string repeat "the cat sat on the mat. the dog sat on the log. " 6]
    proc small {{seed 1}} { model create -vocab 280 -ctx 8 -dim 8 -heads 2 -layers 1 -seed $seed -device cpu }
    proc steps {tr ids n args} {
        for {set s 0} {$s < $n} {incr s} { lassign [trainer step $tr [sample $ids 8 2 $s] {*}$args] tr loss }
        list $tr $loss
    }
}

test train/bpe-roundtrip {
    set tok [bpe learn "naïve café, naïve café! 日本 日本" -vocab 270]
    set s "café naïve 日本 x"
    list [expr {[bpe decode $tok [bpe encode $tok $s]] eq $s}] [expr {[llength [bpe encode $tok $s]] < [string length [encoding convertto utf-8 $s]]}]
} {1 1} -setup $setup -needs module:ztcl::train -allow channels
test train/bpe-same {expr {[bpe learn $text -vocab 280] eq [bpe learn $text -vocab 280]}} 1 -setup $setup -needs module:ztcl::train
test train/bpe-bad-utf8 {bpe decode {merges {}} {104 255 105}} h�i -setup $setup -needs module:ztcl::train

test train/learns {
    set tok [bpe learn $text -vocab 280]
    set ids [bpe encode $tok $text]
    set tr [trainer create [small] -lr 0.01 -warmup 2 -steps 25]
    set l0 [model loss [trainer model $tr] [sample $ids 8 4 100]]
    lassign [steps $tr $ids 25] tr loss
    set l1 [model loss [trainer model $tr] [sample $ids 8 4 100]]
    expr {$l1 < 0.7 * $l0}
} 1 -setup $setup -needs module:ztcl::train

test train/same-bits {
    set ids [bpe encode [bpe learn $text -vocab 280] $text]
    lassign [steps [trainer create [small]] $ids 3] a
    lassign [steps [trainer create [small]] $ids 3] b
    expr {[checkpoint save $a] eq [checkpoint save $b]}
} 1 -setup $setup -needs module:ztcl::train

test train/checkpoint {
    set ids [bpe encode [bpe learn $text -vocab 280] $text]
    lassign [steps [trainer create [small] -warmup 1] $ids 2] tr
    set tr2 [checkpoint load [checkpoint save $tr] -device cpu]
    lassign [trainer step $tr [sample $ids 8 2 9]] a la
    lassign [trainer step $tr2 [sample $ids 8 2 9]] b lb
    list [expr {$la == $lb}] [expr {[checkpoint save $a] eq [checkpoint save $b]}] [dict get $b step]
} {1 1 3} -setup $setup -needs module:ztcl::train

test train/generate {
    set m [small]
    list [expr {[model generate $m {1 2} 5 -seed 4] eq [model generate $m {1 2} 5 -seed 4]}] [llength [model generate $m {1 2} 9 -topk 3]]
} {1 11} -setup $setup -needs module:ztcl::train

test train/masks {
    set m [small]
    set a [model loss $m {{1 2 3 4}} -masks {{1 1 1}}]
    set b [model loss $m {{1 2 3 4}}]
    set c [model loss $m {{1 2 3 4}} -masks {{0 0 1}}]
    list [expr {abs($a - $b) < 1e-6}] [expr {$c != $b}]
} {1 1} -setup $setup -needs module:ztcl::train

test train/batchloss {
    # A contrastive loss on the embeddings of the sequences of a batch,
    # with a trainable table added to the params.
    proc nce {T P cfg batch} {
        set rows {}
        foreach s $batch { lappend rows [model embed $T $P $cfg $s] }
        set q [$T concat {*}$rows]
        $T infonce $q [$T rows [dict get $P table] 0 [expr {[llength $batch] - 1}]] -tau 0.1
    }
    set m [small]
    dict set m params table [ztcl::tensor randn {4 8} -seed 3 -std 0.1]
    set tr [trainer create $m -lr 0.01 -warmup 1]
    set b {{1 2 3} {4 5 6} {7 8 9} {10 11 12}}
    lassign [trainer step $tr $b -batchloss nce] tr l0
    for {set i 0} {$i < 15} {incr i} { lassign [trainer step $tr $b -batchloss nce] tr l }
    list [expr {$l < $l0}] [dict exists [model params [trainer model $tr]] table]
} {1 1} -setup $setup -needs module:ztcl::train

test train/distill {
    set ids [bpe encode [bpe learn $text -vocab 280] $text]
    lassign [steps [trainer create [model create -vocab 280 -ctx 8 -dim 16 -heads 2 -layers 1 -device cpu] -lr 0.01 -warmup 1] $ids 10] big
    set big [trainer model $big]
    set tr [trainer create [small 2] -lr 0.01 -warmup 1]
    lassign [trainer step $tr [sample $ids 8 2 0] -teacher $big -alpha 0.3 -tau 2] tr l0
    lassign [steps $tr $ids 10 -teacher $big -alpha 0.3 -tau 2] tr l1
    expr {$l1 < $l0}
} 1 -setup $setup -needs module:ztcl::train
test train/distill-vocab {
    trainer step [trainer create [small]] {{1 2 3}} -teacher [model create -vocab 300 -ctx 8 -dim 8 -heads 2 -layers 1]
} -error {train trainer step: the teacher has the vocabulary 300, and the model 280} -setup $setup -needs module:ztcl::train

test train/quant {
    set x [ztcl::tensor randn {7 33} -seed 5]
    lassign [quant $x] b s
    set y [ztcl::tensor dequant $b {7 33} $s]
    set err [ztcl::tensor sub [ztcl::tensor abs [ztcl::tensor sub $y $x]] [ztcl::tensor mul [ztcl::tensor reshape $s {7 1}] 0.5001]]
    list [string length $b] [expr {[ztcl::tensor item [ztcl::tensor max $err]] <= 0}]
} {231 1} -setup $setup -needs module:ztcl::train

test train/lr {
    set tr [trainer create [small] -lr 0.01 -minlr 0.001 -warmup 10 -steps 110]
    lmap s {1 10 60 110 200} { format %.4f [trainer lr $tr $s] }
} {0.0010 0.0100 0.0055 0.0010 0.0010} -setup $setup -needs module:ztcl::train

test train/not-a-model {model size {a b}} -error {train model size: the value is not a model} -setup $setup -needs module:ztcl::train
