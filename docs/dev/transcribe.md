# Plan: speech to text in ztcl (`ztcl::speech`)

The module `ztcl::speech` loads the weights of a speech model and gives the text of an audio file or of a buffer of samples. All the code is Zig in `src/speech/`: the weights loader, the decode and the resample of the audio, the features, the kernels, the model, and the tokenizer. It starts no process, uses no Python, and makes no network connection.

## The first model: Cohere Transcribe 2

- Source: Hugging Face `CohereLabs/cohere-transcribe-2.0` (about 2B parameters) and `CohereLabs/cohere-transcribe-2.0-nano` (about 450M parameters). The repositories are not gated.
- License: Apache 2.0 (the model card and the tag `license:apache-2.0`). The license permits use, and ztcl copies no weights into the repository.
- Files: `model.safetensors` (BF16, one file), `config.json`, `tokenizer.json`, `processor_config.json`. The tensor names are the names of the training code (`encoder.pre_encode.*`, `transf_decoder._decoder.*`). The map to the names of `transformers` is in `conversion_mapping.py` of `transformers` (`cohere_asr_v2`).
- Reference code: `transformers`, `models/cohere_asr_v2/modeling_cohere_asr_v2.py` and `models/cohere_asr/feature_extraction_cohere_asr.py` (Apache 2.0). ztcl follows the math of these files. It copies no code.

### Architecture (the nano model; the 2B model has the same layout with other sizes)

1. Features: preemphasis 0.97, an STFT of 512 points with a symmetric Hann window of 400 samples, a hop of 160, and center padding of zeros. Power spectrum, 128 Slaney mel filters from 0 to 8 kHz, `log(x + 2^-24)`. Each mel bin is normalized by its mean and its standard deviation (divisor L - 1, plus 1e-5) over the L = samples / 160 valid frames.
2. Subsampling (factor 8): a Conv2d 1 to 256 channels (3x3, stride 2), SiLU, then two times a depthwise Conv2d (3x3, stride 2) and a pointwise Conv2d, with SiLU. The 256 x 16 values of each frame go through a linear layer to 768.
3. Encoder: 24 Conformer blocks. Each block has a SwiGLU feed-forward at half weight, self-attention (8 heads of 96, RMSNorm of q and k on each head, RoPE with theta 10,000), a convolution module (pointwise to 2 x 768, GLU, depthwise of 9, BatchNorm, SiLU, pointwise), and a second SwiGLU feed-forward at half weight. Each part has a pre-RMSNorm. A last RMSNorm.
4. Bridge: a linear layer 768 to 1,024 with no bias.
5. Decoder: 4 layers of 1,024, self-attention with 8 query heads and 4 key-value heads of 128 (GQA), RoPE, RMSNorm of q and k; cross-attention with 8 heads and RMSNorm of q and k; a SwiGLU MLP of 3,072. The output layer is the token embedding (tied).
6. Prompt: `▁ <|startofcontext|> <|startoftranscript|> <|pnc|> <|verbatim|> <|LANG|>`, with `<|unklang|>` to detect the language. Greedy decode to `<|endoftext|>`.
7. Tokens to text: SentencePiece BPE with byte fallback. The decode skips the special tokens, changes `▁` to a space, joins the bytes of `<0xNN>` tokens, and strips the first space.
8. Long audio: chunks of at most 35 s. A cut goes at the quietest window of 0.1 s in the last 5 s of a chunk, as in the reference.

## The Tcl API

```tcl
package require ztcl::speech
set m [ztcl::speech load PATH ?-threads N?]
$m transcribe FILE ?-language LANG? ?-mode verbatim|clean? ?-segments 1?
$m transcribe -samples TENSOR ?-rate HZ? ?-language LANG? ...
$m info        ;# dict: family, model, parameters, languages, rate
$m close
ztcl::speech families
```

