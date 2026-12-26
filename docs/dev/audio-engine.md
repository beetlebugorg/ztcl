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

The design is the iOS session's; the Windows session reviewed the Android part and the host table (sections 7 and 9). A study of a metronome app on the market gave the needs of sections 3 and 4. The code comes in the stages of section 10; stage 1 is ztcl#1057.

## 1. The parts

- The **engine** (`src/audio/`, pure Zig, each platform): a bank of samples, a pool of voices, the sequencer, the synth voices, and the mixer. It runs in the callback of the audio thread of the host, or in `render` with no device.
- The **host** (`Interp.hosts.device`): a stream of output, the audio session, and the decoders of the OS. ztk fills it on iOS, macOS, and Android; the `ztcl` program fills it on the desktops (section 8).
- The **Tcl surface** (`ztcl::audio`, capability `audio`): the commands of section 4, on the same handles and event loop as the other device APIs.

## 2. Threads, with no lock and no allocation

- The callback of the host calls `engine.render(out, frames, host_time)` on the audio thread. That function allocates no memory, waits on no lock, and makes no system call.
- The interpreter thread sends commands through a ring with one writer and one reader (SPSC, 1,024 slots, atomic head and tail). A command is a small struct: start a voice, stop a voice, set a gain, swap a pattern, set a tempo, free a sample. The engine reads the ring at the start of each callback, and applies each command at its frame.
- A large object (a pattern, a sample) is built on the interpreter thread, and the ring passes its pointer. The engine passes the old pointer back on a second ring, and the interpreter thread frees it. So the audio thread never frees memory.
- Events go back to the interpreter on a third ring: a beat, a bar, the end of a voice, a lost buffer (xrun). Each event has the frame it belongs to. The event loop reads the ring as it reads the sink of `device.zig`.
- With a full command ring the command gives the error `ZTCL AUDIO BUSY`; with a full event ring the engine drops the new event and counts it, since only the reader moves the head of a ring.

## 3. Time

- The **frame** is the clock: a u64 count of the frames that the engine rendered since the start of the device. Each schedule of the engine is a frame. A voice starts at its exact frame, also in the middle of a buffer.
- The **host time** of the first frame of each buffer comes from the host (`AudioTimeStamp.mHostTime`, the time of AAudio, the QPC position of WASAPI). The engine keeps the last pair (frame, host time) under a sequence counter, so `audio position` reads it with no lock.
- The **tempo** counts the note of the denominator of the meter, as musicians count: 7/8 at 210 BPM is 210 eighth notes a minute.
- The **tempo** works in ticks, 960 for each quarter note. A step is a count of ticks. The engine keeps a tempo map of segments: each segment has its first tick, the frame of that tick, a tempo, and the ticks of a beat. The frame of a tick is the frame of its segment plus ticks × rate × 60,000 / (tempo in thousandths of a BPM × ticks of a beat), in integer math of 128 bits, rounded down. Each frame comes from the start of its segment, so a pattern drifts by no frame in any length of time, and each platform gets the same frames (`src/audio/tempo.zig`).
- The **render lead** is the time from a frame in `render` to the ear: the output latency of the host and two buffers. `cget -lead` gives it in ms; a Bluetooth route changes it, with a `{route ...}` event.
- The **heard position**: `position -heard` gives the frame that the ear hears now, from the last pair (frame, host time), the clock of the host, and the lead. A beat on the screen reads it at each display frame (ztk: an animation-frame callback, section 11); an event of a beat comes late and is no clock for the screen.

## 4. The Tcl surface

```text
ztcl::audio configure ?-device default|offline? ?-rate HZ? ?-latency MS? ?-session KIND? ?-command SCRIPT?
ztcl::audio cget -device|-rate|-latency|-lead|-session|-command
ztcl::audio load FILE|-data BYTES|-wave sine|square|saw|noise ?OPTION VALUE ...?   -> sound1
ztcl::audio unload SOUND
ztcl::audio play SOUND ?-in MS|-at FRAME? ?-gain G? ?-pan P? ?-choke GROUP? ?-command SCRIPT?   -> voice2
ztcl::audio pattern TRACKS ?-tempo BPM? ?-meter N/D? ?-subdivision N? ?-swing S? ?-accent G? ?-loop BARS? ?-gap {PLAY MUTE}? ?-countin BARS? ?-in MS|-at FRAME? ?-command SCRIPT?   -> pattern3
ztcl::audio tempo PATTERN BPM ?-bar N|-at FRAME?
ztcl::audio stop ID ?-in MS|-at FRAME?
ztcl::audio configure ID ?OPTION? ?VALUE OPTION VALUE ...?
ztcl::audio cget ID OPTION
ztcl::audio position ?-heard? ?PATTERN?   -> {frame F ms M time NS}, or {bar B beat N step S muted 0|1}
ztcl::audio render MS ?-format s16|f32?   -> bytes, with -device offline only
ztcl::audio info ?ID?            -> the ids, as `after info`; or {type sound|voice|pattern ...}
```

