# An audio engine in the runtime

This is the design of a real-time audio engine inside ztcl, for apps such as a metronome or a practice app. Today `ztcl::audio` plays, loops, and stops a file through the player of the OS. A Tcl timer cannot keep musical time: `after` runs late by the time of the other events, and the event loop wakes each 20 ms at best. The engine keeps the time on the audio thread, with its own clock of samples, and the script only describes what plays when. No app needs a runtime of its own for it.

The owner's rule for the API: "the most tclish way possible". It reads as Tk does: one ensemble, options with dashes, `configure` and `cget` on handles, ids that behave as the ids of `after`, and patterns that a person writes by hand as Tcl lists.

## The API in 20 lines

A metronome in 4/4 with an accent on beat 1, a change of tempo exactly at bar 9, and 2 bars of silence after each 4 bars of click, for practice:

```tcl
ztcl::audio configure -latency 10                     ;# ms of the buffer of the device
set click [ztcl::audio load -wave sine -freq 1500 -length 30 -decay 25]
set m [ztcl::audio pattern [list $click {X x x x}] \
    -tempo 96 -gap {4 2} -command {apply {{beat} {
        # The screen only: this script runs late by design.
        .count configure -text "[dict get $beat bar].[dict get $beat beat]"
    }}}]
ztcl::audio tempo $m 104 -bar 9                        ;# exact: the downbeat of bar 9
ztcl::audio cget $m -tempo                             ;# 96, then 104 from bar 9
ztcl::audio configure $m -gap {}                       ;# the click again on each bar
after 600000 [list ztcl::audio stop $m]                ;# stop after 10 minutes
```

A test of the same pattern runs with no device: `ztcl::audio configure -device offline`, then `ztcl::audio render 2000` gives the bytes of 2 seconds of sound, the same on each platform.

The design is the iOS session's, with the Android part for the review of the Windows session (sections 7 and 9). The code comes in the stages of section 10.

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

- The **frame** is the clock: a u64 count of the frames that the engine rendered since the start of the device. Each schedule of the engine is a frame. A voice starts at its exact frame, also in the middle of a buffer.
- The **host time** of the first frame of each buffer comes from the host (`AudioTimeStamp.mHostTime`, the time of AAudio, the QPC position of WASAPI). The engine keeps the last pair (frame, host time) under a sequence counter, so `audio position` reads it with no lock.
- The **tempo** works in ticks, 960 for each quarter note. A step is a count of ticks. The engine converts ticks to frames in integer fixed point (32.32) and keeps the rest of each division, so a pattern drifts by no frame in any length of time, and each platform gets the same frames.
- `cget -latency` gives the output latency from the host, in ms, and `position` gives the frame and the host time, so a script can line up a flash of the screen with the sound it hears.

## 4. The Tcl surface

```text
ztcl::audio configure ?-device default|offline? ?-rate HZ? ?-latency MS? ?-session KIND? ?-command SCRIPT?
ztcl::audio cget -device|-rate|-latency|-session|-command
ztcl::audio load FILE|-data BYTES|-wave sine|square|saw|noise ?OPTION VALUE ...?   -> sound1
ztcl::audio unload SOUND
ztcl::audio play SOUND ?-in MS|-at FRAME? ?-gain G? ?-pan P? ?-choke GROUP? ?-command SCRIPT?   -> voice2
ztcl::audio pattern TRACKS ?-tempo BPM? ?-beats N? ?-subdivision N? ?-swing S? ?-accent G? ?-loop BARS? ?-gap {PLAY MUTE}? ?-in MS|-at FRAME? ?-command SCRIPT?   -> pattern3
ztcl::audio tempo PATTERN BPM ?-bar N|-at FRAME?
ztcl::audio stop ID ?-in MS|-at FRAME?
ztcl::audio configure ID ?OPTION? ?VALUE OPTION VALUE ...?
ztcl::audio cget ID OPTION
ztcl::audio position ?PATTERN?   -> {frame F ms M time NS}, or {bar B beat N step S}
ztcl::audio render MS ?-format s16|f32?   -> bytes, with -device offline only
ztcl::audio info ?ID?            -> the ids, as `after info`; or {type sound|voice|pattern ...}
```