- PATH is a folder with `config.json`, `tokenizer.json`, and the weights, or the path of the weights file in such a folder.
- `transcribe` gives the text. With `-segments 1` it gives a list of dicts `{start S end S text T}`, one for each chunk.
- `-samples` takes a tensor of f32 (`ztcl::tensor`) or a list of numbers, mono, at `-rate` (default 16,000).
- Later: `-timestamps` (the word heads of the weights: `aux_ctc.*`), `-stream CMD` (a call for each token), and `-device gpu` through the backend of `ztcl::tensor`.

## The Zig API

`src/speech/speech.zig` has the core with no dependency on the interpreter:

- `Model.load(gpa, folder_bytes)`: reads the config, picks the family from `model_type`, maps the weights, and checks each tensor.
- `Model.transcribe(gpa, samples, rate, options) ![]u8`.
- `Model.deinit()`.

`src/speech/cmd.zig` is the thin Tcl layer. `src/speech/capi.zig` is the C ABI of the same calls, in the library `libztcl-speech` (`zig build libspeech`), with the header `bindings/c/ztcl/speech.h`. `bindings/go/speech` (cgo) and `bindings/rust/speech` (the crate `ztcl-speech`) wrap the C ABI. Each binding has a test that loads the model of ZTCL_SPEECH_MODEL and skips without it, and `tests/speech/capi.c` is the C test.

## Model families

`family.zig` picks the code from `config.json` (`model_type`):

| model_type | Family | State |
|---|---|---|
| `cohere_asr_v2` | Cohere Transcribe 2 | first |
| `whisper` | OpenAI Whisper (encoder-decoder, 80 or 128 mel bins, GPT-2 BPE) | done (`whisper.zig`); `whisper-base` gives the sample |
| Parakeet and Canary (`.nemo`) | FastConformer with CTC, RNN-T, or AED | later |

The parts that the families share: the safetensors loader, the audio, the STFT and the mel bank, the matmul and attention kernels, RMSNorm and LayerNorm, RoPE, and the BPE decode.

## Speed

- The weights stay in a read-only map of the file. A matmul reads BF16 rows and widens them to f32 in vector registers. The weights are not copied.
- The kernels use `@Vector` of 16 lanes. A matmul computes 4 rows of the input against each weight row, so each weight row comes from memory one time for each 4 rows.
- The matmul splits the output columns over the threads of `ztcl::tensor` (`Interp.tensor_threads`, `tensor/pool.zig`).
- `-weights int8` makes int8 weights with a scale for each row. Each row of the input of a matmul goes to int8 too, with its own scale (`src/speech/matmul.zig`). On 202 sentences of LibriSpeech test-clean (every 13th), both forms have 79 wrong words of 4,027.
- Later: the GPU backend.
- Bench: the real-time factor (seconds of audio for each second of compute) on the sample of the model card and on 60 s of speech, with the nano model, on this host. The model card gives 8,120 RTFx for vLLM on an H100. A CPU target for the nano model is RTFx 10 or more with 8 threads.

## Security

- The weights file and the audio are hostile input. The safetensors parser checks the header length against the file size, each data offset against the data area, each shape product against overflow and against the byte count of the dtype, and the dtype names. The model checks the shape of each tensor that it uses against the config before the first read.
- The config values have bounds (layer counts, sizes, and heads) before an allocation.
- The WAV parser is `audio/sound.zig`, with a check of each chunk size.
- Fuzz tests: random and mutated headers for the safetensors parser and the tokenizer.
- The files open through the folder jail (`fsroot`), so they need the capability `file`. With no capability, `-samples` works and a path gives an error.
- The buffers come from the counting allocator of the interpreter, so the memory limit counts them. The weights map is outside the memory limit: it is a read-only map of a file. Each stage charges the compute limit before it runs, by its count of multiply-adds.

## Steps

1. Loader: safetensors, config, tokenizer (decode). Tests with small files that the test makes.
2. Front end: WAV to 16 kHz mono, the features. A test against the mel bank of the weights file.
3. Encoder.
4. Decoder and greedy search.
5. Command, docs, reference entry, changes file.
6. Long audio chunks, a bench, then the second family (Whisper).
