# Module `ztcl::speech`

`ztcl::speech` loads a speech-to-text model and gives the text of a WAV file or of a buffer of samples. The weights loader, the audio decoder, the features, the kernels, and the tokenizer are native code of ztcl. The module starts no process. It makes a network connection only in `fetch`, and only with the capability `socket`.

## Quick start

The text of a WAV file:

```tcl
package require ztcl::speech
puts [ztcl::speech transcribe talk.wav]
```

The live text of the microphone:

```tcl
package require ztcl::speech
ztcl::speech listen -command puts
vwait forever
```

Run each script with the capabilities and the network policy of the first download:

```sh
ztcl --allow file,channels,socket,audio,mic,event --net 'allow=huggingface.co:443,*.hf.co:443' talk.tcl
```

The first call downloads the default model into the cache (the section [The catalog and the cache](#the-catalog-and-the-cache)), and the next calls load it from the cache with no network. `-model NAME` picks another model, such as `whisper-base`. The language is `auto` by default, and Cohere Transcribe 2 gives the text with punctuation and case.

For more control, load a model and call its methods:

```tcl
package require ztcl::speech
set m [ztcl::speech load cohere-transcribe-2.0-nano]
puts [$m transcribe talk.wav -language en]
foreach seg [$m transcribe long.wav -segments 1] {
    puts "[dict get $seg start]-[dict get $seg end]: [dict get $seg text]"
}
$m close
```

## Commands

Each command links to its page in the command reference, with each option, the errors, and the examples.

[//]: # (commands ztcl::speech)
[//]: # (end commands)

## Models

The family of a model comes from `model_type` in its `config.json`. `ztcl::speech families` lists the families of the build.

| Family | `model_type` | Models |
|---|---|---|
| Cohere Transcribe 2 | `cohere_asr_v2` | `CohereLabs/cohere-transcribe-2.0-nano` (450M parameters) and `CohereLabs/cohere-transcribe-2.0` (2B parameters) on Hugging Face, Apache 2.0 |
| OpenAI Whisper | `whisper` | `openai/whisper-tiny` to `openai/whisper-large-v3` in the safetensors layout of `transformers` on Hugging Face |

A model folder has `config.json`, `tokenizer.json`, and `model.safetensors`.

## The catalog and the cache

`ztcl::speech models` lists the models that ztcl can download: `cohere-transcribe-2.0-nano`, `whisper-tiny`, `whisper-base`, and `whisper-small`. The catalog pins each model to one commit of its repository on Hugging Face, with the size and the SHA-256 of each file. `ztcl::speech fetch NAME` downloads the files into the cache folder, and `ztcl::speech load NAME` loads them. `load` of a name of the catalog that is not in the cache downloads it first.

```tcl
# ztcl --allow file,channels,socket --net 'allow=huggingface.co:443,*.hf.co:443' fetch.tcl
package require ztcl::speech
ztcl::speech fetch whisper-base -progress {apply {d {
    puts -nonewline "\r[dict get $d file] [dict get $d done]/[dict get $d total]"
    flush stdout
}}}
```

- The cache folder is `speech` in the data folder of `ztcl::appdata ztcl`, such as `~/.local/share/ztcl/speech` on Linux. `ztcl::speech cache DIR` sets another folder.
- A download goes to a file `.part` first, and goes on from its end after a stop. A file gets its name only after the check of its size and its SHA-256.
- The default model is `cohere-transcribe-2.0-nano`, and `whisper-base` on Android and iOS. `fetch` with no name downloads the default model.

With no network, download the files on another machine, copy the folder, and import it:

```tcl
ztcl::speech import /media/usb/cohere-transcribe-2.0-nano
set m [ztcl::speech load cohere-transcribe-2.0-nano]
```

`import` checks the files of a name of the catalog against the catalog. A folder with another name goes into the cache with no check, and `load NAME` loads it too.

## The commands

- `ztcl::speech transcribe FILE ?-model NAME? ?OPTION VALUE ...?` and `ztcl::speech transcribe -samples DATA ...` give the text with a model that loads once: the default model, or NAME. The options are the options of `MODEL transcribe`.
- `ztcl::speech listen ?-model NAME? ?-command CMD? ?-partial CMD? ?-final CMD? ?-language LANG? ?-device NAME? ?-silence MS?` opens the microphone and a stream, and gives a listener command with `stop` and `info`. `-command` gets the text of each final result, and `-partial` and `-final` get the dicts of the stream.

- `ztcl::speech load PATH ?-weights file|int8?` gives a model command, such as `speech1`. PATH is the folder or its `.safetensors` file, or a name of the catalog or of the cache. `-weights int8` turns the big weight matrices into int8 with one scale for each output channel. The matmul reads a quarter of the bytes of f32 and half of the bytes of BF16, and the text changes little. `-weights file` (the default) uses the weights of the file as they are.
- `MODEL transcribe FILE ?OPTION VALUE ...?` gives the text of a WAV file.
- `MODEL transcribe -samples DATA ?-rate HZ? ...` gives the text of mono samples: a tensor of `ztcl::tensor` (f32 or f64, rank 1) or a list of numbers.
- The options: `-language LANG` (or `auto`, the default), `-mode verbatim|clean`, `-threads N`, `-segments 1` for a list of dicts `{start S end S text T}`, and `-words 1` for the timed words.
- `MODEL info` gives the family, the path, the count of parameters, the languages, the sample rate, whether the weights are a map of the file, whether the model can time words, and the form of the weights (`file` or `int8`).
- `MODEL stream ?OPTION VALUE ...?` gives a stream command for live text. The section [Live text](#live-text) has its methods.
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

The matmul reads the BF16 weights from the map of the file and widens them to f32 in vector registers. With `-weights int8`, the weights and the input of each matmul are int8, and the sums are integers: for a Cohere Transcribe 2 model this is about 3 times faster. The program picks the loops for its CPU when it runs: AVX-512 with VNNI, AVX-VNNI, or AVX2 on x86-64, the dot product on arm64, and a plain form for each other CPU. The work goes over the threads of `ztcl::tensor`. The count of threads does not change the result.

## Live text

`MODEL stream` gives the text of a stream of samples while it comes in, such as the audio of a microphone. A worker thread decodes the audio, so `feed` does not wait, and the event loop runs the scripts of the results.

```tcl
set s [$m stream -rate 48000 -language en \
    -partial {apply {d {puts -nonewline "\r[dict get $d text]"}}} \
    -final {apply {d {puts "\r[dict get $d text]"}}}]
# Each block of samples, for example each 20 ms of a microphone:
$s feed $block
# At the end:
$s flush
$s close
```

- `-rate HZ` is the rate of the samples of `feed` (16000 by default). A resampler in the stream takes them to 16 kHz.
- `-language`, `-mode`, and `-threads` are the same as for `transcribe`.
- `-step MS` (600 by default) is the new audio between two passes. `-silence MS` (300 by default) is the silence that ends an utterance.
- `-partial SCRIPT` and `-final SCRIPT` run with a dict appended: `text`, and `start` and `end` in seconds of the stream. A partial text can still change. A final text does not change.
- `-end SCRIPT` runs once for each utterance, at its endpoint after the silence of `-silence`, with the same dict: the text of the whole utterance, and `end` at the end of its last frame with voice. With `-end`, no text is final before the end of its utterance: the words of each pass go out as partial text, and `-final` does not run. An app that talks back starts its answer from `-end`.
- `STREAM feed DATA` adds samples: a tensor of f32 or f64 of rank 1, or a list of numbers.
- `STREAM flush` ends the utterance at the end of the samples, waits for its text, and runs the scripts at once. It needs no event loop.
- `STREAM info` gives `seconds`, `passes`, and `pass` (the time of the last pass in milliseconds).
- `STREAM close` stops the worker.

How the stream works:

1. A voice detector looks at each 20 ms of audio: its energy against a floor of the noise, and its count of sign changes for the sounds of "s" and "f". Two frames with voice start an utterance. The utterance keeps the 300 ms before it.
2. After each step of new audio, the worker decodes all of the utterance again. It skips a pass when the last pass, scaled to the new length, takes more than 2 steps. So a slow machine gets fewer partial texts and no queue. When a pass takes more than half a step and the model can time words, the next pass reads only the audio from the second last fixed word on. So the time of a pass follows the new audio, and the live text goes on in a long utterance with no pause. A Whisper model has no word times, so there the live text of a slow machine can stop until the endpoint.
3. Local agreement: the words that two passes in a row agree on, from the start, go out as final text. The other words go out as partial text.
4. An endpoint comes after the silence of `-silence`, or when an utterance is 25 seconds long. The text of the endpoint is a decode of the utterance up to 200 ms after its last frame with voice. Its words after the final words go out as final text. The `end` of that text is the end of the last frame with voice.
5. The pass of the endpoint starts early: after 200 ms of silence, the worker decodes the same audio as the endpoint, when a pass takes less than a step. A partial pass that still runs after 100 ms of silence stops. When the silence reaches `-silence` with no new voice, the endpoint uses that text. No partial pass starts after the voice stops.

The event loop wakes at most once each 20 ms while a stream is open. The latency from the end of the speech to its final text is the larger of `-silence` and 200 ms plus one pass over the utterance. Each pass checks the tokens of the pass before it in one go, so its decoder has little to do. `tests/speech/stream.tcl` measures the latency with a folder of spoken sentences, fed at the speed of the audio. A pass of Whisper always reads 30 seconds of audio, so a Cohere Transcribe 2 model is the better choice for live text.

## The API in each language

The same native core (`src/speech/speech.zig`) has the same calls in each language: load a folder, transcribe a WAV file or samples, get the segments or the timed words, and close. The Tcl commands are a thin layer on it. The C ABI is in the library `libztcl-speech`, and the Go and Rust packages wrap the C ABI.

The speech SDK of a release has the library, the C header, the Go package, the Rust crate, and a pkg-config file ([SDKs](../sdks.md)). Install it and set the paths of the build tools:

```sh
ztcl sdk install speech
eval "$(ztcl sdk env speech)"
```

From the source, `zig build libspeech` builds the library into `zig-out/lib`.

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

Rust (`bindings/rust/speech`, crate `ztcl-speech`; `ztcl sdk env speech` sets `ZTCL_LIB_DIR` to the folder of the library):

```rust
let m = ztcl_speech::Model::load_dir("cohere-transcribe-2.0-nano")?;
let o = ztcl_speech::Options { language: Some("en".into()), threads: 8, ..Default::default() };
let text = m.transcribe_wav(&std::fs::read("talk.wav")?, &o)?;
let words = m.words(&samples, 16000, &o)?;
```

Live text has the same shape in each language: open a stream on a model, feed samples, take the next text with a wait, flush, and close. C has `ztcl_speech_stream_open`, `_feed`, `_flush`, `_next`, and `_close`. Go has `Model.Stream` with `Feed`, `Flush`, `Next`, and `Close`. Rust has `Model::stream`, whose `Stream` borrows the model, with `feed`, `flush`, and `next`. Close each stream of a model before the model.

The C ABI has no folder jail: the caller picks the paths. `ztcl_speech_load` takes the bytes of the three files for a caller that reads the files itself, and `ztcl_speech_set_aligner` adds the alignment tokenizer.

## Limits and capabilities

- `load` and `transcribe FILE` need the capability `file`, and each path stays inside the root folder. `fetch` needs `file` and `socket`, and a network policy that allows `huggingface.co` and `*.hf.co`. The cache folder is outside the root folder only in host mode. `transcribe -samples` and `stream` need no capability. The scripts of a stream run from the event loop, or at `flush` with no event loop.
- The worker of a stream has its buffers outside the memory limit: at most 10 minutes of audio that waits, and one utterance of at most 25 seconds. The stream charges the compute limit of the work of the worker when the event loop or `flush` runs its scripts.
- The buffers of the model and of each run count against the memory limit. The map of the weights is a read-only map of the file and does not count.
- Each stage charges the compute limit before it runs, by its count of multiply-adds.
- The weights file, the config, the tokenizer, and the audio are checked as hostile input: each header, offset, and shape has a bound before a read.
- The module is in each native build. It is not in the WebAssembly builds.
