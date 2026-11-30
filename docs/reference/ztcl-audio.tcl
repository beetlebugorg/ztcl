# The command reference: ztcl::audio. The format is in
# docs/dev/reference-format.md.

command ztcl::audio {
    area ztcl
    since 1.0.0-beta.6
    capability audio
    flags {--allow audio}
    synopsis {ztcl::audio SUBCOMMAND ?ARG ...?}
    summary {Plays sounds on a phone, sets its audio session, and runs the audio engine.}
    description {
        Plays sounds and sets the audio session of a phone. The command is not a package: it exists when the embedder turns on the capability `audio`, and a child interp has it only when its parent has it.

        The services come from `Interp.device_host` of the embedder, which ztk fills on Android and iOS. A host with no service for a subcommand, as the `ztcl` program on a desktop, gives the error `ZTCL AUDIO UNAVAILABLE`.

        The audio engine (docs/dev/audio-engine.md) mixes sounds in ztcl with its own clock of frames: `configure`, `cget`, `load`, `unload`, `play` of a sound, `stop` of a voice, `position`, `render`, and `info`. Its ids behave as the ids of `after`: `sound1`, `voice2`. Its device `offline` needs no host, and `render` gives the bytes of the sound, the same on each platform.

        The examples of this page run with `--allow audio` and no host.
    }
    returns {The result of the subcommand.}
    page modules/audio/
    see {ztcl::device}
    example {catch {ztcl::audio play -data RIFF} msg opts; list $msg [dict get $opts -errorcode]} {{audio is not available on this platform} {ZTCL AUDIO UNAVAILABLE}}
    error {ztcl::audio} {wrong # args: should be "ztcl::audio subcommand ?arg ...?"} {TCL WRONGARGS}
    error {ztcl::audio bogus} {unknown or ambiguous subcommand "bogus": must be cget, configure, info, load, play, position, render, session, stop, unload, or volume} {TCL LOOKUP SUBCOMMAND}

    subcommand session {
        synopsis {ztcl::audio session ?KIND?}
        summary {Gives or sets the audio session.}
        description {With no KIND, gives the audio session of the interpreter: `ambient` until a script sets another one. With KIND, sets the session of the app and gives it: `ambient` mixes with the audio of other apps and follows the silent switch, `playback` plays with the switch on, and `solo` stops the audio of other apps (the audio focus of Android).}
        returns {The session.}
        argument KIND {
            type word
            summary {The session.}
            choice ambient {Mixes with other apps, and follows the silent switch.}
            choice playback {Plays with the silent switch on.}
            choice solo {Stops the audio of other apps.}
        }
        example {ztcl::audio session} {ambient}
        error {ztcl::audio session solo} {the audio session is not available on this platform} {ZTCL AUDIO UNAVAILABLE}
        error {ztcl::audio session loud} {bad session "loud": must be ambient, playback, or solo} NONE
    }

    subcommand play {
        synopsis {ztcl::audio play FILE ?OPTION VALUE ...?}
        synopsis {ztcl::audio play -data BYTES ?OPTION VALUE ...?}
        synopsis {ztcl::audio play SOUND ?-in MS|-at FRAME? ?-gain G? ?-pan P? ?-choke GROUP? ?-command SCRIPT?}
        summary {Plays a sound.}
        description {
            With SOUND, an id of `ztcl::audio load`, the audio engine starts a voice and gives its id, such as `voice2`. `-in MS` starts it that time from now, as `after`, and `-at FRAME` at that frame of the clock of the engine; with neither, it starts at once. `-gain` is 0 to 1, and 1 by default. `-pan` is -1 (left) to 1 (right), and 0 by default. `-choke GROUP` (1 to 65535) stops each other voice of the group when this one starts, with a short fade. `-command` runs SCRIPT at the end of the voice, from the event loop, with `{status done}` or `{status stopped}` appended. A word of the form `soundN` is always an id of the engine.


            Plays an audio file, such as WAV, MP3, or AAC, and gives its handle. FILE is a file that ztcl reads with the `open` and `read` of the script, so it follows the root folder of the interpreter and needs the capability `channels`. `-data` plays BYTES, the bytes of an audio file. The host decodes the bytes, at most 64 MiB.

            `-volume` is 0.0 to 1.0, and 1.0 by default. `-loop` plays the sound COUNT times, 1 to 1,000, or until `stop` with 0; the default is 1. `-command` runs SCRIPT at the end, from the event loop, with a dict appended: `{status done}`, `{status stopped}` after `stop`, or `{status error}` when the host cannot decode or play the bytes.
        }
        returns {A handle, such as `audio1`.}
        see {{ztcl::audio stop} {ztcl::audio volume}}
        example {catch {ztcl::audio play -data RIFF -volume 0.5} msg; set msg} {audio is not available on this platform} -note {A host with no audio, as a desktop.}
        error {ztcl::audio play -data RIFF -volume 2} {bad volume "2": must be 0.0 to 1.0} {ZTCL AUDIO VALUE}
        error {ztcl::audio play -data RIFF -loop -1} {bad loop count "-1": must be 0 to 1000} {ZTCL AUDIO VALUE}
        error {ztcl::audio play -data RIFF -speed 2} {bad option "-speed": must be -command, -loop, or -volume} NONE
        error {ztcl::audio play} {wrong # args: should be "ztcl::audio play file|-data bytes ?-volume v? ?-loop count? ?-command script?"} {TCL WRONGARGS}
        error {ztcl::audio play sound9} {sound "sound9" doesn't exist} {TCL LOOKUP AUDIO sound9}
    }

    subcommand stop {
        synopsis {ztcl::audio stop HANDLE}
        synopsis {ztcl::audio stop VOICE ?-in MS|-at FRAME?}
        summary {Stops a sound.}
        description {Stops the sound of HANDLE. Its `-command` runs with `{status stopped}` from the event loop, and a later end from the host runs no script. A handle that ended is no error. A VOICE of the engine stops at once, or `-in MS` from now, or `-at FRAME`, with a fade of 64 frames; a voice that ended is no error, as for `after cancel`.}
        returns {An empty string.}
        see {{ztcl::audio play}}
        example {ztcl::audio stop audio7} {}
        example {ztcl::audio stop voice7} {}
        error {ztcl::audio stop x1} {bad handle "x1"} {ZTCL AUDIO HANDLE}
    }

    subcommand volume {
        synopsis {ztcl::audio volume HANDLE ?VALUE?}
        summary {Gives or sets the volume of a sound.}
        description {With no VALUE, gives the volume of the sound of HANDLE. With VALUE, from 0.0 to 1.0, sets it and gives it. A sound that ended has no volume.}
        returns {The volume.}
        see {{ztcl::audio play}}
        example {catch {ztcl::audio volume audio4} msg; set msg} {no sound "audio4"} -note {No sound has that handle.}
        error {ztcl::audio volume audio4} {no sound "audio4"} {ZTCL AUDIO HANDLE}
        error {ztcl::audio volume x1} {bad handle "x1"} {ZTCL AUDIO HANDLE}
    }

    subcommand configure {
        synopsis {ztcl::audio configure ?OPTION? ?VALUE OPTION VALUE ...?}
        synopsis {ztcl::audio configure ID ?OPTION? ?VALUE OPTION VALUE ...?}
        summary {Gives or sets the options of the audio engine or of an id.}
        description {
            As the `configure` of a widget: with no OPTION, gives a list of each option and its value; with one OPTION, gives its value; with pairs, sets them. An error sets no option.

            The options of the engine: `-device` is `none` (the default, no engine), `offline` (an engine with no sound card, for `render`), or `default` (the sound card, from stage 3 of the engine). `-rate` is the rate in Hz, 8000 to 192000, and 48000 by default; it changes only with no sound loaded. `-latency` asks for the buffer of the device in ms. `-command` is the script of the events of the engine. A change of `-device` or `-rate` ends the voices; the sounds stay.

            The options of a sound: `-gain`, and the read-only `-frames` and `-length` (ms). The options of a voice: `-gain`, `-pan`, and the read-only `-sound`.
        }
        returns {The options, a value, or an empty string.}
        see {{ztcl::audio cget}}
        example {ztcl::audio configure -device offline -rate 44100; ztcl::audio configure} {-command {} -device offline -latency 0 -rate 44100}
        error {ztcl::audio configure -device default} {the audio device is not available on this platform} {ZTCL AUDIO UNAVAILABLE}
        error {ztcl::audio configure -device loud} {bad device "loud": must be default, none, or offline} NONE
        error {ztcl::audio configure -fast 1} {bad option "-fast": must be -command, -device, -latency, or -rate} NONE
        error {ztcl::audio configure voice7 -gain 1} {voice "voice7" doesn't exist} {TCL LOOKUP AUDIO voice7}
    }

    subcommand cget {
        synopsis {ztcl::audio cget OPTION}
        synopsis {ztcl::audio cget ID OPTION}
        summary {Gives an option of the audio engine or of an id.}
        description {Gives the value of OPTION of the engine, or of the sound or voice ID, as `configure` with one option does.}
        returns {The value.}
        see {{ztcl::audio configure}}
        example {ztcl::audio cget -device} {none}
        example {ztcl::audio configure -device offline; set s [ztcl::audio load -wave sine -length 10]; ztcl::audio cget $s -frames} {480}
        error {ztcl::audio cget sound4 -gain} {sound "sound4" doesn't exist} {TCL LOOKUP AUDIO sound4}
    }

    subcommand load {
        synopsis {ztcl::audio load FILE ?-gain G?}
        synopsis {ztcl::audio load -data BYTES ?-gain G?}
        synopsis {ztcl::audio load -wave sine|square|saw|noise ?OPTION VALUE ...?}
        summary {Makes a sound of the audio engine.}
        description {
            Decodes a WAV file one time and resamples it to the rate of the engine, or makes a wave, and gives the id of the sound, such as `sound1`. The sound is stereo f32 in the memory of the interpreter, so it counts in its memory limit. WAV files have PCM of 8, 16, 24, or 32 bits, or 32-bit float, with 1 or 2 channels; other formats come with the host of stage 3. FILE follows the root folder and needs the capability `channels`, as `play FILE`.

            The options of `-wave`: `-freq` (Hz, 1000 by default), `-length` (ms, 100), and an envelope: `-attack` (ms, 1), `-decay` (ms, 0), `-sustain` (0 to 1, 1), and `-release` (ms, 5). `-gain` (0 to 1) scales the sound. A sound is at most 20 minutes long.
        }
        returns {The id of the sound.}
        see {{ztcl::audio play} {ztcl::audio unload}}
        example {ztcl::audio configure -device offline; ztcl::audio load -wave square -freq 1500 -length 30 -decay 25 -sustain 0} {sound1}
        error {ztcl::audio configure -device none; ztcl::audio load -wave sine} {no audio device: use ztcl::audio configure -device} {ZTCL AUDIO DEVICE}
    }

    subcommand unload {
        synopsis {ztcl::audio unload SOUND}
        summary {Frees a sound of the audio engine.}
        description {Stops each voice of SOUND, with `{status stopped}` for each `-command`, and frees its memory.}
        returns {An empty string.}
        see {{ztcl::audio load}}
        example {ztcl::audio configure -device offline; set s [ztcl::audio load -wave sine]; ztcl::audio unload $s; ztcl::audio info} {}
        error {ztcl::audio unload sound3} {sound "sound3" doesn't exist} {TCL LOOKUP AUDIO sound3}
    }

    subcommand position {
        synopsis {ztcl::audio position}
        summary {Gives the clock of the audio engine.}
        description {Gives a dict: `frame`, the count of frames that the engine played since its start; `ms`, the same time in milliseconds; and `time`, the time of that frame on the clock of the host in nanoseconds (for the device `offline`, the time of the frames).}
        returns {A dict with the keys `frame`, `ms`, and `time`.}
        see {{ztcl::audio render}}
        example {ztcl::audio configure -device offline; ztcl::audio render 10; ztcl::audio position} {frame 480 ms 10 time 10000000}
        error {ztcl::audio position x} {wrong # args: should be "ztcl::audio position"} {TCL WRONGARGS}
    }

    subcommand render {
        synopsis {ztcl::audio render MS ?-format s16|f32?}
        summary {Renders the sound of the device offline.}
        description {With the device `offline`, mixes MS milliseconds of the voices, moves the clock, and gives the bytes: interleaved stereo, little-endian, 16-bit integers by default or 32-bit floats with `-format f32`. Each run of the same script gives the same bytes, on each platform. The ends of the voices queue their `-command` for the event loop. `render` spends one compute unit for each block of 64 frames of each voice. MS is at most 600,000.}
        returns {A byte array.}
        see {{ztcl::audio position} {ztcl::audio play}}
        example {ztcl::audio configure -device offline; string length [ztcl::audio render 10]} {1920}
        error {ztcl::audio configure -device none; ztcl::audio render 10} {no audio device: use ztcl::audio configure -device} {ZTCL AUDIO DEVICE}
        error {ztcl::audio configure -device offline; ztcl::audio render 10 -format mp3} {bad format "mp3": must be f32 or s16} NONE
    }

    subcommand info {
        synopsis {ztcl::audio info ?ID?}
        summary {Gives the ids of the audio engine, or the facts of one.}
        description {With no ID, gives the ids of the sounds and of the voices that play, as `after info`. With ID, gives a dict: `type` (`sound` or `voice`) and the options of the id without their dash.}
        returns {A list of ids, or a dict.}
        see {{ztcl::audio configure}}
        example {ztcl::audio configure -device offline; set s [ztcl::audio load -wave sine -length 10]; ztcl::audio info $s} {type sound frames 480 gain 1 length 10}
        error {ztcl::audio info voice5} {voice "voice5" doesn't exist} {TCL LOOKUP AUDIO voice5}
    }
}
