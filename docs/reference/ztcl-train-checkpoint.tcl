# The command reference: ztcl::train::checkpoint. The format is in
# docs/dev/reference-format.md.

command ztcl::train::checkpoint {
    area ztcl
    since 1.0.0-beta.12
    setup {package require ztcl::train}
    synopsis {ztcl::train::checkpoint save|load ?ARG ...?}
    summary {Gives a trainer as data for a file, and reads it back.}
    description {A checkpoint is a dict with the format `ztcl-train-1`, the config, the options, the step, and the bytes of each param and moment. The module reads and writes no file: a script with the capability `file` writes the data in binary mode.}
    returns {The result of the subcommand.}
    page modules/train/
    example {set tr [ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1]]; dict get [ztcl::train::checkpoint save $tr] format} {ztcl-train-1}
    error {ztcl::train::checkpoint bogus} {unknown or ambiguous subcommand "bogus": must be load, or save} {TCL LOOKUP SUBCOMMAND bogus}

    subcommand save {
        synopsis {ztcl::train::checkpoint save TRAINER}
        summary {Gives the data of a trainer.}
        description {Gives the checkpoint dict. A `load` of it gives a trainer with the same bits in each param and moment, so the next step gives the same result.}
        returns {A dict.}
        example {set tr [ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1]]; dict get [ztcl::train::checkpoint save $tr] format} {ztcl-train-1}
        error {ztcl::train::checkpoint save {}} {train checkpoint save: the value is not a trainer} {ZTCL TRAIN}
    }

    subcommand load {
        synopsis {ztcl::train::checkpoint load DATA ?-device cpu|gpu|auto?}
        summary {Gives the trainer of a checkpoint.}
        description {Puts each tensor on the device of `-device` (auto by default).}
        returns {A trainer.}
        example {set tr [ztcl::train::trainer create [ztcl::train::model create -vocab 16 -ctx 4 -dim 4 -heads 1 -layers 1]]; dict get [ztcl::train::checkpoint load [ztcl::train::checkpoint save $tr]] step} {0}
        error {ztcl::train::checkpoint load {format other}} {train checkpoint load: the data is not a checkpoint of ztcl::train} {ZTCL TRAIN}
        option -device {
            type {cpu, gpu, or auto}
            summary {Sets the device of the tensors.}
        }
    }
}
