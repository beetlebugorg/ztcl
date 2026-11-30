# The command reference: ztcl::audio. The format is in
# docs/dev/reference-format.md.

command ztcl::audio {
    area ztcl
    since 1.0.0-beta.6
    capability audio
    flags {--allow audio}
    synopsis {ztcl::audio SUBCOMMAND ?ARG ...?}
    summary {Plays sounds on a phone, and sets its audio session.}
    description {
        Plays sounds and sets the audio session of a phone. The command is not a package: it exists when the embedder turns on the capability `audio`, and a child interp has it only when its parent has it.

        The services come from `Interp.device_host` of the embedder, which ztk fills on Android and iOS. A host with no service for a subcommand, as the `ztcl` program on a desktop, gives the error `ZTCL AUDIO UNAVAILABLE`.

        The examples of this page run with `--allow audio` and no host.
    }
    returns {The result of the subcommand.}
    page modules/audio/
    see {ztcl::device}
    example {catch {ztcl::audio play -data RIFF} msg opts; list $msg [dict get $opts -errorcode]} {{audio is not available on this platform} {ZTCL AUDIO UNAVAILABLE}}
    error {ztcl::audio} {wrong # args: should be "ztcl::audio subcommand ?arg ...?"} {TCL WRONGARGS}
    error {ztcl::audio bogus} {unknown or ambiguous subcommand "bogus": must be play, session, stop, or volume} {TCL LOOKUP SUBCOMMAND}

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
        summary {Plays a sound.}
        description {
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
    }

    subcommand stop {
        synopsis {ztcl::audio stop HANDLE}
        summary {Stops a sound.}
        description {Stops the sound of HANDLE. Its `-command` runs with `{status stopped}` from the event loop, and a later end from the host runs no script. A handle that ended is no error.}
        returns {An empty string.}
        see {{ztcl::audio play}}
        example {ztcl::audio stop audio7} {}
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
}
