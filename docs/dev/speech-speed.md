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