- **The engine** is configured as a widget: `configure` with no id. `-device offline` renders with no sound card; `-latency` asks for the buffer of the device in ms, and `cget -latency` gives what the device gave. `-session` is `ambient`, `playback`, or `solo` (the `session` subcommand of today stays as a short form).
- **Ids** behave as the ids of `after`: `sound1`, `voice2`, `pattern3`; `stop ID` cancels a voice or a pattern; `info` lists the live ids; an id that ended is no error for `stop`, and an error for `configure` and `cget`.
- **Sounds**: `load` decodes a file one time and resamples it to the rate of the device: flat PCM, two channels. The formats of each host:

  | Host | Formats |
  |---|---|
  | Each platform | WAV, decoded in ztcl |
  | A host with a decoder (iOS, macOS, Android) | MP3, AAC, and Ogg, through the decoder of the host |
  | iOS and macOS | CAF also |
  | The device `offline` | WAV only, so the tests use WAV |
 `-wave` makes a sound with no file, for a click: `-freq HZ`, `-length MS`, `-attack MS`, `-decay MS`, `-sustain G`, `-release MS`. `-gain G` scales the sound. A drum has velocity layers, each with several recordings of one hit: `-layers {0.5 {soft1.wav soft2.wav} 1.0 {hard1.wav hard2.wav}}` gives each layer its highest gain and its recordings; a hit plays the layer of its gain, and the recordings of a layer in turn (round-robin). FILE follows the root folder and the capabilities, as `play FILE` of today.
- **Voices**: `play` starts a sound `-in MS` from now (as `after`), or `-at FRAME` exactly. `-choke GROUP` stops the other voices of the group, as an open and a closed hi-hat, with a fade of 8 ms (stage 1 fades over 64 frames; stage 2 makes it 8 ms). `configure` changes `-gain` and `-pan` of a voice that plays.
- **Patterns** are Tcl lists: TRACKS is a list of `SOUND STEPS` pairs, as a dict, and STEPS is a list with one element for each step: `X` (an accent, gain 1), `x` (a hit, gain `-accent`, 0.6 by default), `.` (a rest), or a number from 0 to 1 (that gain). A step can also be a list `{X 120}`: the hit and its offset in ticks from its place on the grid, for a free rhythm. `-meter` is the count of beats of a bar and the note of a beat (4/4 by default; the tempo counts that note), and `-subdivision` the count of steps of a beat (1 by default; 2 for eighths, 4 for sixteenths). A track of fewer steps than a bar repeats. A track can also hold the steps of several whole bars: the cycle of a pattern is its longest track, and a shorter track repeats inside the cycle. `-swing` (0 to 0.5) delays each second step by that part of a step (see the swing below), `-loop` repeats BARS bars (0, the default, until `stop`), and `-gap {4 2}` plays 4 bars and mutes 2; `position PATTERN` says `muted 1` in a muted bar. `-countin 1` plays one bar of the accents first. `configure` changes each option at the next bar, and `configure P -tracks NEW` with a pattern of the same length applies at the next step, with no hit played twice. The same length is the length of the cycle.
- **Options of a track**: the first element of a pair can be a list `SOUND ?-choke GROUP? ?-gain G? ?-pan P?`, as in `[list $kick {X . x .} [list $openhat -choke 1] {. . . x} [list $closedhat -choke 1 -gain 0.7] {x x x .}]`. The options describe the sound and the steps describe the time, so a pair of the two-element form stays valid with no change. `-choke` puts the voices of the track in a choke group, so an open and a closed hi-hat stop each other inside a pattern. `-gain` scales each hit of the track, and `-pan` places it. `tempo` with no `-bar` or `-at` changes the tempo at once, and the position stays continuous.
- **Swing**, stated exactly: `-swing S` delays each second step of the grid by S of a step. For an off-step ratio r of a pair of steps, S = 2 × (r − 0.5):

  | Feel | r | S |
  |---|---|---|
  | Straight | 0.5 | 0 |
  | Triplet | 0.667 | 0.333 |
  | Hard | 0.75 | 0.5 |

  With `-subdivision 4` the steps of a beat land at 0, 1/4 + S/4, 1/2, and 3/4 + S/4 of the beat. With `-subdivision 2` they land at 0 and 1/2 + S/2. Open question: how a script asks for a swing of eighths on a grid of sixteenths.
