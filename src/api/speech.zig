//! The model of the C API of `ztcl::speech` (`bindings/c/ztcl/speech.h`,
//! `src/speech/capi.zig`): the status codes, the structs, and one entry
//! for each function, with its parameters, its result, its out
//! parameters, and its doc text. The model knows no language.
//! `src/speech/capi.zig` makes each export from a typed core function
//! with the adapter `cApi`, and checks at compile time that the export
//! has the C types of its entry. bindgen (ztcl#1924) reads the same model.
//!
//! The types:
//!
//! - `model` and `stream` are handles. A null handle gives the status
//!   `bad_argument`, or the zero of the result of a function with no
//!   status.
//! - `bytes` is a pointer and a length. A null pointer is no bytes.
//! - `samples` is a pointer to floats and a count. A null pointer with a
//!   count above 0 gives `bad_argument`.
//! - `path` is a C string. A null path gives `bad_argument`.
//! - `options` and `stream_config` are pointers to a struct of the model.
//!   A null pointer takes the default of each field.
//! - `text` and `segments` as a parameter are a list of the library
//!   with its length, which the function frees. A null list is nothing.
//!
//! The out parameters come after the parameters, and a null out
//! parameter gives `bad_argument`:
//!
//! - `model` and `stream`: a pointer to the new handle, null on an error.
//! - `text`: a pointer to the text and a pointer to its length. Free the
//!   text with `free_text`.
//! - `segments`: a pointer to the list and a pointer to its count. Free
//!   the list with `free_segments`.
//! - `stream_result`: a pointer to the struct of the result, and a
//!   pointer to an int that is 1 with a result, else 0.
//!
//! Copyright (c) 2026 Jeremy Collins
//! SPDX-License-Identifier: BSD-2-Clause

pub const Type = enum { void, model, stream, bytes, samples, path, u32, int, options, stream_config, text, segments, status, bool, u64, cstr };

pub const Out = enum { none, model, stream, text, segments, stream_result };

pub const Param = struct { name: []const u8, type: Type };

pub const Fn = struct {
    name: []const u8,
    doc: []const u8,
    params: []const Param = &.{},
    out: Out = .none,
    ret: Type = .status,
};

/// A status code: 0 is `ok`.
pub const Status = struct { code: u8, name: []const u8, text: []const u8 };

pub const FieldType = enum { cstr, u32, f64, int, owned_text, len };

pub const Field = struct { name: []const u8, type: FieldType, doc: []const u8 };

pub const Struct = struct { name: []const u8, doc: []const u8, fields: []const Field };

pub const name = "ztcl_speech";

pub const doc =
    \\The C ABI of the speech-to-text core of ztcl. Each call gives a
    \\status: ok (0) or an error code, and {status_text} gives its text. A
    \\text or a segment list comes from the library: free it with the
    \\matching free call.
;

pub const statuses = [_]Status{
    .{ .code = 0, .name = "ok", .text = "ok" },
    .{ .code = 1, .name = "bad_argument", .text = "a required argument is null" },
    .{ .code = 2, .name = "out_of_memory", .text = "out of memory" },
    .{ .code = 3, .name = "unknown_family", .text = "the model is of no known family" },
    .{ .code = 4, .name = "bad_config", .text = "config.json is not valid for its family" },
    .{ .code = 5, .name = "bad_tokenizer", .text = "tokenizer.json is not valid" },
    .{ .code = 6, .name = "bad_weights", .text = "the weights are not valid for the config" },
    .{ .code = 7, .name = "bad_audio", .text = "the audio is not a WAV file of PCM or float" },
    .{ .code = 8, .name = "unknown_language", .text = "unknown language" },
    .{ .code = 9, .name = "too_long", .text = "the audio or a file is too long" },
    .{ .code = 10, .name = "io", .text = "a file could not be read" },
    .{ .code = 11, .name = "unsupported", .text = "the call is not available on this platform" },
};

