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
    names {ztcl::speech::load ztcl::speech::families}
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
            PATH is a folder with `config.json`, `tokenizer.json`, and `model.safetensors`, or the path of a `.safetensors` file in such a folder. The weights stay in a read-only map of the file where the platform has one. Each file is checked before use: a header, an offset, or a shape that does not match gives an error. `-weights int8` turns the big weight matrices into int8 in memory, with one scale for each output channel. The matmul is faster, and the text changes little. `-weights file`, the default, uses the weights of the file as they are.

            The result is the name of a new command MODEL:

            - `MODEL transcribe FILE ?OPTION VALUE ...?` gives the text of the WAV file FILE (PCM of 8 to 32 bits or float, mono or stereo, any rate).
            - `MODEL transcribe -samples DATA ?OPTION VALUE ...?` gives the text of the mono samples DATA: a tensor of f32 or f64 of rank 1, or a list of numbers from -1 to 1.
            - `-rate HZ` is the rate of DATA (16000 by default). `-language LANG` is a language of `MODEL info`, or `auto` (the default) to detect it. `-mode verbatim` (the default) keeps the words as spoken, and `-mode clean` removes fillers (Cohere Transcribe 2 only). A Whisper model works on chunks of at most 30 seconds. `-threads N` sets the threads (the default is the thread count of `ztcl::tensor`). `-segments 1` gives a list of dicts with the keys `start`, `end`, and `text`, one for each chunk of at most 35 seconds. `-words 1` gives a list of dicts with the keys `word`, `start`, and `end` (Cohere Transcribe 2 with its alignment tokenizer; with `-segments 1`, each segment gets a key `words`).
            - `MODEL info` gives a dict with the keys `family`, `path`, `parameters`, `languages`, `rate`, `mapped`, `words` (1 when the model can time words), and `weights` (`file`, or `int8` after `load -weights int8`).
            - `MODEL stream ?OPTION VALUE ...?` gives a stream command STREAM for live text of a microphone or other source of samples. The options are `-rate`, `-language`, `-mode`, and `-threads` as for `transcribe`, `-step MS` (600 by default) for the new audio between two passes, `-silence MS` (400 by default) for the silence that ends an utterance, and `-partial SCRIPT` and `-final SCRIPT` for the results. A worker thread decodes the audio.
            - `STREAM feed DATA` adds mono samples at the rate of `-rate`, as a tensor or a list. It does not wait for the worker.
            - The event loop runs `-partial` and `-final` with a dict appended: the keys `text`, `start`, and `end` (seconds of the stream). A partial text is the end of the utterance that can still change. A final text does not change: the words that two passes in a row agree on, and the rest of the utterance after an endpoint.
            - `STREAM flush` ends the utterance at the end of the samples, waits for the worker, and runs the scripts of the results at once, with no event loop.
            - `STREAM info` gives a dict with the keys `seconds` (of audio fed), `passes`, and `pass` (the time of the last pass in milliseconds). `STREAM close` stops the worker. Close the streams of a model before the end of the program; a model stays in memory until its last stream closes.
            - `MODEL close` frees the model. `rename MODEL {}` does the same.
        }
        returns {The name of the model command.}
        capability file
        example {catch {ztcl::speech load} msg; set msg} {wrong # args: should be "ztcl::speech load path ?-weights file|int8?"} -note {A real load needs a model folder; the page of ztcl::speech has a full example.}
        error {ztcl::speech load} {wrong # args: should be "ztcl::speech load path ?-weights file|int8?"} {TCL WRONGARGS}
    }
}