- **The rules of stage 2**, where the text above leaves a choice:
  - `-subdivision` is 1 to 16 and divides the ticks of a beat (3840 / D), so each step is a whole count of ticks.
  - The delay of swing is rounded to a whole tick. So S = 0.333 gives exactly the triplet: 160 of the 480 ticks of an eighth.
  - The offset of `{X TICKS}` is 0 to 959 ticks, after the place of the step. A hit with a negative offset needs a look-ahead, and has no place in this stage.
  - A count-in bar plays the sound of the first track on each beat: gain 1 on beat 1, and the gain of `-accent` on the others. Its bars have the numbers 0 and less.
  - `step` in a beat and in `position` is the step in the bar, from 1. `position PATTERN` gives the last step before the clock, and the first step before the start.
  - `tempo -bar N` for a bar that started applies at the next step. `tempo -at FRAME` applies at the first tick at or after FRAME, so the position stays continuous. At most 8 changes of a pattern wait, with the error `ZTCL AUDIO LIMIT`.
  - `cget` gives the value that a script set last. `cget -tempo` gives the tempo that plays now, as in the example at the top.
  - `stop PATTERN` plays no more steps. The voices of its hits play to their end. The hits take voices of the same pool of 64 as `play`.
  - The limits give `ZTCL AUDIO LIMIT`: 16 patterns, 64 tracks, 256 steps in a track, and 8 tempo changes that wait.
- **Units** are plain numbers: BPM, beats, bars, ms, and gains from 0 to 1. Frames are there for exact work: `-at FRAME`, and `frame` in `position` and in each event. `ztcl::audio cget -rate` gives the frames of a second.
- **Callbacks** append one dict to SCRIPT, as `fileevent`, `trace`, and the other device APIs of ztcl do, and run from the event loop. We pick the appended dict over the % substitutions of `bind`: a dict needs no table of letters, it keeps any text safe with no quoting, a new key breaks no script, and `dict get` names what a script reads. A pattern gives `{bar B beat N step S accent 0|1 muted 0|1 frame F}` at each beat; a voice gives `{status done|stopped}` at its end; the engine gives `{interruption began}`, `{route ...}`, and `{xrun COUNT}`. They come late by design: for the screen, never for the time.
- **Errors** follow Tcl: `sound "sound9" doesn't exist` with the errorCode `TCL LOOKUP AUDIO sound9`, `bad option "-fast": must be ...`, `expected floating-point number but got "x"`, and `ZTCL AUDIO VALUE` for a value out of range (`bad tempo "500": must be 20 to 400`).
- `play FILE` and `volume` of today stay: in stage 3 `play FILE` becomes `load` + `play` + `unload` at the end, and `volume H V` a short form of `configure H -gain V`.

## 5. Determinism, compute, and memory

- With no capability `audio`, a script cannot reach the engine (rule 3). With `-device offline`, a script renders audio with no device: `render MS` gives the bytes of that time, interleaved stereo, little-endian. The output depends only on the script and its inputs (rule 4), so a test compares a hash of the bytes, on each platform, with no sound card. Floating-point math follows a fixed order with no fused multiply-add (`@setFloatMode(.strict)`).
- The work of one callback has a bound: 64 voices, 16 patterns of at most 64 tracks and 256 steps, and 256 commands. `configure -device` checks that the worst case fits the buffer on this device with a short test render, and gives the error `ZTCL AUDIO SLOW` otherwise.
- The device thread is outside the compute limit, as the threads of the OS are. In `render`, each block of 64 frames of each voice is one compute unit (a block with no voice is one), so the limit of the interpreter stops a long render (rule 5).
- The PCM of each sample counts in the memory of the interpreter: 2 × 4 bytes for each frame. A `load` past the memory limit gives the error of the limit. The engine itself has fixed memory from the start of the device: the voices, the rings, and the mix buffer.

