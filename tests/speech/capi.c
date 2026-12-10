/* A test of the C ABI of ztcl::speech: loads the model folder of argv[1]
 * and prints the text of its sample.wav. Build libztcl-speech first
 * (`zig build libspeech`).
 * Copyright (c) 2026 Jeremy Collins
 * SPDX-License-Identifier: BSD-2-Clause */
#include <stdio.h>
#include <stdlib.h>
#include "ztcl/speech.h"

int main(int argc, char **argv) {
    if (argc != 2) { fprintf(stderr, "usage: capi MODEL-FOLDER\n"); return 2; }
    ztcl_speech *m = NULL;
    int rc = ztcl_speech_load_dir(argv[1], &m);
    if (rc) { fprintf(stderr, "load: %s\n", ztcl_speech_status_text(rc)); return 1; }
    printf("%s %llu\n", ztcl_speech_family(m), (unsigned long long)ztcl_speech_parameters(m));
    char path[4096];
    snprintf(path, sizeof path, "%s/sample.wav", argv[1]);
    FILE *f = fopen(path, "rb");
    if (!f) { perror(path); return 1; }
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    char *wav = malloc(n);
    if (fread(wav, 1, n, f) != (size_t)n) return 1;
    fclose(f);
    ztcl_speech_options o = { .language = "en", .threads = 8 };
    char *text; size_t len;
    rc = ztcl_speech_transcribe_wav(m, wav, n, &o, &text, &len);
    if (rc) { fprintf(stderr, "transcribe: %s\n", ztcl_speech_status_text(rc)); return 1; }
    printf("%.*s\n", (int)len, text);
    ztcl_speech_free_text(text, len);
    o.language = "xx";
    rc = ztcl_speech_transcribe_wav(m, wav, n, &o, &text, &len);
    printf("bad language: %s\n", ztcl_speech_status_text(rc));
    free(wav);
    ztcl_speech_close(m);
    return 0;
}
