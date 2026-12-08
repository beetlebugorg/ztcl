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
| OpenAI Whisper | `whisper` | `openai/whisper-tiny` to `openai/whisper-large-v3` in the safetensors layout of `transformers` on Hugging Face |

A model folder has `config.json`, `tokenizer.json`, and `model.safetensors`. ztcl does not download a model. Get the files from Hugging Face with a tool of your choice.

## The commands

- `ztcl::speech load PATH` gives a model command, such as `speech1`. PATH is the folder or its `.safetensors` file.
- `MODEL transcribe FILE ?OPTION VALUE ...?` gives the text of a WAV file.
- `MODEL transcribe -samples DATA ?-rate HZ? ...` gives the text of mono samples: a tensor of `ztcl::tensor` (f32 or f64, rank 1) or a list of numbers.
- The options: `-language LANG` (or `auto`, the default), `-mode verbatim|clean`, `-threads N`, `-segments 1` for a list of dicts `{start S end S text T}`, and `-words 1` for the timed words.
- `MODEL info` gives the family, the path, the count of parameters, the languages, the sample rate, whether the weights are a map of the file, and whether the model can time words.
- `MODEL close` frees the model.

The [reference](../reference/ztcl-speech.tcl) has each option.

## Word times

`-words 1` gives a list of dicts `{word W start S end E}`, with the times in seconds. With `-segments 1` too, each segment has a key `words` with its words.

```tcl
foreach w [$m transcribe talk.wav -language en -words 1] {
    puts [format "%6.2f %6.2f %s" [dict get $w start] [dict get $w end] [dict get $w word]]
}
```

A Cohere Transcribe 2 model has a CTC head on block 8 of its encoder (`aux_ctc.heads.8`, 80 ms frames) and an alignment tokenizer in `alignment_tokenizer/tokenizer.json`. `load` reads that file when the folder has it. The labels of each word come from that tokenizer, and a forced alignment of CTC puts them on the frames of the head. A word starts at its first label and ends at its last label. A word of punctuation only has no time. On the sample of the model card, the words come out in order with steps of 80 ms. The model also has a word boundary head of 10 ms, which this code does not use yet. A Whisper model has no word times yet.

## How it runs

1. The audio goes to 16 kHz mono. A WAV file uses the decoder and the resampler of `ztcl::audio`.
2. Audio over 35 seconds (30 seconds for Whisper) goes into chunks. A cut goes at the quietest 0.1 second in the last 5 seconds of a chunk.
3. Each chunk gets its log-mel features, one pass of the encoder, and a greedy decode of the tokens.
4. The text of the chunks joins with a space.

The matmul reads the BF16 weights from the map of the file and widens them to f32 in vector registers. It splits each matmul over the threads of `ztcl::tensor`. The count of threads does not change the result.

## The API in each language

The same native core (`src/speech/speech.zig`) has the same calls in each language: load a folder, transcribe a WAV file or samples, get the segments or the timed words, and close. The Tcl commands are a thin layer on it. The C ABI is in the library `libztcl-speech` (`zig build libspeech`, in `zig-out/lib`), and the Go and Rust packages wrap the C ABI.

Tcl:

```tcl
package require ztcl::speech
set m [ztcl::speech load cohere-transcribe-2.0-nano]
puts [$m transcribe talk.wav -language en -threads 8]
set words [$m transcribe talk.wav -language en -words 1]
$m close
```

Zig (`src/speech/speech.zig`; the caller reads or maps the files):

```zig
const speech = @import("speech/speech.zig");
const fold = @import("speech/fold.zig");

const m = try speech.Model.load(gpa, config_json, tokenizer_json, weights);
defer m.deinit();
try m.setAligner(alignment_tokenizer_json); // for the word times
const samples = try speech.monoOfWav(gpa, wav_bytes); // 16 kHz mono
defer gpa.free(samples);
const segs = try m.transcribe(gpa, samples, .{ .language = "en", .threads = 8, .words = true, .fold = fold.word });
defer speech.freeSegments(gpa, segs);
for (segs) |s| for (s.words) |w| std.debug.print("{d:.2} {s}\n", .{ w.start, w.text });
```

C (`bindings/c/ztcl/speech.h`):

```c
ztcl_speech *m;
if (ztcl_speech_load_dir("cohere-transcribe-2.0-nano", &m) == ZTCL_SPEECH_OK) {
    ztcl_speech_options o = { .language = "en", .threads = 8 };
    char *text; size_t len;
    if (ztcl_speech_transcribe_wav(m, wav, wav_len, &o, &text, &len) == ZTCL_SPEECH_OK) {
        printf("%.*s\n", (int)len, text);
        ztcl_speech_free_text(text, len);
    }
    ztcl_speech_segment *w; size_t n;
    if (ztcl_speech_words(m, samples, count, 16000, &o, &w, &n) == ZTCL_SPEECH_OK) {
        for (size_t i = 0; i < n; i++) printf("%.2f %.*s\n", w[i].start, (int)w[i].len, w[i].text);
        ztcl_speech_free_segments(w, n);
    }
    ztcl_speech_close(m);
}
```

Go (`bindings/go/speech`, module `github.com/beetlebugorg/ztcl/bindings/go`):

```go
m, err := speech.LoadDir("cohere-transcribe-2.0-nano")
if err != nil {
    log.Fatal(err)
}
defer m.Close()
text, err := m.TranscribeWAV(wav, &speech.Options{Language: "en", Threads: 8})
words, err := m.Words(samples, 16000, &speech.Options{Language: "en"})
```

Rust (`bindings/rust/speech`, crate `ztcl-speech`; set `ZTCL_LIB_DIR` to the folder of the library):

```rust
let m = ztcl_speech::Model::load_dir("cohere-transcribe-2.0-nano")?;
let o = ztcl_speech::Options { language: Some("en".into()), threads: 8, ..Default::default() };
let text = m.transcribe_wav(&std::fs::read("talk.wav")?, &o)?;
let words = m.words(&samples, 16000, &o)?;
```

The C ABI has no folder jail: the caller picks the paths. `ztcl_speech_load` takes the bytes of the three files for a caller that reads the files itself, and `ztcl_speech_set_aligner` adds the alignment tokenizer.

## Limits and capabilities

- `load` and `transcribe FILE` need the capability `file`, and each path stays inside the root folder. `transcribe -samples` needs no capability.
- The buffers of the model and of each run count against the memory limit. The map of the weights is a read-only map of the file and does not count.
- Each stage charges the compute limit before it runs, by its count of multiply-adds.
- The weights file, the config, the tokenizer, and the audio are checked as hostile input: each header, offset, and shape has a bound before a read.
- The module is in each native build. It is not in the WebAssembly builds.
