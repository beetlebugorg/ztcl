// The motion example of docs/modules/wasm-device.md in C, with the import
// family `motion` of ztcl::wasm::host. Build it with
// `zig cc -target wasm32-wasi -mexec-model=reactor -O2 main.c -o c.wasm`,
// then run `ztcl --allow package,file,channels,event,sensors --fake-device host.tcl c`.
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

__attribute__((import_module("motion"), import_name("has")))
int has(int kind);
__attribute__((import_module("motion"), import_name("watch")))
int watch(int kind, unsigned interval_ms, int cb);
__attribute__((import_module("motion"), import_name("cancel")))
int cancel(int h);
__attribute__((import_module("motion"), import_name("event_f64")))
double event_f64(const char *key, size_t len);

// kind: accelerometer = 0, gyroscope = 1, rotation = 2, heading = 3
#define HEADING 3
static int handle, count;

__attribute__((export_name("app_init")))
void app_init(void) {
    if (has(HEADING) != 1) {
        say("no compass");
        return;
    }
    handle = watch(HEADING, 100, 1);
}

__attribute__((export_name("app_event")))
void app_event(int cb) {
    char text[64];
    snprintf(text, sizeof text, "heading %g\u00b0", event_f64("magnetic", 8));
    say(text);
    if (++count == 3) cancel(handle);
}
