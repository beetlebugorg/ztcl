# The command reference: ztcl::train::sample. The format is in
# docs/dev/reference-format.md.

command ztcl::train::sample {
    area ztcl
    since 1.0.0-beta.12
    setup {package require ztcl::train}
    synopsis {ztcl::train::sample TOKENS N COUNT SEED}
    summary {Gives windows of N + 1 tokens at random offsets: a batch.}
    description {TOKENS is a list of ids or an i32 tensor. The offsets come from `ztcl::tensor rand` with SEED, so a seed gives the same batch in each build. Each window is an i32 tensor, the input of N tokens and the N targets of `trainer step`.}
    returns {A list of COUNT i32 tensors.}
    page modules/train/
    example {ztcl::train::sample {1 2 3 4 5 6 7 8} 3 2 7} {{tensor i32 4 {2 3 4 5}} {tensor i32 4 {1 2 3 4}}}
    error {ztcl::train::sample {1 2} 3 2 7} {train sample: the tokens have 2 ids, and a window needs 4} {ZTCL TRAIN}
}