- **The engine** is configured as a widget: `configure` with no id. `-device offline` renders with no sound card; `-latency` asks for the buffer of the device in ms, and `cget -latency` gives what the device gave. `-session` is `ambient`, `playback`, or `solo` (the `session` subcommand of today stays as a short form).
- **Ids** behave as the ids of `after`: `sound1`, `voice2`, `pattern3`; `stop ID` cancels a voice or a pattern; `info` lists the live ids; an id that ended is no error for `stop`, and an error for `configure` and `cget`.
- **Sounds**: `load` decodes a file one time and resamples it to the rate of the device: flat PCM, two channels. WAV decodes in ztcl; MP3, AAC, and Ogg go to the decoder of the host. `-wave` makes a sound with no file, for a click: `-freq HZ`, `-length MS`, `-attack MS`, `-decay MS`, `-sustain G`, `-release MS`. `-gain G` scales the sound. FILE follows the root folder and the capabilities, as `play FILE` of today.
- **Voices**: `play` starts a sound `-in MS` from now (as `after`), or `-at FRAME` exactly. `-choke GROUP` stops the other voices of the group, as an open and a closed hi-hat. `configure` changes `-gain` and `-pan` of a voice that plays.
- **Patterns** are Tcl lists: TRACKS is a list of `SOUND STEPS` pairs, as a dict, and STEPS is a list with one element for each step: `X` (an accent, gain 1), `x` (a hit, gain `-accent`, 0.6 by default), `.` (a rest), or a number from 0 to 1 (that gain). `-beats` is the count of beats of a bar (4 by default), and `-subdivision` the count of steps of a beat (1 by default; 2 for eighths, 4 for sixteenths). A track of fewer steps than a bar repeats. `-swing` (0 to 0.5) delays each second step by that part of a step, `-loop` repeats BARS bars (0, the default, until `stop`), and `-gap {4 2}` plays 4 bars and mutes 2. `configure` changes each option at the next bar; `tempo` changes the tempo at an exact bar or frame.
- **Units** are plain numbers: BPM, beats, bars, ms, and gains from 0 to 1. Frames are there for exact work: `-at FRAME`, and `frame` in `position` and in each event. `ztcl::audio cget -rate` gives the frames of a second.
- **Callbacks** append one dict to SCRIPT, as `fileevent`, `trace`, and the other device APIs of ztcl do, and run from the event loop. We pick the appended dict over the % substitutions of `bind`: a dict needs no table of letters, it keeps any text safe with no quoting, a new key breaks no script, and `dict get` names what a script reads. A pattern gives `{bar B beat N step S accent 0|1 muted 0|1 frame F}` at each beat; a voice gives `{status done|stopped}` at its end; the engine gives `{interruption began}`, `{route ...}`, and `{xrun COUNT}`. They come late by design: for the screen, never for the time.
- **Errors** follow Tcl: `sound "sound9" doesn't exist` with the errorCode `TCL LOOKUP AUDIO sound9`, `bad option "-fast": must be ...`, `expected floating-point number but got "x"`, and `ZTCL AUDIO VALUE` for a value out of range (`bad tempo "500": must be 20 to 400`).
- `play FILE` and `volume` of today stay: in stage 3 `play FILE` becomes `load` + `play` + `unload` at the end, and `volume H V` a short form of `configure H -gain V`.

## 5. Determinism, compute, and memory

- With no capability `audio`, a script cannot reach the engine (rule 3). With `-device offline`, a script renders audio with no device: `render MS` gives the bytes of that time, interleaved stereo, little-endian. The output depends only on the script and its inputs (rule 4), so a test compares a hash of the bytes, on each platform, with no sound card. Floating-point math follows a fixed order with no fused multiply-add (`@setFloatMode(.strict)`).
- The work of one callback has a bound: 64 voices, 16 patterns of at most 64 tracks and 256 steps, and 256 commands. `configure -device` checks that the worst case fits the buffer on this device with a short test render, and gives the error `ZTCL AUDIO SLOW` otherwise.
- The device thread is outside the compute limit, as the threads of the OS are. In `render`, each frame of each voice is one compute unit, so the limit of the interpreter stops a long render (rule 5).
- The PCM of each sample counts in the memory of the interpreter: 2 × 4 bytes for each frame. A `load` past the memory limit gives the error of the limit. The engine itself has fixed memory from the start of the device: the voices, the rings, and the mix buffer.

## 6. iOS and macOS (CoreAudio)

