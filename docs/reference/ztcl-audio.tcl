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

        The services come from `Interp.hosts.device` of the embedder, which ztk fills on each system. A host with no service for a subcommand, as the `ztcl` program for `session`, gives the error `ZTCL AUDIO UNAVAILABLE`. `play FILE` plays on the audio engine when the host has a sound output and no player of its own.

        The audio engine (docs/dev/audio-engine.md) mixes sounds in ztcl with its own clock of frames: `configure`, `cget`, `load`, `unload`, `play` of a sound, `pattern`, `tempo`, `stop` of a voice or a pattern, `position`, `render`, and `info`. Its ids behave as the ids of `after`: `sound1`, `voice2`, `pattern3`. Its device `offline` needs no host, and `render` gives the bytes of the sound, the same on each platform.

        The examples of this page run with `--allow audio` and no host.
    }
    returns {The result of the subcommand.}
    page modules/audio/
    see {ztcl::device}
    example {ztcl::audio configure -device offline; catch {ztcl::audio play -data RIFF} msg opts; list $msg [dict get $opts -errorcode]} {{not a WAV file of PCM or float, with 1 or 2 channels} {ZTCL AUDIO FORMAT}}
    error {ztcl::audio} {wrong # args: should be "ztcl::audio subcommand ?arg ...?"} {TCL WRONGARGS}
    error {ztcl::audio bogus} {unknown or ambiguous subcommand "bogus": must be cget, configure, info, inputs, listen, load, pattern, play, position, render, session, stop, tempo, unload, or volume} {TCL LOOKUP SUBCOMMAND}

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

            A note with `-in` or `-at` waits in the schedule of the engine, in the order of its start, and takes a voice only when it starts. When each voice of `-voices` sounds at a start, the engine stops the quietest voice, of those the oldest, and gives it `{status stopped}`; it never takes a note that has yet to start. The schedule holds `-schedule` notes, 256 by default: a play past that gives `ZTCL AUDIO FULL`, and no note is dropped. `ztcl::audio info engine` gives the counts.


            Plays an audio file, such as WAV, MP3, or AAC, and gives its handle. FILE is a file that ztcl reads with the `open` and `read` of the script, so it follows the root folder of the interpreter and needs the capability `channels`. `-data` plays BYTES, the bytes of an audio file. The host decodes the bytes, at most 64 MiB.

            A host with no player of its own, such as the `ztcl` program on macOS, Linux, and Windows, plays the file on the audio engine. When no device is set, it starts the device `default`. It loads the sound as `load` does and plays it as a voice, so the handle is the id of the voice, such as `voice2`, for `stop` and `volume`. The end of the voice unloads the sound.

            `-volume` is 0.0 to 1.0, and 1.0 by default. `-loop` plays the sound COUNT times, 1 to 1,000, or until `stop` with 0; the default is 1. `-command` runs SCRIPT at the end, from the event loop, with a dict appended: `{status done}`, `{status stopped}` after `stop`, or `{status error}` when the host cannot decode or play the bytes.
        }
        returns {A handle, such as `audio1`, or the id of a voice of the engine, such as `voice2`.}
        see {{ztcl::audio stop} {ztcl::audio volume}}
        example {ztcl::audio configure -device offline; set wav [binary format a4ia4a4issiissa4is2 RIFF 40 WAVE {fmt } 16 1 1 48000 96000 2 16 data 4 {100 100}]; set v [ztcl::audio play -data $wav -volume 0.5]; list $v [ztcl::audio volume $v]} {voice2 0.5} -note {A host with no player: the sound plays on the audio engine, here on the device `offline`.}
        error {ztcl::audio play -data RIFF -volume 2} {bad volume "2": must be 0.0 to 1.0} {ZTCL AUDIO VALUE}
        error {ztcl::audio play -data RIFF -loop -1} {bad loop count "-1": must be 0 to 1000} {ZTCL AUDIO VALUE}
        error {ztcl::audio play -data RIFF -speed 2} {bad option "-speed": must be -command, -loop, or -volume} NONE
        error {ztcl::audio play} {wrong # args: should be "ztcl::audio play file|-data bytes ?-volume v? ?-loop count? ?-command script?"} {TCL WRONGARGS}
        error {ztcl::audio play sound9} {sound "sound9" doesn't exist} {TCL LOOKUP AUDIO sound9}
        option -in {
            type {integer}
            summary {Starts the voice that many milliseconds from now.}
        }
        option -at {
            type {integer}
            summary {Starts the voice at that frame of the clock of the engine.}
        }
        option -gain {
            type {number}
            summary {Sets the gain of the voice, from 0 to 1.}
        }
        option -pan {
            type {number}
            summary {Sets the pan of the voice, from -1 (left) to 1 (right).}
        }
        option -choke {
            type {integer}
            summary {Stops each other voice of the group when this voice starts.}
        }
        option -command {
            type {script}
            summary {Sets the script that runs at the end of the voice.}
        }
    }

    subcommand pattern {
        synopsis {ztcl::audio pattern TRACKS ?OPTION VALUE ...?}
        summary {Starts a pattern of steps in the sequencer of the audio engine.}
        flags {--allow audio,event}
        description {
            Starts a pattern and gives its id, such as `pattern3`. The engine plays each hit at its exact frame. Its clock has 960 ticks for each quarter note, and its math of time uses integers only, so a pattern keeps its time over each length of play, and each platform gives the same frames.

            TRACKS is a list of `SOUND STEPS` pairs, as a dict. SOUND is an id of `ztcl::audio load`, or a list `SOUND ?-choke GROUP? ?-gain G? ?-pan P?`. `-choke` puts the hits of the track in a choke group (1 to 65535), the same groups as `play -choke`, so an open and a closed hi-hat stop each other. `-gain` (0 to 1, 1 by default) scales each hit of the track, and `-pan` (-1 to 1, 0 by default) places it.

            STEPS is a list with one element for each step: `X` (an accent, gain 1), `x` (a hit at the gain of `-accent`), `.` (a rest), a gain from 0 to 1, or a list `{X TICKS}`: the hit and its offset of 0 to 959 ticks after its place on the grid. A track of fewer steps than a bar repeats. A track can also hold the steps of several whole bars. The cycle of the pattern is its longest track, and one bar at least. A shorter track starts again at the start of each cycle.

            `-command` runs SCRIPT from the event loop at the first step of each beat, with a dict appended: `bar` (0 or less in a count-in), `beat`, `step` (the step in the bar, from 1), `accent` (1 when a hit of the step is an accent), `muted` (1 in a muted bar of `-gap`), and `frame`. The script runs late by design. Use it for the screen, and `position` for the time.

            At most 16 patterns play at once, each with at most 64 tracks of at most 256 steps. The tracks count in the memory limit of the interpreter. A pattern ends at `stop`, or after the bars of `-loop`; the voices of its hits play to their end.
        }
        returns {The id of the pattern.}
        see {{ztcl::audio tempo} {ztcl::audio stop} {ztcl::audio configure} {ztcl::audio position}}
        example {ztcl::audio configure -device offline; set s [ztcl::audio load -wave square -freq 1500 -length 30]; ztcl::audio pattern [list $s {X x x x}] -tempo 96} {pattern2}
        example {set ::b {}; ztcl::audio pattern [list $s {X x}] -meter 2/4 -command {lappend ::b}; ztcl::audio render 700; update; set ::b} {{bar 1 beat 1 step 1 accent 1 muted 0 frame 0} {bar 1 beat 2 step 2 accent 0 muted 0 frame 24000}} -note {Two beats of 120 BPM in 0.7 seconds at 48 kHz.}
        error {ztcl::audio pattern [list sound1 {X y}]} {bad step "y": must be X, x, ., a gain from 0 to 1, or {X TICKS}} NONE
        error {ztcl::audio pattern [list sound1 {X x x x x x}]} {bad track of 6 steps: a track longer than a bar has whole bars of 4 steps} {ZTCL AUDIO VALUE}
        error {ztcl::audio pattern [list sound9 x]} {sound "sound9" doesn't exist} {TCL LOOKUP AUDIO sound9}
        error {ztcl::audio pattern [list sound1 [lrepeat 300 x]]} {too many steps in a track: at most 256} {ZTCL AUDIO LIMIT}
        error {ztcl::audio pattern} {wrong # args: should be "ztcl::audio pattern tracks ?option value ...?"} {TCL WRONGARGS}

        option -tempo {
            type number
            value BPM
            default 120
            summary {The tempo in beats a minute, 20 to 400.}
            description {The beat is the note of the denominator of `-meter`, as musicians count: 7/8 at 210 is 210 eighth notes a minute. `ztcl::audio tempo` changes it at once, at a bar, or at a frame.}
            example {ztcl::audio cget [ztcl::audio pattern [list $s x] -tempo 90] -tempo} {90}
            error {ztcl::audio pattern [list $s x] -tempo 500} {bad tempo "500": must be 20 to 400} {ZTCL AUDIO VALUE}
        }
        option -meter {
            type text
            value N/D
            default 4/4
            summary {The beats of a bar and the note of a beat.}
            description {N is 1 to 32, and D is 1, 2, 4, 8, 16, or 32. A beat has 3840 / D ticks.}
            example {ztcl::audio cget [ztcl::audio pattern [list $s {X x x}] -meter 3/4] -meter} {3/4}
            error {ztcl::audio pattern [list $s x] -meter 5/3} {bad meter "5/3": must be N/D with N from 1 to 32 and D 1, 2, 4, 8, 16, or 32} {ZTCL AUDIO VALUE}
        }
        option -subdivision {
            type integer
            value N
            default 1
            summary {The steps of a beat: 2 for eighths, 4 for sixteenths.}
            description {N is 1 to 16, and divides the ticks of a beat, so each step has a whole count of ticks.}
            example {ztcl::audio cget [ztcl::audio pattern [list $s {X x x x x x x x}] -subdivision 2] -subdivision} {2}
            error {ztcl::audio pattern [list $s x] -subdivision 7} {bad subdivision "7": must divide the 960 ticks of a beat} {ZTCL AUDIO VALUE}
        }
        option -swing {
            type number
            value S
            default 0
            summary {Delays each second step by S of a step, 0 to 0.5.}
            description {
                For an off-step ratio r of a pair of steps, S = 2 × (r − 0.5): 0 is straight (r = 0.5), 0.333 a triplet feel (r = 0.667), and 0.5 a hard swing (r = 0.75). With `-subdivision 4` the steps of a beat land at 0, 1/4 + S/4, 1/2, and 3/4 + S/4 of the beat. The delay is rounded to a whole tick.
            }
            example {ztcl::audio cget [ztcl::audio pattern [list $s {X x x x x x x x}] -subdivision 2 -swing 0.333] -swing} {0.333}
            error {ztcl::audio pattern [list $s x] -swing 0.6} {bad swing "0.6": must be 0 to 0.5} {ZTCL AUDIO VALUE}
        }
        option -accent {
            type number
            value G
            default 0.6
            summary {The gain of a step `x`, 0 to 1.}
            description {A step `X` has the gain 1, and a step `x` the gain G. A count-in plays its first beat at gain 1 and the others at G.}
            example {ztcl::audio cget [ztcl::audio pattern [list $s {X x}] -accent 0.4] -accent} {0.4}
            error {ztcl::audio pattern [list $s x] -accent 2} {bad accent "2": must be 0 to 1} {ZTCL AUDIO VALUE}
        }
        option -loop {
            type integer
            value BARS
            default 0
            summary {The bars to play, or 0 to play until `stop`.}
            description {The pattern ends at the start of bar BARS + 1. The bars of `-countin` are not in the count.}
            example {set p [ztcl::audio pattern [list $s x] -loop 1]; ztcl::audio render 2100; expr {$p in [ztcl::audio info]}} {0}
            error {ztcl::audio pattern [list $s x] -loop -1} {bad loop "-1": must be 0 to 1000000} {ZTCL AUDIO VALUE}
        }
        option -gap {
            type list
            value {{PLAY MUTE}}
            default {{}}
            summary {Plays PLAY bars, then mutes MUTE bars, and again.}
            description {A muted bar plays no hit, and posts its beats with `muted 1`. `position` gives `muted 1` in it. An empty list plays each bar. PLAY is 1 to 1000, and MUTE 0 to 1000.}
            example {set p [ztcl::audio pattern [list $s x] -gap {1 1}]; ztcl::audio render 2100; ztcl::audio position $p} {bar 2 beat 1 step 1 muted 1}
            error {ztcl::audio pattern [list $s x] -gap {1 2 3}} {bad gap "1 2 3": must be {} or {PLAY MUTE}} {ZTCL AUDIO VALUE}
        }
        option -countin {
            type integer
            value BARS
            default 0
            summary {Plays BARS bars of the beat before bar 1, 0 to 16.}
            description {A count-in bar plays the sound of the first track on each beat. Its bars have the numbers 0 and less.}
            example {set p [ztcl::audio pattern [list $s x] -countin 1]; ztcl::audio position $p} {bar 0 beat 1 step 1 muted 0}
            error {ztcl::audio pattern [list $s x] -countin 20} {bad count-in "20": must be 0 to 16} {ZTCL AUDIO VALUE}
        }
        option -in {
            type number
            value MS
            summary {Starts the pattern MS milliseconds from now.}
            description {With neither `-in` nor `-at`, the pattern starts at the frame of now. `-at FRAME` starts it at that frame of the clock of the engine.}
            example {set p [ztcl::audio pattern [list $s x] -in 1000]; ztcl::audio render 500; ztcl::audio position $p} {bar 1 beat 1 step 1 muted 0}
            error {ztcl::audio pattern [list $s x] -at -1} {bad frame "-1": must be 0 or more} {ZTCL AUDIO VALUE}
        }
        option -command {
            type script
            value SCRIPT
            summary {Runs SCRIPT at each beat, with the dict of the beat appended.}
            description {The script runs from the event loop, so it needs `vwait`, `update`, or the event loop of Tk.}
            example {ztcl::audio cget [ztcl::audio pattern [list $s x] -command {lappend ::b}] -command} {lappend ::b}
            noerrors {Each script is a valid value.}
        }
    }

    subcommand tempo {
        synopsis {ztcl::audio tempo PATTERN BPM ?-bar N|-at FRAME?}
        summary {Changes the tempo of a pattern at once, at a bar, or at a frame.}
        description {
            With no option, the new tempo starts at once. With `-bar N` it starts exactly on the first step of bar N; a bar that started gives the change at the next step. With `-at FRAME` it starts at the first tick at or after that frame. The position of the pattern stays continuous: the beats after the change are exact at the new tempo. BPM is 20 to 400.

            At most 8 changes of a pattern wait at one time. `cget PATTERN -tempo` gives the tempo that plays now.
        }
        returns {An empty string.}
        see {{ztcl::audio pattern} {ztcl::audio cget}}
        example {ztcl::audio configure -device offline; set s [ztcl::audio load -wave sine -length 10]; set m [ztcl::audio pattern [list $s {X x x x}] -tempo 96]; ztcl::audio tempo $m 104 -bar 2; ztcl::audio render 2600; ztcl::audio cget $m -tempo} {104} -note {Bar 2 starts at 2.5 seconds at 96 BPM.}
        example {ztcl::audio tempo $m 90; ztcl::audio cget $m -tempo} {90}
        error {ztcl::audio tempo pattern9 100} {pattern "pattern9" doesn't exist} {TCL LOOKUP AUDIO pattern9}
        error {ztcl::audio tempo $m 500} {bad tempo "500": must be 20 to 400} {ZTCL AUDIO VALUE}
        error {ztcl::audio tempo $m 100 -bar 0} {bad bar "0": must be 1 or more} {ZTCL AUDIO VALUE}
        error {ztcl::audio tempo $m} {wrong # args: should be "ztcl::audio tempo pattern bpm ?-bar n|-at frame?"} {TCL WRONGARGS}
        option -bar {
            type {integer}
            summary {Starts the new tempo on the first step of that bar.}
        }
        option -at {
            type {integer}
            summary {Starts the new tempo at the first tick at or after that frame.}
        }
    }

    subcommand listen {
        synopsis {ztcl::audio listen ?-rate HZ? ?-device NAME? ?-block MS? -command SCRIPT}
        summary {Opens a sound input, such as a microphone, and gives its samples to a script.}
        description {
            Opens the input NAME of `ztcl::audio inputs`, or the default input, and gives a handle such as `mic3`. `-rate` is the rate to ask for, from 8000 to 192000 (48000 by default); the system can give another. SCRIPT runs from the event loop for each block of `-block` milliseconds (20 by default, 5 to 1000), with the list of its mono samples from -1 to 1 appended. An interpreter has one input at a time. `ztcl::audio stop HANDLE` closes it.

            It needs the capability `mic`, which registers `ztcl::audio::listen` and `ztcl::audio::inputs`, and the event loop. The OS can ask the user for permission before the first input: macOS and iOS show a prompt, Android needs the permission RECORD_AUDIO, and Windows has a privacy setting for the microphone. A denied permission gives the error `ZTCL AUDIO INPUT`.
        }
        returns {The handle of the input.}
        flags {--allow audio,mic,event}
        capability mic
        see {{ztcl::audio inputs} {ztcl::audio stop}}
        example {catch {ztcl::audio listen -rate 5 -command {}} msg; set msg} {bad rate "5": must be 8000 to 192000} -note {The rate is checked before the input opens.}
        error {ztcl::audio listen} {wrong # args: should be "ztcl::audio listen ?-rate HZ? ?-device NAME? ?-block MS? -command SCRIPT"} {TCL WRONGARGS}
        error {ztcl::audio listen -block 1 -command {}} {bad block "1": must be 5 to 1000 milliseconds} {ZTCL AUDIO VALUE}
        error {ztcl::audio listen -x 1 -command {}} {bad option "-x": must be -block, -command, -device, or -rate} {ZTCL AUDIO OPTION}
        option -rate {
            type {integer}
            summary {Sets the rate to ask for, from 8000 to 192000 Hz.}
        }
        option -device {
            type {string}
            summary {Sets the input to open, a name of `ztcl::audio inputs`.}
        }
        option -block {
            type {integer}
            summary {Sets the length of each block of samples, from 5 to 1000 milliseconds.}
        }
    }

    subcommand inputs {
        synopsis {ztcl::audio inputs}
        summary {Gives the names of the sound inputs.}
        description {Gives the names that `-device` of `ztcl::audio listen` accepts. On Linux these are the ALSA PCMs with an input, such as `default` and `hw:CARD=PCH,DEV=0`. On Windows these are the names of the active capture endpoints of the Sound settings, the default first, such as `Microphone Array (Realtek(R) Audio)`; `-device` also accepts the id of an endpoint. It needs the capability `mic`.}
        returns {A list of names.}
        flags {--allow audio,mic,event}
        capability mic
        example {set names [expr {[catch {ztcl::audio inputs} r] ? {} : $r}]; string is list $names} 1 -note {The names depend on the machine.}
        noerrors {A build with no sound input for the platform gives the error `a sound input is not available on this platform`, with the code `ZTCL AUDIO UNAVAILABLE`.}
    }

    subcommand stop {
        synopsis {ztcl::audio stop HANDLE}
        synopsis {ztcl::audio stop MIC}
        synopsis {ztcl::audio stop VOICE ?-in MS|-at FRAME?}
        synopsis {ztcl::audio stop PATTERN ?-in MS|-at FRAME?}
        summary {Stops a sound or a pattern.}
        description {Stops the sound of HANDLE. Its `-command` runs with `{status stopped}` from the event loop, and a later end from the host runs no script. A handle that ended is no error. A VOICE of the engine stops at once, or `-in MS` from now, or `-at FRAME`, with a fade of 64 frames; a voice that ended is no error, as for `after cancel`. A PATTERN plays no step at or after the frame of the stop; the voices of its hits play to their end. A pattern that ended is no error. A handle `micN` of `ztcl::audio listen` closes the sound input.}
        returns {An empty string.}
        see {{ztcl::audio play} {ztcl::audio pattern}}
        example {ztcl::audio stop audio7} {}
        example {ztcl::audio stop voice7} {}
        example {ztcl::audio stop pattern7} {}
        error {ztcl::audio stop x1} {bad handle "x1"} {ZTCL AUDIO HANDLE}
        option -in {
            type {integer}
            summary {Stops the voice or the pattern that many milliseconds from now.}
        }
        option -at {
            type {integer}
            summary {Stops the voice or the pattern at that frame.}
        }
    }

    subcommand volume {
        synopsis {ztcl::audio volume HANDLE ?VALUE?}
        summary {Gives or sets the volume of a sound.}
        description {With no VALUE, gives the volume of the sound of HANDLE. With VALUE, from 0.0 to 1.0, sets it and gives it. A sound that ended has no volume. For a voice of `play FILE` on the audio engine, the volume is the `-gain` of the voice.}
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

            The options of the engine: `-device` is `none` (the default, no engine), `offline` (an engine with no sound card, for `render`), or `default` (the sound card, from stage 3 of the engine). A host with no sound output gives `ZTCL AUDIO UNAVAILABLE` for `default`: the `ztcl` program has one on Windows, macOS, and Linux with libc. A host with named outputs also accepts the name of one: on Linux the name of a PCM of ALSA, such as `hdmi:CARD=vc4hdmi0`, and on Windows the name of an active output in the Sound settings, such as `Speakers (Realtek(R) Audio)`, or the id of its endpoint. `cget -device` gives that name. A name with no output gives `ZTCL AUDIO UNAVAILABLE`. `-rate` is the rate in Hz, 8000 to 192000, and 48000 by default; it changes only with no sound loaded. `-latency` asks for the buffer of the device in ms. `-command` is the script of the events of the engine. A change of `-device` or `-rate` ends the voices; the sounds stay. `-voices` is the count of voices that sound at once, 1 to 64, and 64 by default. `-schedule` is the count of notes that can wait for their start, 1 to 16384, and 256 by default; the engine makes its buffer at the first play, and it counts in the memory limit. It cannot go below the notes that wait.

            The events of the audio session of the device `default` come to `-command` as a dict: `{interruption began ?reason REASON?}`, `{interruption ended resume 0|1}`, `{route OUTPUT reason REASON lead MS}`, `{remote play|pause|toggle|next|previous}`, and `{xrun COUNT}`. `xrun` gives the buffers that the output lost since the last `xrun`: an underrun of ALSA, WASAPI, or AAudio, a buffer that CoreAudio could not fill, or an overload of the device on macOS. The sound had a gap there. OUTPUT is `speaker`, `headphones`, `bluetooth`, `airplay`, `hdmi`, `usb`, or `other`; REASON of a route is `new`, `old` (an output went away), `category`, `override`, or `other`. REASON of an interruption, from iOS 17, is `route` (iOS interrupted the audio for a lost output), `suspended` (the app went to the background), or `mic` (the built-in microphone is muted); a call, an alarm, and an older iOS give no `reason`. An interruption and the reason `old` pause the output; the voices and patterns wait. `-interruption` is `pause` (the default) or `resume`: with `resume`, the end of an interruption starts the output again when the system allows it. `configure -device default` starts a paused output again, or gives `ZTCL AUDIO INTERRUPTED` when the system does not let it play. `-nowplaying` is a dict with the keys `title`, `artist`, `album`, and `duration` (seconds) for the lock screen; a host with no lock screen keeps the option. `-category` is the category of the audio session of iOS for the output: `playback` (the default) plays in Silent mode and with the screen locked, `ambient` follows Silent mode and mixes with the sound of other apps, `playandrecord` keeps the microphone on, and `alarm` plays as `playback`. While `listen` has an input open, the session is `playandrecord` with the output on the speaker. The category is set when the output starts, and at each change. On Android, `alarm` gives the output the usage of an alarm, so it has the volume of alarms and not that of music, and the other categories have the usage of media; it applies when the output opens, so set it before `-device default` or in the same `configure`. Other systems keep the option.

            The options of a sound: `-gain`, and the read-only `-frames` and `-length` (ms). The options of a voice: `-gain`, `-pan`, and the read-only `-sound`.

            The options of a pattern are those of `ztcl::audio pattern`, and `-tracks` for its TRACKS. A change applies at the next bar. `-tracks` applies at the next step, with no hit played twice, and its cycle must have the same count of steps. `-countin` is read-only after the start. `cget` gives the value that a script set last, and `-tempo` gives the tempo that plays now.
        }
        returns {The options, a value, or an empty string.}
        see {{ztcl::audio cget}}
        example {ztcl::audio configure -device offline -rate 44100; ztcl::audio configure} {-audible unknown -category playback -command {} -device offline -interruption pause -latency 0 -lead 0 -nowplaying {} -rate 44100 -schedule 256 -voices 64}
        error {ztcl::audio configure -device {}} {bad device "": must be default, none, or offline} NONE
        error {ztcl::audio configure -voices 65} {bad voice count "65": must be 1 to 64} {ZTCL AUDIO VALUE}
        error {ztcl::audio configure -fast 1} {bad option "-fast": must be -audible, -category, -command, -device, -interruption, -latency, -lead, -nowplaying, -rate, -schedule, or -voices} NONE
        error {ztcl::audio configure -schedule 0} {bad schedule "0": must be 1 to 16384} {ZTCL AUDIO VALUE}
        error {ztcl::audio configure -category loud} {bad category "loud": must be alarm, ambient, playandrecord, or playback} NONE
        error {ztcl::audio configure -interruption later} {bad interruption "later": must be pause or resume} NONE
        error {ztcl::audio configure -nowplaying {cover x}} {bad key "cover": must be album, artist, duration, or title} NONE
        error {ztcl::audio configure voice7 -gain 1} {voice "voice7" doesn't exist} {TCL LOOKUP AUDIO voice7}
        error {ztcl::audio configure pattern7 -tempo 90} {pattern "pattern7" doesn't exist} {TCL LOOKUP AUDIO pattern7}
    }

    subcommand cget {
        synopsis {ztcl::audio cget OPTION}
        synopsis {ztcl::audio cget ID OPTION}
        summary {Gives an option of the audio engine or of an id.}
        description {Gives the value of OPTION of the engine, or of the sound, voice, or pattern ID, as `configure` with one option does. The engine also has `-lead`, which `configure` cannot set: the render lead in ms, the time from a frame in `render` to the ear. The device `offline` gives 0. A live output gives the lead of the last event `route`, else the latency that the host gave when it opened. `position -heard` subtracts it. The engine also has `-audible`, which `configure` cannot set: whether the system lets the sound of the output be heard now. It is `0` when the volume for the `-category` is at zero or the system holds the sound back, such as with Do Not Disturb, `1` when the sound plays, and `unknown` when the host cannot tell. A host gives the answer with the hook `audio_audible`, and a program with no such hook, as `ztcl` on a desktop, gives `unknown`. An app that sounds an alarm can read it to say on the screen that the alarm is silent.}
        returns {The value.}
        see {{ztcl::audio configure}}
        example {ztcl::audio cget -device} {none}
        example {ztcl::audio configure -device offline; ztcl::audio cget -lead} {0}
        example {ztcl::audio cget -audible} {unknown} -note {The `ztcl` program on a desktop cannot tell.}
        example {ztcl::audio configure -device offline; set s [ztcl::audio load -wave sine -length 10]; ztcl::audio cget $s -frames} {480}
        example {set m [ztcl::audio pattern [list $s {X x x}] -meter 3/4]; ztcl::audio configure $m -gap {4 2}; list [ztcl::audio cget $m -meter] [ztcl::audio cget $m -gap]} {3/4 {4 2}}
        error {ztcl::audio cget sound4 -gain} {sound "sound4" doesn't exist} {TCL LOOKUP AUDIO sound4}
    }

    subcommand load {
        synopsis {ztcl::audio load FILE ?-gain G?}
        synopsis {ztcl::audio load -data BYTES ?-gain G?}
        synopsis {ztcl::audio load -wave sine|square|saw|noise ?OPTION VALUE ...?}
        synopsis {ztcl::audio load -layers {TOP {FILE ...} ...} ?-gain G?}
        summary {Makes a sound of the audio engine.}
        description {
            Decodes a WAV file one time and resamples it to the rate of the engine, or makes a wave, and gives the id of the sound, such as `sound1`. The sound is stereo f32 in the memory of the interpreter, so it counts in its memory limit. WAV files have PCM of 8, 16, 24, or 32 bits, or 32-bit float, with 1 or 2 channels. With the device `default`, a file of another format goes to the decoder of the host: on macOS and iOS, MP3, AAC, CAF, and the other formats of Audio File Services. The device `offline` decodes only WAV, so a render gives the same bytes on each host. FILE follows the root folder and needs the capability `channels`, as `play FILE`.

            The options of `-wave`: `-freq` (Hz, 1000 by default), `-length` (ms, 100), and an envelope: `-attack` (ms, 1), `-decay` (ms, 0), `-sustain` (0 to 1, 1), and `-release` (ms, 5). `-gain` (0 to 1) scales the sound. A sound is at most 20 minutes long.

            `-layers` makes one sound from velocity layers, as a drum has: each layer is several recordings of one hit. Each TOP is the highest gain of its layer, from low to high, and at most 1. A hit plays the first layer whose TOP is at or above the gain of the hit (the gain of the step of a pattern, or the `-gain` of `play`), and the last layer above each TOP. The recordings of a layer play in turn (round-robin), so a fast roll does not repeat one recording. The `-gain` of a track scales the sound and does not pick the layer. `cget -frames` gives the frames of the longest recording.
        }
        returns {The id of the sound.}
        see {{ztcl::audio play} {ztcl::audio unload}}
        example {ztcl::audio configure -device offline; ztcl::audio load -wave square -freq 1500 -length 30 -decay 25 -sustain 0} {sound1}
        error {ztcl::audio configure -device none; ztcl::audio load -wave sine} {no audio device: use ztcl::audio configure -device} {ZTCL AUDIO DEVICE}
        error {ztcl::audio configure -device offline; ztcl::audio load -layers {0.5 a.wav 0.5 b.wav}} {bad layers: each top gain must be above the one before it and above 0} NONE
        option -gain {
            type {number}
            summary {Scales the sound, from 0 to 1.}
        }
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
        synopsis {ztcl::audio position ?-heard? ?PATTERN?}
        summary {Gives the clock of the audio engine, or the position of a pattern.}
        description {
            With no PATTERN, gives a dict: `frame`, the count of frames that the engine played since its start; `ms`, the same time in milliseconds; and `time`, the time of that frame on the clock of the host in nanoseconds (for the device `offline`, the time of the frames).

            With PATTERN, gives a dict of its last step before the clock: `bar` (0 or less in a count-in), `beat`, `step` (the step in the bar, from 1), and `muted` (1 in a muted bar of `-gap`). Before its start, a pattern gives its first step.

            `-heard` gives the position that the ear hears now: the clock less the render lead of `cget -lead`. The device `offline` has no lead, so `-heard` gives the same position.
        }
        returns {A dict with the keys `frame`, `ms`, and `time`, or `bar`, `beat`, `step`, and `muted`.}
        see {{ztcl::audio render} {ztcl::audio pattern}}
        example {ztcl::audio configure -device offline; ztcl::audio render 10; ztcl::audio position} {frame 480 ms 10 time 10000000}
        example {set s [ztcl::audio load -wave sine -length 10]; set m [ztcl::audio pattern [list $s {X x x x}]]; ztcl::audio render 1100; ztcl::audio position -heard $m} {bar 1 beat 3 step 3 muted 0}
        error {ztcl::audio position -heard a b} {wrong # args: should be "ztcl::audio position ?-heard? ?pattern?"} {TCL WRONGARGS}
        error {ztcl::audio position pattern9} {pattern "pattern9" doesn't exist} {TCL LOOKUP AUDIO pattern9}
        option -heard {
            type {flag}
            summary {Gives the position that the ear hears now.}
        }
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
        option -format {
            type {s16 or f32}
            summary {Sets the format of the samples to 16-bit integers or 32-bit floats.}
        }
    }

    subcommand info {
        synopsis {ztcl::audio info ?ID?}
        synopsis {ztcl::audio info engine}
        summary {Gives the ids of the audio engine, or the facts of one.}
        description {With no ID, gives the ids of the sounds, of the voices that play, and of the patterns, as `after info`. With ID, gives a dict: `type` (`sound`, `voice`, or `pattern`) and the options of the id without their dash. `info engine` gives a dict: `playing`, the voices that sounded in the last buffer; `queued`, the notes that wait for their start; `voices`, the value of `-voices`; and `schedule`, the value of `-schedule`.}
        returns {A list of ids, or a dict.}
        see {{ztcl::audio configure}}
        example {ztcl::audio configure -device offline; set s [ztcl::audio load -wave sine -length 10]; ztcl::audio info $s} {type sound frames 480 gain 1 length 10}
        example {set m [ztcl::audio pattern [list $s {X x}] -meter 2/4]; ztcl::audio info $m} {type pattern accent 0.6 command {} countin 0 gap {} loop 0 meter 2/4 subdivision 1 swing 0 tempo 120 tracks {sound1 {X x}}}
        example {ztcl::audio play $s -in 1000; ztcl::audio info engine} {playing 0 queued 1 voices 64 schedule 256}
        error {ztcl::audio info voice5} {voice "voice5" doesn't exist} {TCL LOOKUP AUDIO voice5}
    }
}
