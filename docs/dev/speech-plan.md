# Plan: make `ztcl::speech` the best local speech to text

Issue [#2012](https://github.com/beetlebugorg/ztcl/issues/2012). This page measures `ztcl::speech` against the best local speech-to-text tools, and gives a ranked list of pull requests that closes each gap. [transcribe.md](transcribe.md) has the design of the module as it is.

## Where we stand

### The test

- Box: Intel Core i7-6700K, 4 cores and 8 threads at 4.2 GHz, 46 GB of memory, Linux. An RTX 4070 is present. No tool in this test used it.
- Other work ran on the box during the test: a load average of 11 to 14 from other sessions. So each time is slower than on an idle box, and the times have noise. All tools ran in one sequence under the same load, with 4 threads each. 8 threads on this busy box were slower than 4 threads for whisper.cpp.
- Test set: 26 utterances of LibriSpeech test-clean (186 s of audio), every 104th file in sorted order. The text goes to one form before the count: upper case, with no punctuation but the apostrophe. The set has 500 words, so one word is 0.2% of WER, and a difference of less than 1 point is noise. `tools/bench/speech-wer.tcl` makes the count for each tool.
- Make the set:

  ```sh
  curl -LO https://www.openslr.org/resources/12/test-clean.tar.gz
  tar xzf test-clean.tar.gz
  find LibriSpeech/test-clean -name '*.flac' | sort | awk 'NR%26==1' | awk 'NR%4==1' > subset.txt
  # For each FLAC: ffmpeg -i F -ar 16000 -ac 1 -c:a pcm_s16le wav/ID.wav, and its line of the .trans.txt into refs.txt
  ```

### Measured on this box

Greedy search for each tool, English set, 4 threads. RTFx is the seconds of audio for each second of compute (higher is faster). The memory is the peak RSS of the process, with the pages of a map of the weights.

| Tool | Model | Files | WER | RTFx | Memory |
|---|---|---|---|---|---|
| whisper.cpp (commit 45acbba, `-bs 1 -bo 1`) | ggml base, f16 | 148 MB | 6.00% | 1.5 (with the load) | 248 MB |
| faster-whisper 1.2.1, CTranslate2 4.9.2 | base, f16 file, `compute_type int8` | 148 MB | 6.40% | 1.6 | 366 MB |
| `ztcl::speech` | whisper-base, f32 file | 290 MB | 6.20% | 0.8 | 377 MB |
| `ztcl::speech` | whisper-base, `-weights int8` | 290 MB | 6.20% | 0.5 | 425 MB |
| `ztcl::speech` | cohere-transcribe-2.0-nano, BF16 file | 912 MB | 2.40% | 1.1 | 994 MB |
| `ztcl::speech` | cohere-transcribe-2.0-nano, `-weights int8` | 912 MB | 2.40% | 2.0 | 1,162 MB |

- The load average went from 11 to 22 during the runs, so a difference of RTFx under about 30% is noise. The int8 run of Whisper had the highest load.
- On the same Whisper base model, `ztcl::speech` has the same WER as whisper.cpp and faster-whisper, at about half their speed.
- Cohere Transcribe 2 nano with int8 weights is faster than whisper.cpp with Whisper base, and has less than half its WER. Its cost is the size: 912 MB of files and about 1 GB of memory.

### Published numbers

These numbers come from the pages of each project. I did not run these tools.

| Tool and model | Params | Test-clean WER | License | Source |
|---|---|---|---|---|
| Whisper tiny.en | 39M | 5.66% | MIT | Moonshine paper, arXiv 2410.15608 |
| Whisper base.en | 74M | 4.25% | MIT | Moonshine paper |
| Moonshine tiny | 27M | 4.52% | MIT | Moonshine paper |
| Moonshine base | 61M | 3.23% | MIT | Moonshine paper |
| NVIDIA Parakeet TDT 0.6B v2 | 600M | 1.69% (RTFx 3,380 on a GPU, batch 128) | CC-BY-4.0 | model card on Hugging Face |
| Vosk small en-us 0.15 | 40 MB | 9.85% | Apache 2.0 | alphacephei.com/vosk/models |
| Vosk en-us 0.22 | 1.8 GB | 5.69% | Apache 2.0 | alphacephei.com/vosk/models |
| Cohere Transcribe 2 nano | 450M | not published; 5.77% mean of 9 sets of the Open ASR Leaderboard | Apache 2.0 | model card on Hugging Face |

whisper.cpp gives its memory as about 388 MB for base and 142 MiB on disk (its README).

### Setup steps to the first text

| Tool | Steps |
|---|---|
| whisper.cpp | 4: clone, `cmake` build, a script that downloads a model, run `whisper-cli` on a 16 kHz WAV file |
| faster-whisper | 2: `pip install faster-whisper`, 3 lines of Python. The first run downloads the model. The install failed on Python 3.14 in this test (PyAV); a venv of Python 3.12 worked. |
| Moonshine | 2: `pip install`, 2 lines of Python, with a download at the first run (model card) |
| Vosk | 3: `pip install vosk`, download and unpack a model, a script |
| `ztcl::speech` now | 4: get the `ztcl` program, find the model on Hugging Face, download 3 files by hand into a folder, write 3 lines of Tcl with `load` and `transcribe` |

### Live latency

The time from the end of the speech to its final text, `tests/speech/stream.tcl`, Cohere Transcribe 2 nano, on this busy box (from #2002 and #2009): a median of 2.0 s (int8) to 3.5 s (BF16). The cause: the stream waits 400 ms of silence, then decodes all of the utterance again. A partial pass that runs at the end of the speech delays the endpoint more. whisper.cpp `stream` and faster-whisper have the same design (a new pass over a window of audio), with no published latency. Moonshine has variable-length input for short passes.

### The gaps

1. Setup: no default model, no download, no cache. Four manual steps before the first text.
2. API: two calls (`load`, then `transcribe`) for the common case, and no one-line microphone call.
3. Live latency: 2 to 3.5 s. The target is a median under 300 ms from the end of the speech to the final text, on an idle box of this class, with the default model.
4. Speed: the Whisper path of `ztcl::speech` is at about half the speed of whisper.cpp. int8 gives no gain on Whisper. The weights of nano are 912 MB, and a phone or a browser needs a smaller default.
5. Accuracy: Parakeet TDT 0.6B has a published WER of 1.69%, the best of the tools here. Its encoder is a FastConformer, the same layout as the encoder of Cohere Transcribe 2, which ztcl already runs.
6. Platforms: no speech in the wasm builds. The microphone has no backend on macOS and iOS, and the static `ztcl` release for Linux has no ALSA (no libc for `dlopen`).
7. Front ends: no CLI, TUI, or GUI. No JSON output for agents and no MCP server.
8. Docs: the page starts with `load` of a folder that the user must make.

## Microphone backends

| Platform | Backend of `ztcl::audio listen` | State |
|---|---|---|
| Linux | ALSA through `dlopen` of `libasound.so.2` (PipeWire and PulseAudio give the PCM `default`) | In ztk and a `ztcl` build with libc. The static release has no libc, so it gives `ZTCL AUDIO UNAVAILABLE`. |
| Windows | WASAPI, shared mode | Done in #2008 |
| macOS | CoreAudio (AudioQueue or AUHAL input) | Gap: output only |
| iOS | AVAudioSession and an AudioUnit of RemoteIO | Gap |
| Android | AAudio | Done in #2004 |
| Browser | `getUserMedia` and an AudioWorklet in `ztcl-host.wasm` | Done in #2005. The resample from 48 kHz to 16 kHz has no low-pass filter, so it aliases. |

## The ranked list of pull requests

Each item is one pull request. The order puts ease of use first, then latency, then speed and accuracy, then the other places. A number in the item is a measure to state in the pull request.

### Ease of use

1. **Model catalog, fetch, and cache.** `ztcl::speech models` lists the known models: name, family, size, license, the files with their URLs and SHA-256, and the platforms where the model is the default. `ztcl::speech fetch ?NAME? ?-progress CMD?` downloads the files of a model with a small HTTP/1.1 client over `ztcl::tls socket` into the cache (`ztcl::appdata ztcl`/`speech/NAME`), checks each hash, and gives the folder. `ztcl::speech import PATH` copies a folder or an archive into the cache for a box with no network. `load NAME` takes a name of the catalog as well as a path. It needs `file`, and `socket` with a network policy that has the hosts of Hugging Face. Without them, the error names the offline path. The default: Cohere Transcribe 2 nano int8 on a desktop, Whisper base on a phone and in a browser, until a smaller model of item 9 comes.
2. **One-line calls.** `ztcl::speech transcribe FILE ?-model NAME? ...` and `ztcl::speech listen ?-command CMD? ?-partial CMD? ?-final CMD?`. They load the default model once and keep it. `listen` opens the microphone with `ztcl::audio listen` and feeds a stream. Defaults: language `auto`, punctuation and case on, the voice detector of the stream on.
3. **The CLI `ztcl speech`.** `ztcl speech FILE ...` prints the text. `ztcl speech listen` shows live text in the terminal: the partial text in grey on one line, the final text on new lines. `ztcl speech models` and `ztcl speech fetch NAME` show a bar of progress. `--json` gives one JSON object for each line: `{"type":"partial"|"final","text":..,"start":..,"end":..,"words":[..],"confidence":..}`. `confidence` is the mean probability of the tokens, which needs the probabilities from the greedy search.
4. **Docs page.** A rewrite of `docs/modules/speech.md`: a quick start of 3 lines, the models and the cache, notes for each platform (from the table above), the API in Tcl, C, Go, and Rust, and a link to the live demo.

### Live latency

5. **A final pass at the start of the silence.** When the voice stops for 100 ms, the worker decodes the utterance up to that point at once. When the silence reaches `-silence`, and no voice came, that text is the final text with no new pass. A partial pass stops being a delay: no partial pass starts after the voice stops. The default `-silence` goes to 300 ms. Measure: the latency of `tests/speech/stream.tcl` before and after, median and maximum.
6. **Fast partial text from the CTC head.** Cohere Transcribe 2 has a CTC head on block 8 of 24 of its encoder (`aux_ctc.heads.8`), which the word times use now. A partial pass runs only 8 blocks and a greedy CTC decode: about a third of the encoder and no decoder. The full pass runs only at the endpoint and for local agreement. Measure: the pass time of a partial, and the WER of the CTC text on the test set.
7. **Encoder reuse between passes (Q346).** The encoder of Cohere Transcribe 2 has full attention, so a pass cannot reuse the frames of the last pass. Test a limited context: chunks of 1 to 2 s with a left context of 4 to 8 s, and keep the encoder output of the chunks that are done. Measure the WER of the test set with the limited context against full attention. Merge only when the WER rises by less than 0.3 points.

### Speed and accuracy

8. **Profile and fix the Whisper path.** `ztcl::speech` runs Whisper base at about half the speed of whisper.cpp on this box. Steps: cache the keys and values of the cross-attention once for each chunk, check the self-attention cache of the decoder, and give the encoder only the frames of the audio (the `audio_ctx` method of whisper.cpp) as an option. Measure the RTFx against whisper.cpp on the same box.
9. **Parakeet TDT family.** The FastConformer encoder of Cohere Transcribe 2 and a TDT decoder (a small LSTM predictor and a joint network, with greedy search over tokens and durations). The best published WER of this list, with word times from the durations, and a decoder that suits streaming. The weights are data under CC-BY-4.0. Measure the WER and the RTFx on the test set.
10. **Moonshine family.** 27M and 61M parameters, MIT, input of any length (no 30 s pad). The default for a phone and a browser. Measure the WER, the RTFx, and the size.
11. **int8 matmul with integer dot products.** Now the matmul widens int8 to f32. Use AVX2 (`vpmaddubsw`, `vpmaddwd`), AVX-512 VNNI where present, and NEON `sdot` on ARM, with activations quantized per row. The result must not depend on the count of threads. Measure the RTFx with int8 before and after.
12. **Optional GPU.** A CUDA backend through `dlopen` of the CUDA driver, off by default, with the same kernels as the GPU plan of `ztcl::tensor`. Measure the RTFx on the RTX 4070.

### Each place it runs

13. **C ABI: int8, callbacks, and the catalog.** `weights` in `ztcl_speech_options` of load, a callback for partial and final text on a stream (in place of a loop on `_next`), and the catalog (`ztcl_speech_models`, with URLs and hashes) for a caller that downloads the files itself. Go and Rust get the same calls.
14. **Speech in the wasm builds.** `ztcl::speech` in `ztcl-host.wasm` with one worker. The page downloads the model with `fetch` into the Cache Storage of the browser, with progress. The AudioWorklet gets a low-pass filter before the resample to 16 kHz. `web/ztcl.mjs` gives `onPartial` and `onFinal`.
15. **Live demo on the site.** A page of the playground: a button for the microphone, the partial text, the final text, the download of the model with progress. It runs the Tcl of item 2 in the wasm build.
16. **Microphone on macOS and iOS.** An input of CoreAudio (AUHAL on macOS, RemoteIO on iOS) for `ztcl::audio listen`.
17. **Microphone in the Linux release.** The static release has no `dlopen`. Read the ALSA devices with the kernel interface of `/dev/snd/pcmC*D*c` (ioctl, no library), or ship the release with libc. The choice goes in the pull request.
18. **TUI.** `ztcl speech listen --tui` with `tui::`: a meter of the level of the microphone, the partial and final text, and a picker of the models of the catalog with the state of the cache.
19. **GUI example in ztk.** A pull request in the ztk repository: an app with a button for the microphone, live text, the download of a model with progress, and copy and export of the text. It calls the Tcl of item 2.

### Agents and AI models

20. **MCP server: `ztcl speech --mcp`.** The tools `transcribe` (a file), `listen_start` and `listen_stop`, `models`, and `fetch`. Partial and final text go out as notifications of MCP. It follows the server of `ztcl debug --mcp` (`src/debugmcp.zig`).
21. **JSON lines.** The output of `--json` of item 3 as a stable format with a version field, for a pipe or an agent. It has a page in `docs/`.
22. **Example: live text to an LLM.** An example script: `ztcl speech listen --json` into a call of the Messages API of Anthropic. The model ID comes from an environment variable, and the API key comes from `ANTHROPIC_API_KEY` and never goes into the repository. ztcl has no text to speech, so the answer goes to the terminal. A text-to-speech module is a gap, with its own issue.
23. **Docs page "Use with agents".** The setup of `.mcp.json` for Claude Code with `ztcl speech --mcp`, the JSON lines for a pipe, and a WebSocket bridge (`ztcl::websocket` and the stream) if the code is short.

## Order of work

Items 1 to 5 go first, in that order, because each one is a step from "download 3 files by hand" to "one line". Item 5 is the largest gain in latency for the least code. Items 6, 8, and 11 come next for speed. Items 9 and 10 add models. The others follow when their dependencies are in.