- iOS: one `AudioUnit` of RemoteIO, with a render callback in Zig. `-session` maps to the categories of `AVAudioSession`: `ambient` to `.ambient`, `playback` to `.playback` with `.mixWithOthers`, and `solo` to `.playback` alone. `-latency` sets `preferredIOBufferDuration`. The latency is `outputLatency` + `ioBufferDuration`.
- Background: iOS stops the sound of an app in the background unless its Info.plist has `UIBackgroundModes` `audio`. `ztk bundle` writes it only when the project asks: `allow audio` with the option `background` (stage 4). App Review rejects the key for an app that plays no audio in the background.
- Interruptions (a call, Siri, an alarm) and route changes (headphones out) come as events of the `-command` of the engine: `{interruption began}`, `{interruption ended resume 1}`, `{route headphones|speaker|bluetooth reason R}`. The engine stops the stream at the start of an interruption; the script decides to resume. Apple's guideline: a route change of headphones out pauses playback.
- Now Playing and the lock screen: `audio configure -nowplaying {title T artist A duration S}` fills `MPNowPlayingInfoCenter`, and the commands of `MPRemoteCommandCenter` (play, pause, toggle, next) come as `{remote play}` events.
- macOS: the default output unit of the HAL, the same render callback; no session.

## 7. Android (for the review of the Windows session)

- AAudio with `PERFORMANCE_MODE_LOW_LATENCY` and a data callback in Zig; the NDK has it from API 26, and ztk needs API 29. The latency comes from `AAudioStream_getTimestamp`. A disconnect (route change) reopens the stream and gives a `{route ...}` event.
- Audio focus through JNI (`AudioManager.requestAudioFocus` with an `AudioFocusRequest`): a loss is `{interruption began}`, a gain `{interruption ended resume 1}`. `-session solo` asks for `AUDIOFOCUS_GAIN`, and `ambient` for `AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK`.
- Background: a foreground service of the type `mediaPlayback` with its notification, in the manifest only with `allow audio` and the option `background`. A `MediaSession` gives the lock screen and the remote commands of section 6.

## 8. Desktops and the web

- Windows: WASAPI in shared mode, driven by an event. Linux: PipeWire (`pw_stream`) through `dlopen`, and ALSA through `dlopen` without PipeWire. Neither is a dependency of the build (rule 7): with no library, `configure -device default` gives `ZTCL AUDIO UNAVAILABLE`, and `-device offline` still works.
- The web: an `AudioWorklet` runs the engine in a small wasm module of its own. The commands and the events go through rings in a `SharedArrayBuffer`, which needs a page with cross-origin isolation; with no isolation, they go through `postMessage`, with a delay of one block.

## 9. The host table and WIT

`device.Host` gets, in place of `play` and `volume`:

- `audio_open(ctx, stream: *const Stream) ?Info`: the host starts its thread and calls `stream.render(stream.engine, out, frames, host_ns)` for each buffer. `Info` has the rate, the buffer size, and the latency.
- `audio_close(ctx)`, `audio_latency(ctx) ?u32`, `audio_decode(ctx, bytes, gpa) ?Pcm`, `audio_nowplaying(ctx, info) bool`, and the existing `session`.

The WIT package `ztcl:device` (stage 4 of device-apis.md) gets the same functions in its interface `audio`: `configure`, `load`, `play`, `stop`, `pattern`, `tempo`, `position`, and `render`. A guest gets the engine of the host, with the same limits.

## 10. Stages, each with its tests

1. The engine with `-device offline`: the bank (WAV, resample, waves), voices, the mixer, `configure`, `cget`, `render`, `position`, and `info`. Tests: hashes of renders, the frame of each onset, the error of each limit, the memory count. All run on Linux CI.
2. The sequencer: patterns, tempo changes, swing, gaps, the events of beats. Tests: at 120 BPM and 48 kHz each beat is at a multiple of 24,000 frames, also after 10 minutes and after a change of tempo at frame F.
3. The devices of iOS and macOS (the iOS session) and Android (the Windows session), and `play FILE` on the engine. Tests: on the Simulator and the emulator, the position advances, the events have the frames of their schedule, and a minute of load loses no buffer.
4. The platform parts: interruptions, routes, background and its bundle keys, Now Playing. Tests on the Simulator and the emulator; a device by hand.
5. Windows, Linux, and the web; the WIT functions and a Rust example.

## 11. Separate items of the queue

These are no part of this design; each gets its own issue:

- iOS: system fonts by name (`font create -family "Helvetica Neue"`) through CoreText, with the bundled fonts as the fallback.
- Fonts: CFF outlines (OpenType `.otf`) and variable fonts (`fvar`, `gvar`, `wght` from the `-weight` of a font).
