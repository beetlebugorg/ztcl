# The audio engine

This folder plays sounds with exact timing and records from the microphone. It mixes voices, runs repeating patterns such as a metronome or a drum loop, and sends the result to the sound system of each platform. Scripts use it as `ztcl::audio`.

The command itself is registered in [src/audio.zig](../audio.zig). It also has the simpler calls that pass a sound file to the host.

## How it works

Follow `ztcl::audio play sound1`:

1. `dispatch` in [cmd.zig](cmd.zig) calls `play`, which ends in `startVoice`. The sound was decoded earlier by [sound.zig](sound.zig).
2. `startVoice` puts a small "play" command in a ring buffer. It touches no part of the mixer.
3. The sound system needs the next few milliseconds of audio and calls the engine from its own thread. That call reaches `Engine.render` in [engine.zig](engine.zig).
4. `render` reads the waiting commands, starts each voice at its exact frame, and mixes all of them into the buffer.
5. When the voice ends, the engine puts an event in another ring. The event loop finds it and runs the `-command` of the script.

So there are two threads that share only ring buffers. A pattern works the same way: `render` starts its voices at the right frames, and [tempo.zig](tempo.zig) converts beats to frames.

## Where to look

| To change | Open |
|---|---|
| A subcommand or an option | [cmd.zig](cmd.zig) |
| Mixing, voices, or how a pattern plays | [engine.zig](engine.zig) |
| Tempo and beats | [tempo.zig](tempo.zig) |
| WAV files, resampling, or the built-in waves | [sound.zig](sound.zig) |
| Output on macOS and iOS | [coreaudio.zig](coreaudio.zig) |
| Phone calls, headphones, and the lock screen on iOS | [coreaudio_session.zig](coreaudio_session.zig) |
| Output on Linux, Windows, or Android | [alsa.zig](alsa.zig), [wasapi.zig](wasapi.zig), or [aaudio.zig](aaudio.zig) |
| The microphone | [mic.zig](mic.zig) for the command, and the `_in.zig` file of the platform |

## What to watch out for

- `Engine.render` runs on a real-time thread. It may not allocate, free, lock, or call the system. One slow call is a click in the sound.
- That is also why the engine never frees memory. It passes a finished sound or pattern back on a ring, and the interpreter thread frees it.
- Each ring has one writer and one reader. Do not write to one from a second thread.
- Time is counted in whole frames, with integer math. Do not add up floating point seconds: a long pattern drifts.
- The samples must be the same on each platform, so the math has a fixed order and strict floating point.
- The microphone has a capability of its own, `mic`. The capability `audio` alone does not turn it on.
- The sound libraries load at run time. A machine without one gives an error when the script opens the device, and the program still starts.

## How to test it

`zig build test` runs [cmd_test.zig](cmd_test.zig) and the `test` blocks. The engine tests need no sound card, because they use the device `offline`. You can do the same in a script: after `ztcl::audio configure -device offline`, `ztcl::audio render 2000` returns two seconds of sound as bytes. Most ALSA tests use a fake library. The sound of a real device needs a check by ear.

## Read more

- [The design](../../docs/dev/audio-engine.md)
- [The module page](../../docs/modules/audio.md)