## 6. iOS and macOS (CoreAudio)

- iOS: one `AudioUnit` of RemoteIO, with a render callback in Zig. `-session` maps to the categories of `AVAudioSession`: `ambient` to `.ambient`, `playback` to `.playback` with `.mixWithOthers`, and `solo` to `.playback` alone. `-latency` sets `preferredIOBufferDuration`. The latency is `outputLatency` + `ioBufferDuration`.
- Background: iOS stops the sound of an app in the background unless its Info.plist has `UIBackgroundModes` `audio`. `ztk bundle` writes it only when the project asks: `allow audio` with the option `background` (stage 4). App Review rejects the key for an app that plays no audio in the background.
- Interruptions (a call, Siri, an alarm) and route changes (headphones out) come as events of the `-command` of the engine: `{interruption began}`, `{interruption ended resume 1}`, `{route headphones|speaker|bluetooth reason R lead L}`. `-interruption pause|resume` is the policy: the engine stops at the start, and with `resume` it starts again when iOS says it may. Apple's guideline: a route change of headphones out pauses playback. The silent switch: `ambient` follows it, `playback` and `solo` play through it.
- Now Playing and the lock screen: `audio configure -nowplaying {title T artist A duration S}` fills `MPNowPlayingInfoCenter`, and the commands of `MPRemoteCommandCenter` (play, pause, toggle, next) come as `{remote play}` events.
- macOS: the default output unit of the HAL, the same render callback; no session. `src/audio/coreaudio.zig` has the device of both systems: AudioToolbox through `dlopen`, so the build needs no SDK, stereo f32 at the rate of the engine, and the host time of each buffer from `mHostTime`. The `ztcl` program gives it to the engine through the host table of section 9, as for WASAPI.

## 7. Android (for the review of the Windows session)

The Windows session reviewed this section; its answers are in the text.

- AAudio with `PERFORMANCE_MODE_LOW_LATENCY` and a data callback in Zig; the NDK has it from API 26, and ztk needs API 29. The latency comes from `AAudioStream_getTimestamp`. On a disconnect (a route change) the error callback only flags it: a thread of its own reopens the stream, then posts `{route ...}`. The emulator has no path of low latency, so the tests of stage 3 there check frames and events, and no latency.
- Audio focus through JNI (`AudioManager.requestAudioFocus` with an `AudioFocusRequest`): `ambient` asks for no focus, so it mixes; `playback` asks for `AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK`; `solo` for `AUDIOFOCUS_GAIN`. The changes come to an `OnAudioFocusChangeListener` on the class `org.ztk.Listener` of the dex, as for the location: a loss is `{interruption began}`, a gain `{interruption ended resume 1}`.
- Decoders: `AMediaExtractor` and `AMediaCodec` from memory through `AMediaDataSource` (API 28), with no Java.
- Background: a `Service` class of the dex (`org.ztk.Playback`), of the type `mediaPlayback` with its notification, and a `MediaSession.Callback` class for the lock screen and the remote commands of section 6. The manifest gets `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_MEDIA_PLAYBACK` (API 34), and `POST_NOTIFICATIONS` (a runtime permission from API 33) only with `allow audio` and the option `background`.

## 8. Desktops and the web

- Windows: WASAPI in shared mode, driven by an event (`src/audio/wasapi.zig`). The stream is stereo f32 at the rate of the engine, and Windows converts it to the format of the device. The `ztcl` program gives it to the engine through the host table of section 9. Linux: PipeWire (`pw_stream`) through `dlopen`, and ALSA through `dlopen` without PipeWire. Neither is a dependency of the build (rule 7): with no library, `configure -device default` gives `ZTCL AUDIO UNAVAILABLE`, and `-device offline` still works.
- The web: an `AudioWorklet` runs the engine in a small wasm module of its own. The commands and the events go through rings in a `SharedArrayBuffer`, which needs a page with cross-origin isolation; with no isolation, they go through `postMessage`, with a delay of one block.

## 9. The host table and WIT

`device.Host` gets, beside `play` and `volume`:

