# Speed of ztcl::speech

This page records the speed of `ztcl::speech` on each platform. It belongs to ztcl#2101. A row is a measure of one machine and one build, with the numbers that the commands below print.

## How to measure

Build with `-Doptimize=ReleaseFast`. Use the sample of the model folder (29.3 s of speech) and 8 threads.

Stages of one `transcribe` pass, best of 3 runs after one warm run:

```sh
zig build test-bin -Doptimize=ReleaseFast
ZTCL_SPEECH_MODEL=MODEL_DIR [ZTCL_SPEECH_INT8=1] zig-out/bin/ztcl-unit --filter="time of each stage"
```

Live text: the sample goes to `MODEL stream` in blocks of 20 ms at the speed of the audio.

```sh
zig-out/bin/ztcl --allow file,channels,clock,event --tclsh tests/speech/stream.tcl MODEL_DIR 8 file|int8
```

RTF is the compute time for each second of audio (lower is faster). Latency is the time from the end of the audio of a final text to the text. Partials per second is the count of partial texts for each second of speech.

## Step 0: before the changes of ztcl#2101

### Linux x86-64 (8 cores, ReleaseFast)

Other jobs ran on the machine, so a difference under 20% is noise.

| Model | Weights | Features | Encoder | Decoder | RTF | Latency median / max | Partials per s |
|---|---|---|---|---|---|---|---|
| Cohere Transcribe 2 nano | file | 114 ms | 2660 ms | 595 ms | 0.115 | 538 / 1610 ms | 1.19 |
| Cohere Transcribe 2 nano | int8 | 116 ms | 6021 ms | 1429 ms | 0.258 | 427 / 1396 ms | 1.23 |
| Whisper base | file | 130 ms | 3357 ms | 1758 ms | 0.179 | 5406 / 11090 ms | 0.17 |
| Whisper base | int8 | 108 ms | 2587 ms | 1085 ms | 0.129 | 4772 / 7067 ms | 0.14 |

On x86-64, int8 is slower than file for Cohere nano (RTF 0.258 against 0.115), because the matmul widens int8 to f32. Do not make int8 the default for Cohere there.

### macOS arm64

| Model | Weights | Features | Encoder | Decoder | RTF | Latency median / max | Partials per s |
|---|---|---|---|---|---|---|---|
| Cohere Transcribe 2 nano | file | | | | | | |
| Cohere Transcribe 2 nano | int8 | | | | | | |
| Whisper base | file | | | | | | |
| Whisper base | int8 | | | | | | |

### Raspberry Pi 5

| Model | Weights | Features | Encoder | Decoder | RTF | Latency median / max | Partials per s |
|---|---|---|---|---|---|---|---|
| Cohere Transcribe 2 nano | file | | | | | | |
| Cohere Transcribe 2 nano | int8 | | | | | | |
| Whisper base | file | | | | | | |
| Whisper base | int8 | | | | | | |

## Step 1: partial texts from the CTC head (Cohere Transcribe 2 nano)

`MODEL stream -ctc 1` runs the first 9 blocks of the encoder and the CTC head (`aux_ctc.heads.8`) for a partial text. It has no decoder. The final text is the full pass of the endpoint, as before.

Linux x86-64, file weights, 8 threads, the sample from its start:

| Audio | Full pass | Partial pass (CTC head) |
|---|---|---|
| 5 s | 555 ms | 269 ms |
| 12 s | 1284 ms | 629 ms |
| 29 s | 3166 ms | 1551 ms |

A partial pass takes about half the time of a full pass: the 9 blocks are most of the work of the encoder, and the encoder is most of the time of a pass. The stream with the sample, fed at the speed of the audio:

| Option | Latency median / max | Partials per s |
|---|---|---|
| `-ctc 0` | 456 / 1258 ms | 1.23 |
| `-ctc 1` | 609 / 982 ms | 1.37 |

The gain in the stream is small: a pass runs once for each `-step` (600 ms), so the rate of partials is at most 1.67 per second, and the passes of this sample already fit in a step. The latency of a final text does not change, because it is the full pass of the endpoint.

The text of the head is rough, so `-ctc` is off by default. The head is a head for word times. At the frames of a word it gives the word, but it gives many wrong pieces between the words, with no case and no punctuation. For the first 12 s of the sample, the text starts "search their fro further formal farm multiplemost behav behavior", and the full pass says "Their thermal behavior is not as steady". No threshold on the probability of a frame gave a readable text. One class (id 8834 of the 14,965) has a log-probability near 0 at each frame, about 550 above all others, so a frame skips a class that leads by more than 100. The head is useful only to show that speech goes on.
