# Speech to text

This folder turns recorded or live speech into text, on your own machine. It loads a speech model from its files and runs it with code written in Zig, with no Python and no outside library. Two families of models work: Cohere Transcribe 2 and OpenAI Whisper.

Scripts use it as `ztcl::speech`. C, Go, and Rust programs use the same core through a C library.

## How it works

Follow `$model transcribe talk.wav`:

1. The model was loaded before. `cmdLoad` in [cmd.zig](cmd.zig) read the config and the tokenizer, and mapped the weights file into memory. On a system other than Linux and macOS it reads a copy of the file. `Model.load` in [speech.zig](speech.zig) checked it all and picked the family.
2. `Model.transcribe` cuts a long recording into chunks, each at a quiet moment.
3. The samples of a chunk become a picture of the sound: how strong each pitch is at each moment. [features.zig](features.zig) does that for Cohere, and [whisper.zig](whisper.zig) has its own version.
4. The encoder of the family ([cohere.zig](cohere.zig) or [whisper.zig](whisper.zig)) reads that picture. The decoder then produces one token at a time, up to the token that ends the text. The heavy math is in [kernels.zig](kernels.zig).
5. [tokenizer.zig](tokenizer.zig) turns the tokens into text. When the caller asks for the time of each word, [align.zig](align.zig) finds them.

Live text (`$model stream`) is in [stream.zig](stream.zig). It waits for a voice, transcribes the current sentence again and again while you talk, and reports the words that stay the same.

## Where to look

| To change | Open |
|---|---|
| A method or an option of the Tcl command | [cmd.zig](cmd.zig) |
| Which models can be downloaded, and the download | the catalog in [speech.tcl](speech.tcl) |
| Add a family of models | `Family` and `Net` in [speech.zig](speech.zig), with a new file like [whisper.zig](whisper.zig) |
| How live text reacts to pauses | [stream.zig](stream.zig) |
| Speed | [kernels.zig](kernels.zig), and the inner loops in [matmul.zig](matmul.zig) |
| Which CPU gets which loops | [cpu.zig](cpu.zig), the `cpu_*.zig` files, and `speechModule` in [build.zig](../../build.zig) |
| The C library | [capi.zig](capi.zig), with its model in [src/api/speech.zig](../api/speech.zig) |

## What to watch out for

- Model files are untrusted. [safetensors.zig](safetensors.zig) checks each size and offset, and a family checks the shape of each tensor before it reads one.
- `speech.zig` must not import the interpreter, because the C library has none in it. What the core needs from Tcl, such as the compute limit, comes in through `Options`.
- The model points into the bytes of the weights. Keep them in memory until the model is closed.
- A stream does its work on a thread of its own. `feed` only copies the samples, and the results wait in a queue for `take`.
- The thread pool is the one of `ztcl::tensor` (`tensor/pool.zig`). The thread count must not change the result.
- The catalog fixes each model to one version, with the size and the hash of every file. Update them together.

## How to test it

`zig build test` runs the tests of each part, with no model. To test a real one, give a folder with the model files and a `sample.wav`:

```sh
ZTCL_SPEECH_MODEL=path/to/model zig build test
```

[tests/speech/stream.tcl](../../tests/speech/stream.tcl) measures the delay of live text, and [tests/speech/capi.c](../../tests/speech/capi.c) tests the C library, which `zig build libspeech` builds.

## Read more

- [The module page](../../docs/modules/speech.md)
- [The design and the layout of the models](../../docs/dev/transcribe.md)
