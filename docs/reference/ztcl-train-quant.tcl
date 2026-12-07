# The command reference: ztcl::train::quant. The format is in
# docs/dev/reference-format.md.

command ztcl::train::quant {
    area ztcl
    since 1.0.0-beta.12
    setup {package require ztcl::train}
    synopsis {ztcl::train::quant MATRIX}
    summary {Gives the int8 form of a matrix, with a scale for each row.}
    description {The scale of a row is its largest magnitude over 127 (1 for a row of zeros). Each element is x / scale rounded to the nearest integer, a half away from zero. `ztcl::tensor dequant BYTES SHAPE SCALES` gives the matrix back within half a scale for each element. The result is the same on each device and in each build.}
    returns {A list of the bytes (one signed byte for each element, row by row) and an f32 tensor of the scales.}
    page modules/train/
    example {lindex [ztcl::train::quant [ztcl::tensor of {{1 -0.5} {0 0.25}}]] 1} {tensor f32 2 {0.007874016 0.001968504}}
    example {binary scan [lindex [ztcl::train::quant [ztcl::tensor of {{1 -0.5} {0 0.25}}]] 0] c* q; set q} {127 -64 0 127}
    error {ztcl::train::quant [ztcl::tensor of {1 2}]} {train quant: the tensor needs rank 2} {ZTCL TRAIN}
}
