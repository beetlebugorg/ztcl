# The command reference: ztcl::speech. The format is in
# docs/dev/reference-format.md.

command ztcl::speech {
    area ztcl
    since 1.0.0-beta.15
    setup {package require ztcl::speech}
    synopsis {ztcl::speech SUBCOMMAND ?ARG ...?}
    summary {Loads a speech model and gives the text of an audio file or of samples.}
    description {
        Loads the weights of a speech-to-text model from its files and runs the model on the CPU with native code. The family of the model comes from the file `config.json`. The families are Cohere Transcribe 2 (`cohere_asr_v2`) and OpenAI Whisper (`whisper`).

        A model is a command, such as `speech1`, with the methods `transcribe`, `stream`, `info`, and `close`. `MODEL transcribe FILE` gives the text of a WAV file, and `MODEL transcribe -samples DATA` gives the text of mono samples in a tensor or a list.

        Load the module with `package require ztcl::speech`. `load` and a FILE of `transcribe` need the capability `file`. `-samples` needs no capability. Each subcommand is also the command `ztcl::speech::NAME`.
    }
    returns {The result of the subcommand.}
    cost {Each stage charges the compute limit by its count of multiply-adds, at the cost of a multiply-add of `ztcl::tensor matmul`.}
    noerrors {The command is an ensemble. Each error belongs to a subcommand.}
    page modules/speech/
    names {ztcl::speech::load ztcl::speech::families ztcl::speech::models ztcl::speech::fetch ztcl::speech::import ztcl::speech::cache ztcl::speech::transcribe ztcl::speech::listen}
    example {ztcl::speech families} {cohere_asr_v2 whisper}

    subcommand families {
        synopsis {ztcl::speech families}
        summary {Gives the names of the model families that the build can run.}
        description {Gives the values of `model_type` of `config.json` that `load` accepts.}
        returns {A list of family names.}
        example {ztcl::speech families} {cohere_asr_v2 whisper}
        error {ztcl::speech families x} {wrong # args: should be "ztcl::speech families"} {TCL WRONGARGS}
    }

    subcommand load {
        synopsis {ztcl::speech load PATH ?-weights file|int8?}
        summary {Loads a speech model from a folder and gives a model command.}
        description {
            PATH is a folder with `config.json`, `tokenizer.json`, and `model.safetensors`, or the path of a `.safetensors` file in such a folder. PATH can also be the name of a model of `ztcl::speech models`, such as `whisper-base`, when no file of that name is in the current folder. A model of the catalog that is not in the cache gets a `fetch` first, which needs the capability `socket`. The weights stay in a read-only map of the file where the platform has one. Each file is checked before use: a header, an offset, or a shape that does not match gives an error. `-weights int8` turns the big weight matrices into int8 in memory, with one scale for each output channel. The matmul is faster, and the text changes little. `-weights file`, the default, uses the weights of the file as they are.

            The result is the name of a new command MODEL:

            - `MODEL transcribe FILE ?OPTION VALUE ...?` gives the text of the WAV file FILE (PCM of 8 to 32 bits or float, mono or stereo, any rate).
            - `MODEL transcribe -samples DATA ?OPTION VALUE ...?` gives the text of the mono samples DATA: a tensor of f32 or f64 of rank 1, or a list of numbers from -1 to 1.
            - `-rate HZ` is the rate of DATA (16000 by default). `-language LANG` is a language of `MODEL info`, or `auto` (the default) to detect it. `-mode verbatim` (the default) keeps the words as spoken, and `-mode clean` removes fillers (Cohere Transcribe 2 only). A Whisper model works on chunks of at most 30 seconds. `-threads N` sets the threads (the default is the thread count of `ztcl::tensor`). `-segments 1` gives a list of dicts with the keys `start`, `end`, and `text`, one for each chunk of at most 35 seconds. `-words 1` gives a list of dicts with the keys `word`, `start`, and `end` (Cohere Transcribe 2 with its alignment tokenizer; with `-segments 1`, each segment gets a key `words`).
            - `MODEL info` gives a dict with the keys `family`, `path`, `parameters`, `languages`, `rate`, `mapped`, `words` (1 when the model can time words), and `weights` (`file`, or `int8` after `load -weights int8`).
            - `MODEL stream ?OPTION VALUE ...?` gives a stream command STREAM for live text of a microphone or other source of samples. The options are `-rate`, `-language`, `-mode`, and `-threads` as for `transcribe`, `-step MS` (600 by default) for the new audio between two passes, `-silence MS` (300 by default) for the silence that ends an utterance, `-partial SCRIPT` and `-final SCRIPT` for the results, and `-end SCRIPT` for the whole text of each utterance at its end. A worker thread decodes the audio.
            - `STREAM feed DATA` adds mono samples at the rate of `-rate`, as a tensor or a list. It does not wait for the worker.
            - The event loop runs `-partial` and `-final` with a dict appended: the keys `text`, `start`, and `end` (seconds of the stream). A partial text is the end of the utterance that can still change. A final text does not change: the words that two passes in a row agree on, and the rest of the utterance after an endpoint. With `-end`, no text is final before the end of its utterance: the words of each pass are partial, and `-end` runs once for each utterance after its silence, with its whole text.
            - `STREAM flush` ends the utterance at the end of the samples, waits for the worker, and runs the scripts of the results at once, with no event loop.
            - `STREAM info` gives a dict with the keys `seconds` (of audio fed), `passes`, and `pass` (the time of the last pass in milliseconds). `STREAM close` stops the worker. Close the streams of a model before the end of the program; a model stays in memory until its last stream closes.
            - `MODEL close` frees the model. `rename MODEL {}` does the same.
        }
        returns {The name of the model command.}
        capability file
        example {catch {ztcl::speech load} msg; set msg} {wrong # args: should be "ztcl::speech load path ?-weights file|int8?"} -note {A real load needs a model folder; the page of ztcl::speech has a full example.}
        error {ztcl::speech load} {wrong # args: should be "ztcl::speech load path ?-weights file|int8?"} {TCL WRONGARGS}
        option -weights {
            type {file or int8}
            summary {Sets the form of the weights: as in the file, or as int8 in memory.}
        }
    }

    subcommand models {
        synopsis {ztcl::speech models}
        summary {Gives the models of the catalog and of the cache, with their size, license, and state.}
        description {
            Gives a list of dicts, one for each model of the catalog of the build and one for each other folder of `import` in the cache. The keys are `name`, `family`, `parameters`, `bytes` (the size of the files), `license`, `source` (the page of the model, or the folder of an import), `cached` (1 when each file is in the cache with its size), and `default` (1 for the default model of the platform).

            The catalog pins each model to one commit of its repository on Hugging Face, with the size and the SHA-256 of each file. The default model is `cohere-transcribe-2.0-nano`, and `whisper-base` on Android and iOS.
        }
        returns {A list of dicts.}
        capability file
        flags {--allow file}
        example {ztcl::speech cache [file join [pwd] no-cache]; lmap m [ztcl::speech models] {dict get $m name}} {cohere-transcribe-2.0-nano whisper-tiny whisper-base whisper-small}
        error {ztcl::speech models x} {wrong # args: should be "ztcl::speech models"} {TCL WRONGARGS}
    }

    subcommand fetch {
        synopsis {ztcl::speech fetch ?NAME? ?-progress COMMAND?}
        summary {Downloads the files of a model of the catalog into the cache and gives its folder.}
        description {
            NAME is a name of `ztcl::speech models`, and the default model of the platform when it is missing. Each file that is not in the cache with its size goes first to a file with the extension `.part`. A download that stops goes on from the end of that file at the next `fetch`. The size and the SHA-256 of each file must match the catalog, or the file is deleted and `fetch` gives an error with the errorcode `ZTCL SPEECH DIGEST`. A file of the cache is always whole.

            The client is HTTP/1.1 over `ztcl::tls socket`, with the redirects of the CDN of Hugging Face. It needs the capabilities `file` and `socket`, and a network policy that allows `huggingface.co` and `*.hf.co`, such as `--net allow=huggingface.co:443,*.hf.co:443`. With no network, the error has the errorcode `ZTCL SPEECH OFFLINE`; get the files on another machine and use `ztcl::speech import`.

            `-progress COMMAND` runs COMMAND with a dict appended after each block of 1 MB: `model`, `file`, `done` (bytes), and `total` (bytes).
        }
        returns {The folder of the model in the cache.}
        capability socket
        example {catch {ztcl::speech fetch no-such-model} msg; set msg} {ztcl::speech fetch: no model "no-such-model" in the catalog: must be cohere-transcribe-2.0-nano, whisper-tiny, whisper-base, whisper-small}
        error {ztcl::speech fetch a b} {wrong # args: should be "ztcl::speech fetch ?name? ?-progress command?"} {TCL WRONGARGS}
        option -progress {
            type {script}
            summary {Sets the command that gets the progress after each block of 1 MB.}
        }
    }

    subcommand import {
        synopsis {ztcl::speech import PATH ?-name NAME?}
        summary {Copies a model folder into the cache, for a machine with no network.}
        description {
            PATH is a folder with `config.json`, `tokenizer.json`, and `model.safetensors`, and the folder `alignment_tokenizer` when it has one. NAME is the name in the cache, and the last part of PATH by default. When NAME is a name of the catalog, the size and the SHA-256 of each file must match the catalog. Then `ztcl::speech load NAME` loads the copy.
        }
        returns {The folder of the model in the cache.}
        capability file
        example {catch {ztcl::speech import} msg; set msg} {wrong # args: should be "ztcl::speech import path ?-name name?"}
        error {ztcl::speech import} {wrong # args: should be "ztcl::speech import path ?-name name?"} {TCL WRONGARGS}
        option -name {
            type {string}
            summary {Sets the name of the model in the cache.}
        }
    }

    subcommand cache {
        synopsis {ztcl::speech cache ?DIR?}
        summary {Gives or sets the cache folder of the models.}
        description {
            The cache folder is `speech` in the data folder of `ztcl::appdata ztcl` by default, such as `~/.local/share/ztcl/speech` on Linux. `cache DIR` sets the folder for the interpreter. A model of the cache is the folder `DIR/NAME`.
        }
        returns {The cache folder.}
        example {ztcl::speech cache /models} {/models}
        error {ztcl::speech cache a b} {wrong # args: should be "ztcl::speech cache ?dir?"} {TCL WRONGARGS}
    }

    subcommand transcribe {
        synopsis {ztcl::speech transcribe FILE ?-model NAME? ?OPTION VALUE ...?}
        synopsis {ztcl::speech transcribe -samples DATA ?-model NAME? ?OPTION VALUE ...?}
        summary {Gives the text of a WAV file or of samples with a model of the cache, in one call.}
        description {
            Loads the model NAME once, and the default model of the platform with no `-model` (`ztcl::speech models` marks it). A model of the catalog that is not in the cache gets a `fetch` first, which needs the capability `socket`. The next calls use the same model. A Cohere Transcribe 2 model loads with `-weights int8`.

            Each other option goes to `MODEL transcribe` of `load`: `-language` (`auto` by default), `-mode`, `-threads`, `-segments`, `-words`, and `-rate` with `-samples`.
        }
        returns {The text, or the list of `-segments` or `-words`.}
        capability file
        example {catch {ztcl::speech transcribe} msg; set msg} {wrong # args: should be "ztcl::speech transcribe file|-samples data ?-model name? ?option value ...?"} -note {A real call needs a model in the cache; the page of ztcl::speech has a full example.}
        error {ztcl::speech transcribe} {wrong # args: should be "ztcl::speech transcribe file|-samples data ?-model name? ?option value ...?"} {TCL WRONGARGS}
        option -model {
            type {string}
            summary {Sets the model that transcribes.}
        }
    }

    subcommand listen {
        synopsis {ztcl::speech listen ?-model NAME? ?-command COMMAND? ?-partial COMMAND? ?-final COMMAND? ?-language LANG? ?-device NAME? ?-silence MS?}
        summary {Gives the live text of the microphone, in one call.}
        description {
            Opens the microphone with `ztcl::audio listen` at 16 kHz and a stream of the model NAME (the default model with no `-model`), as `transcribe` loads it. The result is a command LISTENER.

            - `-command COMMAND` runs COMMAND with the text of each final result appended.
            - `-partial COMMAND` and `-final COMMAND` run COMMAND with the dict of each result of `MODEL stream` appended: `text`, `start`, and `end`.
            - `-language` is `auto` by default. `-device` is an input of `ztcl::audio inputs`. `-silence` is the silence that ends an utterance, as for `MODEL stream`.
            - `LISTENER stop` stops the microphone, runs the commands of the last text at once, and closes the stream. `LISTENER info` gives the dict of `STREAM info`.

            The commands run from the event loop, so the script needs `vwait` or an event loop of its own. The microphone needs the capabilities `audio` and `mic`, and a sound input of the platform (the page of `ztcl::audio` lists them).
        }
        returns {The name of the listener command.}
        capability mic
        example {catch {ztcl::speech listen -color red} msg; set msg} {bad option "-color": must be -model, -command, -partial, -final, -language, -device, -silence}
        error {ztcl::speech listen -model} {wrong # args: should be "ztcl::speech listen ?-model name? ?-command command? ?-partial command? ?-final command? ?-language lang? ?-device name? ?-silence ms?"} {TCL WRONGARGS}
        option -model {
            type {string}
            summary {Sets the model of the stream.}
        }
        option -command {
            type {script}
            summary {Sets the command that gets the text of each final result.}
        }
        option -partial {
            type {script}
            summary {Sets the command that gets each partial result.}
        }
        option -final {
            type {script}
            summary {Sets the command that gets each final result.}
        }
        option -language {
            type {string}
            summary {Sets the language, or `auto`.}
        }
        option -device {
            type {string}
            summary {Sets the input of `ztcl::audio inputs` to open.}
        }
        option -silence {
            type {integer}
            summary {Sets the silence in milliseconds that ends an utterance.}
        }
    }
}