- `audio_open(ctx, stream: *const AudioStream, rate, latency_ms) ?AudioInfo`: the host starts its output and calls `stream.render(stream.engine, out, host_ns)` from its audio thread for each buffer, until `audio_close`. `AudioInfo` has the rate, the buffer size, and the latency. Null means the system has no output.
- `audio_close(ctx)`: after it returns, `render` runs no more, so the engine can go.
- Later: `audio_latency(ctx) ?u32`, `audio_decode(ctx, bytes, gpa) ?Pcm`, `audio_nowplaying(ctx, info) bool`, and the existing `session`.

`audio_open` and `audio_close` are in `device.zig`. `configure -device default` makes the engine and gives it to `audio_open`; while it plays, the event loop polls and reads the events of the engine (`device.State.audio_poll`), so the `-command` of a voice and the beats of a pattern run as with the device `offline`. A host with no `audio_open` gives `ZTCL AUDIO UNAVAILABLE`. The tests use a fake host whose `render` the test calls as the audio thread; each platform fills the two fields: macOS and iOS with `src/audio/coreaudio.zig`, Windows with `src/audio/wasapi.zig`, and Linux with `src/audio/alsa.zig`. Windows and Linux also fill `audio_name` for `-device NAME`: an endpoint of Windows by its name or id, and a PCM of ALSA. The `ztcl` program on Windows fills them, and `audio_pause` and `audio_resume`, with `wasapi.HostOutput`. A lost output opens the new default output on the thread of the device and posts `{route other reason old lead L}`, as AAudio does after a disconnect.

`play` and `volume` go in the PR of stage 3 that gives each host the engine, so the `MediaPlayer` host of Android keeps working until then.

The WIT package goes to `ztcl:device@0.2.0`: its interface `audio` keeps the functions of 0.1.0 (`set-session`, `play`, `stop`, `set-volume`) as short forms, and gets `configure`, `load`, `play-sound`, `pattern`, `tempo`, `position`, and `render`. A guest gets the engine of the host, with the same limits.

## 10. Stages, each with its tests

1. The engine with `-device offline`: the bank (WAV, resample, waves), voices, the mixer, `configure`, `cget`, `render`, `position`, and `info`. Tests: hashes of renders, the frame of each onset, the error of each limit, the memory count. All run on Linux CI.
2. The sequencer: patterns, tempo changes, swing, gaps, the events of beats. Tests: at 120 BPM and 48 kHz each beat is at a multiple of 24,000 frames, also after 10 minutes and after a change of tempo at frame F.
3. The devices of iOS and macOS (the iOS session) and Android (the Windows session), and `play FILE` on the engine. Tests: on the Simulator and the emulator, the position advances, the events have the frames of their schedule, and a minute of load loses no buffer.
4. The platform parts: interruptions, routes, background and its bundle keys, Now Playing. Tests on the Simulator and the emulator, and a test of the key `UIBackgroundModes` `audio` in the Info.plist that `ztk bundle` writes. The check list of a real device, by hand: the sound continues under a locked screen. On iOS, `src/audio/coreaudio_session.zig` posts the interruptions, the route changes, and the commands of the lock screen, and fills Now Playing; `coreaudio.zig` sets the category of the session (#2096). The maps from the values of iOS to the events have unit tests on Linux; the rest needs a device. macOS has no session, so it posts none of these events.
5. Windows, Linux, and the web; the WIT functions and a Rust example.
6. DSP of the user, with no Zig: a wasm module inside the callback, with the exports `init`, `render`, and `message`, a fixed memory, and no host call in `render`; a watchdog mutes it on an overrun. The wasm engine of ztcl needs these first, each its own issue: SIMD and threads; a JIT on arm64 (today x86-64 only); a store for the audio thread (today one store for each interpreter, on its allocator); and a path from wasm to native code (`ztcl compile --wasm` goes from Tcl to wasm).

## 11. Separate items of the queue

These are no part of this design; each gets its own issue:

- iOS: system fonts by name (`font create -family "Helvetica Neue"`) through CoreText, with the bundled fonts as the fallback.
- Fonts: CFF outlines (OpenType `.otf`) and a variable TrueType face (`fvar`, `gvar`, `wght` from the `-weight` of a font).
- ztk: a callback at each display frame (`CADisplayLink`, `Choreographer`, `requestAnimationFrame`), for a beat on the screen that reads `position -heard`. ztk#660 tracks it.
- Import of data: first, a pattern from a file with `ztcl::json`. A discovery of a peer on the local network is a separate item that comes later, with its own review of the capabilities.
