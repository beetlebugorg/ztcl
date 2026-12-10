/* Copyright (c) 2026 Jeremy Collins
 * SPDX-License-Identifier: BSD-2-Clause
 *
 * The C ABI of the speech-to-text core of ztcl (src/speech/capi.zig).
 * Build the library with `zig build libspeech`: it gives
 * libztcl-speech.so (or .dylib, .dll) in zig-out/lib.
 *
 * Each call gives a status: ZTCL_SPEECH_OK (0) or an error code, and
 * ztcl_speech_status_text gives its text. A text or a segment list comes
 * from the library: free it with the matching free call. */
#ifndef ZTCL_SPEECH_H
#define ZTCL_SPEECH_H
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ztcl_speech ztcl_speech;

enum {
    ZTCL_SPEECH_OK = 0,
    ZTCL_SPEECH_BAD_ARGUMENT = 1,
    ZTCL_SPEECH_OUT_OF_MEMORY = 2,
    ZTCL_SPEECH_UNKNOWN_FAMILY = 3,
    ZTCL_SPEECH_BAD_CONFIG = 4,
    ZTCL_SPEECH_BAD_TOKENIZER = 5,
    ZTCL_SPEECH_BAD_WEIGHTS = 6,
    ZTCL_SPEECH_BAD_AUDIO = 7,
    ZTCL_SPEECH_UNKNOWN_LANGUAGE = 8,
    ZTCL_SPEECH_TOO_LONG = 9,
    ZTCL_SPEECH_IO = 10,
    ZTCL_SPEECH_UNSUPPORTED = 11
};

typedef struct ztcl_speech_options {
    const char *language; /* "en", ...; NULL detects the language */
    const char *mode;     /* "verbatim" (NULL) or "clean" */
    uint32_t threads;     /* 0 or 1: one thread */
} ztcl_speech_options;

typedef struct ztcl_speech_segment {
    double start; /* seconds */
    double end;
    char *text;   /* UTF-8, not terminated */
    size_t len;
} ztcl_speech_segment;

/* The bytes of config.json, tokenizer.json, and model.safetensors. The
 * weights must stay alive until ztcl_speech_close. */
int ztcl_speech_load(const void *config, size_t config_len,
                     const void *tokenizer, size_t tokenizer_len,
                     const void *weights, size_t weights_len,
                     ztcl_speech **out);
/* A model folder; the weights are mapped read-only (Linux and macOS). */
int ztcl_speech_load_dir(const char *path, ztcl_speech **out);
void ztcl_speech_close(ztcl_speech *m);

/* Mono samples from -1 to 1 at rate Hz (0 means 16000). */
int ztcl_speech_transcribe(ztcl_speech *m, const float *samples, size_t n,
                           uint32_t rate, const ztcl_speech_options *opts,
                           char **text, size_t *len);
/* The bytes of a WAV file (PCM of 8 to 32 bits or float). */
int ztcl_speech_transcribe_wav(ztcl_speech *m, const void *wav, size_t len,
                               const ztcl_speech_options *opts,
                               char **text, size_t *text_len);
/* One segment for each chunk of at most 35 seconds. */
int ztcl_speech_segments(ztcl_speech *m, const float *samples, size_t n,
                         uint32_t rate, const ztcl_speech_options *opts,
                         ztcl_speech_segment **out, size_t *count);
/* The timed words: one segment for each word, with its start and end.
 * It needs a model with a word head and an alignment tokenizer
 * (ztcl_speech_can_time_words); else ZTCL_SPEECH_UNSUPPORTED. */
int ztcl_speech_words(ztcl_speech *m, const float *samples, size_t n,
                      uint32_t rate, const ztcl_speech_options *opts,
                      ztcl_speech_segment **out, size_t *count);
int ztcl_speech_can_time_words(ztcl_speech *m);
/* The bytes of alignment_tokenizer/tokenizer.json, for a model of
 * ztcl_speech_load; ztcl_speech_load_dir reads it from the folder. */
int ztcl_speech_set_aligner(ztcl_speech *m, const void *text, size_t len);
void ztcl_speech_free_text(char *text, size_t len);
void ztcl_speech_free_segments(ztcl_speech_segment *segs, size_t count);

/* Live text: a stream of samples, as from a microphone. A worker thread
 * decodes the audio; feed does not wait for it. A partial text can
 * change; a final text does not. Close each stream of a model before
 * ztcl_speech_close of the model. */
typedef struct ztcl_speech_stream ztcl_speech_stream;
typedef struct {
    uint32_t rate;       /* of the samples of feed; 0 means 16000 */
    uint32_t step_ms;    /* between two passes; 0 means 600 */
    uint32_t silence_ms; /* that ends an utterance; 0 means 400 */
} ztcl_speech_stream_config;
typedef struct {
    int final;           /* 1 for a final text, 0 for a partial text */
    double start, end;   /* seconds of the stream */
    char *text;          /* free with ztcl_speech_free_text */
    size_t len;
} ztcl_speech_stream_result;
int ztcl_speech_stream_open(ztcl_speech *m, const ztcl_speech_stream_config *cfg,
                            const ztcl_speech_options *opts,
                            ztcl_speech_stream **out);
int ztcl_speech_stream_feed(ztcl_speech_stream *s, const float *samples, size_t n);
/* Ends the utterance at the end of the samples, and waits for its text. */
int ztcl_speech_stream_flush(ztcl_speech_stream *s);
/* *got is 1 with a result, else 0 after a wait of at most timeout_ms. */
int ztcl_speech_stream_next(ztcl_speech_stream *s, uint32_t timeout_ms,
                            ztcl_speech_stream_result *out, int *got);
void ztcl_speech_stream_close(ztcl_speech_stream *s);

const char *ztcl_speech_family(ztcl_speech *m);
uint64_t ztcl_speech_parameters(ztcl_speech *m);
const char *ztcl_speech_status_text(int status);

#ifdef __cplusplus
}
#endif
#endif
