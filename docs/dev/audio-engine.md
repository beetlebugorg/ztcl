# An audio engine in the runtime

This is the design of a real-time audio engine inside ztcl, for apps such as a metronome or a practice app. Today `ztcl::audio` plays, loops, and stops a file through the player of the OS. A Tcl timer cannot keep musical time: `after` runs late by the time of the other events, and the event loop wakes each 20 ms at best. The engine keeps the time on the audio thread, with its own clock of samples, and the script only describes what plays when. No app needs a runtime of its own for it.

The design is the iOS session's, with the Android part for the review of the Windows session (sections 7 and 9). Code comes after the review, in the stages of section 10.

## 1. The parts

- The **engine** (`src/audio/`, pure Zig, each platform): a bank of samples, a pool of voices, the sequencer, the synth voices, and the mixer. It runs in the callback of the audio thread of the host, or in `render` with no device.
- The **host** (`Interp.device_host`): a stream of output, the audio session, and the decoders of the OS. ztk fills it on iOS, macOS, and Android; the `ztcl` program fills it on the desktops (section 8).
- The **Tcl surface** (`ztcl::audio`, capability `audio`): the commands of section 4, on the same handles and event loop as the other device APIs.

## 2. Threads, with no lock and no allocation

- The callback of the host calls `engine.render(out, frames, host_time)` on the audio thread. That function allocates no memory, waits on no lock, and makes no system call.
- The interpreter thread sends commands through a ring with one writer and one reader (SPSC, 1,024 slots, atomic head and tail). A command is a small struct: start a voice, stop a voice, set a gain, swap a pattern, set a tempo, free a sample. The engine reads the ring at the start of each callback, and applies each command at its frame.
- A large object (a pattern, a sample) is built on the interpreter thread, and the ring passes its pointer. The engine passes the old pointer back on a second ring, and the interpreter thread frees it. So the audio thread never frees memory.
- Events go back to the interpreter on a third ring: a beat, a bar, the end of a voice, a lost buffer (xrun). Each event has the frame it belongs to. The event loop reads the ring as it reads the sink of `device.zig`.
- With a full command ring the command gives the error `ZTCL AUDIO BUSY`; with a full event ring the engine drops the oldest event and counts it.

## 3. Time

- The **frame** is the clock: a u64 count of the frames that the engine rendered since `audio open`. Each schedule of the engine is a frame. A voice starts at its exact frame, also in the middle of a buffer.
- The **host time** of the first frame of each buffer comes from the host (`AudioTimeStamp.mHostTime`, the time of AAudio, the QPC position of WASAPI). The engine keeps the last pair (frame, host time) under a sequence counter, so `audio position` reads it with no lock.
- The **tempo** works in ticks, 960 for each quarter note. A step is a count of ticks. The engine converts ticks to frames in integer fixed point (32.32) and keeps the rest of each division, so a pattern drifts by no frame in any length of time, and each platform gets the same frames.
- `audio latency` gives the output latency in frames from the host, so a script can line up a flash of the screen with the sound it hears.

## 4. The Tcl surface

```text
ztcl::audio open ?-rate HZ? ?-frames N? ?-offline?          -> {rate R frames N latency L}
ztcl::audio close
ztcl::audio load FILE|-data BYTES ?-gain G?                    -> sample1
ztcl::audio synth -wave sine|square|saw|noise -freq HZ ?-attack MS -decay MS -sustain G -release MS? ?-length MS?  -> sample2
ztcl::audio unload SAMPLE
ztcl::audio play SAMPLE ?-at FRAME? ?-gain G? ?-pan P? ?-choke GROUP? ?-command SCRIPT?  -> voice3
ztcl::audio stop VOICE|PATTERN ?-at FRAME?
ztcl::audio pattern ?-tempo BPM? ?-meter 4/4? ?-steps N? ?-swing S? ?-loop BARS? ?-gap {PLAY MUTE}? ?-at FRAME? ?-command SCRIPT? TRACKS  -> pattern4
ztcl::audio tempo PATTERN BPM ?-at FRAME|-bar N?
ztcl::audio position                                           -> {frame F time NS rate R}
ztcl::audio latency                                            -> frames
ztcl::audio frames MS                                          -> frames
ztcl::audio render FRAMES ?-format s16|f32?                    -> bytes (offline only)
```

