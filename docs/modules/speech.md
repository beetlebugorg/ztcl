# Module `ztcl::speech`

`ztcl::speech` loads a speech-to-text model and gives the text of a WAV file or of a buffer of samples. The weights loader, the audio decoder, the features, the kernels, and the tokenizer are native code of ztcl. The module starts no process and makes no network connection.

```tcl
package require ztcl::speech
set m [ztcl::speech load ~/models/cohere-transcribe-2.0-nano]
puts [$m transcribe talk.wav -language en]
foreach seg [$m transcribe long.wav -segments 1] {
    puts "[dict get $seg start]-[dict get $seg end]: [dict get $seg text]"
}
$m close
```

## Models

The family of a model comes from `model_type` in its `config.json`. `ztcl::speech families` lists the families of the build.

| Family | `model_type` | Models |
|---|---|---|
| Cohere Transcribe 2 | `cohere_asr_v2` | `CohereLabs/cohere-transcribe-2.0-nano` (450M parameters) and `CohereLabs/cohere-transcribe-2.0` (2B parameters) on Hugging Face, Apache 2.0 |

A model folder has `config.json`, `tokenizer.json`, and `model.safetensors`. ztcl does not download a model. Get the files from Hugging Face with a tool of your choice.

## The commands

- `ztcl::speech load PATH` gives a model command, such as `speech1`. PATH is the folder or its `.safetensors` file.
- `MODEL transcribe FILE ?OPTION VALUE ...?` gives the text of a WAV file.
- `MODEL transcribe -samples DATA ?-rate HZ? ...` gives the text of mono samples: a tensor of `ztcl::tensor` (f32 or f64, rank 1) or a list of numbers.
- The options: `-language LANG` (or `auto`, the default), `-mode verbatim|clean`, `-threads N`, and `-segments 1` for a list of dicts `{start S end S text T}`.
- `MODEL info` gives the family, the path, the count of parameters, the languages, the sample rate, and whether the weights are a map of the file.
- `MODEL close` frees the model.

The [reference](../reference/ztcl-speech.tcl) has each option.

## How it runs

1. The audio goes to 16 kHz mono. A WAV file uses the decoder and the resampler of `ztcl::audio`.
2. Audio over 35 seconds goes into chunks. A cut goes at the quietest 0.1 second in the last 5 seconds of a chunk.
3. Each chunk gets its log-mel features, one pass of the encoder, and a greedy decode of the tokens.
4. The text of the chunks joins with a space.

The matmul reads the BF16 weights from the map of the file and widens them to f32 in vector registers. It splits each matmul over the threads of `ztcl::tensor`. The count of threads does not change the result.

## Limits and capabilities

- `load` and `transcribe FILE` need the capability `file`, and each path stays inside the root folder. `transcribe -samples` needs no capability.
- The buffers of the model and of each run count against the memory limit. The map of the weights is a read-only map of the file and does not count.
- Each stage charges the compute limit before it runs, by its count of multiply-adds.
- The weights file, the config, the tokenizer, and the audio are checked as hostile input: each header, offset, and shape has a bound before a read.
- The module is in each native build. It is not in the WebAssembly builds.