pub const structs = [_]Struct{
    .{ .name = "options", .doc = "The options of a transcription.", .fields = &.{
        .{ .name = "language", .type = .cstr, .doc = "A language code such as \"en\", or null to detect the language." },
        .{ .name = "mode", .type = .cstr, .doc = "\"verbatim\" (null) or \"clean\"." },
        .{ .name = "threads", .type = .u32, .doc = "0 or 1 for one thread." },
    } },
    .{ .name = "segment", .doc = "A segment of text and its times.", .fields = &.{
        .{ .name = "start", .type = .f64, .doc = "The start in seconds." },
        .{ .name = "end", .type = .f64, .doc = "The end in seconds." },
        .{ .name = "text", .type = .owned_text, .doc = "UTF-8, not terminated." },
        .{ .name = "len", .type = .len, .doc = "The length of the text." },
    } },
    .{ .name = "stream_config", .doc = "The settings of a stream.", .fields = &.{
        .{ .name = "rate", .type = .u32, .doc = "The rate of the samples of {stream_feed}; 0 means 16000." },
        .{ .name = "step_ms", .type = .u32, .doc = "The time between two passes; 0 means 600." },
        .{ .name = "silence_ms", .type = .u32, .doc = "The silence that ends an utterance; 0 means 400." },
    } },
    .{ .name = "stream_result", .doc = "A text of a stream.", .fields = &.{
        .{ .name = "final", .type = .int, .doc = "1 for a final text, 0 for a partial text." },
        .{ .name = "start", .type = .f64, .doc = "The start in seconds of the stream." },
        .{ .name = "end", .type = .f64, .doc = "The end in seconds of the stream." },
        .{ .name = "text", .type = .owned_text, .doc = "Free it with {free_text}." },
        .{ .name = "len", .type = .len, .doc = "The length of the text." },
    } },
};

const m: Param = .{ .name = "m", .type = .model };
const s: Param = .{ .name = "s", .type = .stream };
const samples: Param = .{ .name = "samples", .type = .samples };
const rate: Param = .{ .name = "rate", .type = .u32 };
const opts: Param = .{ .name = "opts", .type = .options };

pub const fns = [_]Fn{
    .{
        .name = "load",
        .params = &.{ .{ .name = "config", .type = .bytes }, .{ .name = "tokenizer", .type = .bytes }, .{ .name = "weights", .type = .bytes } },
        .out = .model,
        .doc = "Loads a model from the bytes of config.json, tokenizer.json, and model.safetensors. The weights must stay alive until {close}.",
    },
    .{
        .name = "load_dir",
        .params = &.{.{ .name = "path", .type = .path }},
        .out = .model,
        .doc = "Loads the model of a folder. The weights are mapped read-only (Linux and macOS). The C ABI has no folder jail: the caller picks the path.",
    },
    .{ .name = "set_aligner", .params = &.{ m, .{ .name = "text", .type = .bytes } }, .doc = "Sets the alignment tokenizer (the bytes of alignment_tokenizer/tokenizer.json) of a model of {load}. {load_dir} reads it from the folder." },
    .{ .name = "can_time_words", .params = &.{m}, .ret = .bool, .doc = "Tells whether the model can time words." },
    .{ .name = "words", .params = &.{ m, samples, rate, opts }, .out = .segments, .doc = "The timed words of the samples: one segment for each word. It needs a model that can time words ({can_time_words}), else the status unsupported." },
    .{ .name = "close", .params = &.{m}, .ret = .void, .doc = "Frees the model. Close each stream of the model first." },
    .{ .name = "transcribe", .params = &.{ m, samples, rate, opts }, .out = .text, .doc = "The text of mono samples from -1 to 1 at rate Hz (0 means 16000)." },
    .{ .name = "transcribe_wav", .params = &.{ m, .{ .name = "wav", .type = .bytes }, opts }, .out = .text, .doc = "The text of the bytes of a WAV file (PCM of 8 to 32 bits, or float)." },
    .{ .name = "segments", .params = &.{ m, samples, rate, opts }, .out = .segments, .doc = "The segments of the samples: one for each chunk of at most 35 seconds." },
    .{ .name = "free_text", .params = &.{.{ .name = "text", .type = .text }}, .ret = .void, .doc = "Frees a text of the library." },
    .{ .name = "free_segments", .params = &.{.{ .name = "segs", .type = .segments }}, .ret = .void, .doc = "Frees a segment list of the library." },
    .{
        .name = "stream_open",
        .params = &.{ m, .{ .name = "cfg", .type = .stream_config }, opts },
        .out = .stream,
        .doc = "Opens a stream of live text, as from a microphone. A worker thread decodes the audio. A partial text can change; a final text does not.",
    },
    .{ .name = "stream_feed", .params = &.{ s, samples }, .doc = "Adds mono samples. It does not wait for the worker." },
    .{ .name = "stream_flush", .params = &.{s}, .doc = "Ends the utterance at the end of the samples, and waits for its text." },
    .{ .name = "stream_next", .params = &.{ s, .{ .name = "timeout_ms", .type = .u32 } }, .out = .stream_result, .doc = "Gives the next result, after a wait of at most timeout_ms." },
    .{ .name = "stream_close", .params = &.{s}, .ret = .void, .doc = "Stops the worker and frees the stream." },
    .{ .name = "family", .params = &.{m}, .ret = .cstr, .doc = "The family of the model, as a static string." },
    .{ .name = "parameters", .params = &.{m}, .ret = .u64, .doc = "The count of the parameters of the model." },
    .{ .name = "status_text", .params = &.{.{ .name = "status", .type = .int }}, .ret = .cstr, .doc = "The text of a status code." },
};