- `load` decodes the file one time and resamples it to the rate of the stream: flat PCM, two channels, f32. WAV (PCM 16, 24, and 32-bit float) decodes in ztcl; other formats (MP3, AAC, Ogg) go to the decoder of the host, so they need a host. FILE follows the root folder and the capabilities, as the `play FILE` of today.
- `synth` makes a sample from a wave and an ADSR envelope, for a click with no file. `-length` cuts it; without it, the voice plays until `stop` or the end of the envelope. The waves use their own sine table and an xorshift noise with a fixed seed, so the output is the same on each platform.
- `play` starts a voice at FRAME, or at the first frame of the next buffer with no `-at`. `-choke GROUP` stops the other voices of the group, as an open and a closed hi-hat. The engine has 64 voices; a voice past that steals the oldest one of the lowest gain.
- `pattern` plays TRACKS, a list of `{SAMPLE STEPS ?-gain G?}`, where STEPS is a string of `x` (accent), `o` (note), and `.` (rest), one character each step. `-steps` is the count of steps of a beat (1 to 16), `-swing` (0 to 0.5) delays each second step by that part of a step, `-loop` repeats BARS bars, and `-gap {2 1}` plays 2 bars and mutes 1, for practice with no click.
- `tempo` changes the tempo at an exact frame or at the start of a bar; the steps after it keep the new tempo.
- The `-command` of a pattern gets `{bar B beat N step S frame F}` at each beat. It comes late by design: it is for the screen, never for the time.
- The `play FILE` of today becomes `load` + `play` + `unload` at the end, so the engine is the one path. The `play` entry of the host table then goes.

## 5. Determinism, compute, and memory

- With no capability `audio`, a script cannot reach the engine (rule 3). With `-offline`, a script renders audio with no device: `render` gives the bytes of FRAMES frames, interleaved stereo, little-endian. The output depends only on the script and its inputs (rule 4), so a test compares a hash of the bytes, on each platform, with no sound card. Floating-point math follows a fixed order with no fused multiply-add (`@setFloatMode(.strict)`).
- The work of one callback has a bound: 64 voices, 16 patterns of at most 64 tracks and 256 steps, and 256 commands. `audio open` checks that the worst case fits the buffer on this device with a short test render, and gives the error `ZTCL AUDIO SLOW` otherwise.
- The device thread is outside the compute limit, as the threads of the OS are. In `render`, each frame of each voice is one compute unit, so the limit of the interpreter stops a long render (rule 5).
- The PCM of each sample counts in the memory of the interpreter: 2 × 4 bytes for each frame. A `load` past the memory limit gives the error of the limit. The engine itself has fixed memory from `open`: the voices, the rings, and the mix buffer.

## 6. iOS and macOS (CoreAudio)

- iOS: one `AudioUnit` of RemoteIO, with a render callback in Zig. `audio session` maps to the categories of `AVAudioSession`: `ambient` to `.ambient`, `playback` to `.playback` with `.mixWithOthers`, and `solo` to `.playback` alone. `-frames` sets `preferredIOBufferDuration`. The latency is `outputLatency` + `ioBufferDuration`.
- Background: iOS stops the sound of an app in the background unless its Info.plist has `UIBackgroundModes` `audio`. `ztk bundle` writes it only when the project asks: `allow audio` with the option `background` (stage 4). App Review rejects the key for an app that plays no audio in the background.
- Interruptions (a call, Siri, an alarm) and route changes (headphones out) come as events of `audio open -command`: `{interruption began}`, `{interruption ended resume 1}`, `{route headphones|speaker|bluetooth reason R}`. The engine stops the stream at the start of an interruption; the script decides to resume. Apple's guideline: a route change of headphones out pauses playback.
- Now Playing and the lock screen: `audio nowplaying {title T artist A duration S}` fills `MPNowPlayingInfoCenter`, and the commands of `MPRemoteCommandCenter` (play, pause, toggle, next) come as `{remote play}` events.
- macOS: the default output unit of the HAL, the same render callback; no session.

