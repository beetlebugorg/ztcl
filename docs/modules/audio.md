# Module ztcl::audio

`ztcl::audio` plays sounds on a phone, and sets its audio session.

```tcl
ztcl::audio session ambient
set ding [ztcl::audio play sounds/ding.wav -volume 0.8 -command {apply {{end} {
    puts "the sound ended: [dict get $end status]"
}}}]
```

The command is not a package: it exists when the embedder turns on the capability `audio`, and it is absent otherwise. A child interp has it only when its parent has it. The services come from the embedder (`Interp.device_host`, as for [ztcl::device](device.md)): ztk fills them on Android and iOS. With no service, a subcommand gives the error `ZTCL AUDIO UNAVAILABLE`, as on a desktop.

## Commands

| Command | What it does |
|---|---|
| `ztcl::audio session ?KIND?` | Gives the audio session, or sets it: `ambient` (the default) mixes with the audio of other apps and follows the silent switch, `playback` plays with the switch on, and `solo` stops the audio of other apps (the audio focus of Android). |
| `ztcl::audio play FILE ?OPTION VALUE ...?` | Plays an audio file, such as WAV, MP3, or AAC, and gives a handle such as `audio1`. |
| `ztcl::audio play -data BYTES ?OPTION VALUE ...?` | Plays the bytes of an audio file, such as the result of `read` or of `binary`. |
| `ztcl::audio stop HANDLE` | Stops a sound. A handle that ended is no error. |
| `ztcl::audio volume HANDLE ?VALUE?` | Gives the volume of a sound that plays, or sets it, from 0.0 to 1.0. |

The options of `play`:

| Option | What it does |
|---|---|
| `-volume V` | The volume, from 0.0 to 1.0. The default is 1.0. |
| `-loop COUNT` | Plays the sound COUNT times, 1 to 1,000, or until `stop` with 0. The default is 1. |
| `-command SCRIPT` | Runs SCRIPT at the end of the sound, from the event loop, with a dict appended: `{status done}`, `{status stopped}` after `stop`, or `{status error}` when the host cannot decode or play it. |

ztcl reads FILE with the `open` and `read` of the script, so a file follows the root folder of the interpreter and needs the capability `channels`; with no `channels`, `play` gives an error, and `-data` plays the bytes. The host gets only the bytes, at most 64 MiB, and opens no path.

A `-command` needs the event loop: a script with no `vwait` and no Tk never sees the end, as with `after`. While a sound plays, the event loop wakes at least every 20 milliseconds. The interpreter stops each sound when it ends.

## The audio engine

The engine mixes sounds in ztcl, with its own clock of frames, so a voice starts at an exact frame. It is stage 1 of `docs/dev/audio-engine.md`: the device `offline`, which needs no sound card and gives the bytes of the sound with `render`, the same on each platform. The sound card comes with the hosts of stage 3, and the sequencer of patterns with stage 2.

```tcl
ztcl::audio configure -device offline -rate 48000
set click [ztcl::audio load -wave square -freq 1500 -length 30 -decay 25 -sustain 0]
foreach beat {0 1 2 3} {
    ztcl::audio play $click -at [expr {$beat * 24000}] -gain [expr {$beat ? 0.6 : 1.0}]
}
set bytes [ztcl::audio render 2000]   ;# 2 s at 120 BPM: 4 clicks, 16-bit stereo
```

| Command | What it does |
|---|---|
| `ztcl::audio configure ?OPTION VALUE ...?` | The options of the engine, as a widget: `-device` (`none`, `offline`, or `default`), `-rate` (Hz), `-latency` (ms), and `-command`. |
| `ztcl::audio cget OPTION` | One option of the engine. |
| `ztcl::audio load FILE\|-data BYTES\|-wave SHAPE ?OPTION VALUE ...?` | Makes a sound: a WAV file decoded and resampled to the rate, or a wave (`sine`, `square`, `saw`, `noise`) with `-freq`, `-length`, and an envelope (`-attack`, `-decay`, `-sustain`, `-release`). Gives an id such as `sound1`. |
| `ztcl::audio unload SOUND` | Frees a sound, and stops its voices. |
| `ztcl::audio play SOUND ?OPTION VALUE ...?` | Starts a voice `-in MS` from now or `-at FRAME`, with `-gain`, `-pan`, `-choke GROUP`, and `-command`. Gives an id such as `voice2`. |
| `ztcl::audio stop VOICE ?-in MS\|-at FRAME?` | Stops a voice with a short fade. A voice that ended is no error, as for `after cancel`. |
| `ztcl::audio configure ID ?OPTION VALUE ...?`, `cget ID OPTION` | The options of a sound (`-gain`, `-frames`, `-length`) or of a voice (`-gain`, `-pan`, `-sound`). |
| `ztcl::audio position` | The clock: `frame`, `ms`, and `time` (ns). |
| `ztcl::audio render MS ?-format s16\|f32?` | With the device `offline`: mixes MS milliseconds and gives the bytes. |
| `ztcl::audio info ?ID?` | The live ids, as `after info`, or the facts of one id. |

The ids behave as the ids of `after`. A `-command` gets one dict appended, as `fileevent` and `trace` do: `{status done}` or `{status stopped}`. The errors are those of Tcl: `sound "sound9" doesn't exist`, with the errorCode `TCL LOOKUP AUDIO sound9`. The PCM of each sound counts in the memory limit of the interpreter, and `render` spends compute units.

## The host

An embedder gives the functions `session`, `play`, `volume`, and `stop` of `Interp.device_host`. `play` gets a `Sink`, a handle, and the bytes, the volume, and the count of plays; it posts the end of the sound to the sink as a `sound` reading, from any thread. A sound is a handle of the same table as the watches of `ztcl::device`, `ztcl::location`, and `ztcl::motion`. After `stop` of a handle, the interpreter ignores its end.
