// The sound example of docs/modules/wasm-device.md in C, with the import
// family `audio` of ztcl::wasm::host. Build it with
// `zig cc -target wasm32-wasi -mexec-model=reactor -O2 main.c -o c.wasm`,
// then run `ztcl --allow package,file,channels,event,audio --fake-device host.tcl c`.
// Copyright (c) 2026 Jeremy Collins
// SPDX-License-Identifier: BSD-2-Clause

#include <math.h>
#include <stdio.h>
#include <string.h>

__attribute__((import_module("tk"), import_name("log")))
void tk_log(const char *ptr, size_t len);

static void say(const char *text) {
    tk_log(text, strlen(text));
}

__attribute__((import_module("audio"), import_name("set_session")))
int set_session(int session);
__attribute__((import_module("audio"), import_name("play")))
int play(const unsigned char *data, size_t len, double volume, unsigned plays, int cb);
__attribute__((import_module("audio"), import_name("event_str")))
int event_str(const char *key, size_t len, char *buf, size_t cap);

// A WAV file next to the source, in the module.
static const unsigned char ding[] = {
#embed "src/ding.wav"
};

__attribute__((export_name("app_init")))
void app_init(void) {
    // session: ambient = 0, playback = 1, solo = 2
    set_session(0);
    if (play(ding, sizeof ding, 0.8, 1, 1) < 0) say("the sound did not play");
}

__attribute__((export_name("app_event")))
void app_event(int cb) {
    char status[16], text[64];
    int n = event_str("status", 6, status, sizeof status - 1);
    if (n > 0) {
        status[n < (int)sizeof status - 1 ? n : (int)sizeof status - 1] = 0;
        snprintf(text, sizeof text, "the sound ended: %s", status);
        say(text);
    }
}