## 7. Android (for the review of the Windows session)

- AAudio with `PERFORMANCE_MODE_LOW_LATENCY` and a data callback in Zig; the NDK has it from API 26, and ztk needs API 29. The latency comes from `AAudioStream_getTimestamp`. A disconnect (route change) reopens the stream and gives a `{route ...}` event.
- Audio focus through JNI (`AudioManager.requestAudioFocus` with an `AudioFocusRequest`): a loss is `{interruption began}`, a gain `{interruption ended resume 1}`. `audio session solo` asks for `AUDIOFOCUS_GAIN`, and `ambient` for `AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK`.
- Background: a foreground service of the type `mediaPlayback` with its notification, in the manifest only with `allow audio` and the option `background`. A `MediaSession` gives the lock screen and the remote commands of section 6.

## 8. Desktops and the web

- Windows: WASAPI in shared mode, driven by an event. Linux: PipeWire (`pw_stream`) through `dlopen`, and ALSA through `dlopen` without PipeWire. Neither is a dependency of the build (rule 7): with no library, `audio open` gives `ZTCL AUDIO UNAVAILABLE`, and `-offline` still works.
- The web: an `AudioWorklet` runs the engine in a small wasm module of its own. The commands and the events go through rings in a `SharedArrayBuffer`, which needs a page with cross-origin isolation; with no isolation, they go through `postMessage`, with a delay of one block.

## 9. The host table and WIT

`device.Host` gets, in place of `play` and `volume`:

- `audio_open(ctx, stream: *const Stream) ?Info`: the host starts its thread and calls `stream.render(stream.engine, out, frames, host_ns)` for each buffer. `Info` has the rate, the buffer size, and the latency.
- `audio_close(ctx)`, `audio_latency(ctx) ?u32`, `audio_decode(ctx, bytes, gpa) ?Pcm`, `audio_nowplaying(ctx, info) bool`, and the existing `session`.

The WIT package `ztcl:device` (stage 4 of device-apis.md) gets the same functions in its interface `audio`: `open`, `load`, `synth`, `play`, `stop`, `pattern`, `tempo`, `position`, and `render`. A guest gets the engine of the host, with the same limits.

## 10. Stages, each with its tests

1. The engine with `-offline`: the bank (WAV, resample), voices, synth, mixer, `render`, `position`. Tests: hashes of renders, the frame of each onset, the error of each limit, the memory count. All run on Linux CI.
2. The sequencer: patterns, tempo changes, swing, gaps, the events of beats. Tests: at 120 BPM and 48 kHz each beat is at a multiple of 24,000 frames, also after 10 minutes and after a change of tempo at frame F.
3. The devices of iOS and macOS (the iOS session) and Android (the Windows session), and `play FILE` on the engine. Tests: on the Simulator and the emulator, the position advances, the events have the frames of their schedule, and a minute of load loses no buffer.
4. The platform parts: interruptions, routes, background and its bundle keys, Now Playing. Tests on the Simulator and the emulator; a device by hand.
5. Windows, Linux, and the web; the WIT functions and a Rust example.

## 11. Separate items of the queue

These are no part of this design; each gets its own issue:

- iOS: system fonts by name (`font create -family "Helvetica Neue"`) through CoreText, with the bundled fonts as the fallback.
- Fonts: CFF outlines (OpenType `.otf`) and variable fonts (`fvar`, `gvar`, `wght` from the `-weight` of a font).
