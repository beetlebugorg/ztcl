// The position example of docs/modules/wasm-device.md in C, with the import
// family `location` of ztcl::wasm::host. Build it with
// `zig cc -target wasm32-wasi -mexec-model=reactor -O2 main.c -o c.wasm`,
// then run `ztcl --allow package,file,channels,event,location --fake-device host.tcl c`.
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

__attribute__((import_module("location"), import_name("get")))
int get(int accuracy, unsigned timeout_ms, int cb);
__attribute__((import_module("location"), import_name("event_f64")))
double event_f64(const char *key, size_t len);
__attribute__((import_module("location"), import_name("event_str")))
int event_str(const char *key, size_t len, char *buf, size_t cap);

#define FIX 1

static double number(const char *key) {
    return event_f64(key, strlen(key));
}

__attribute__((export_name("app_init")))
void app_init(void) {
    // accuracy: best = 0; at most 10 s. The OS asks for the permission.
    get(0, 10000, FIX);
}

__attribute__((export_name("app_event")))
void app_event(int cb) {
    if (cb != FIX) return;
    char text[128];
    double lat = number("latitude");
    if (isnan(lat)) {
        char err[64];
        int n = event_str("error", 5, err, sizeof err - 1);
        err[n < 0 ? 0 : n < (int)sizeof err - 1 ? n : (int)sizeof err - 1] = 0;
        snprintf(text, sizeof text, "no position: %s", err);
    } else {
        snprintf(text, sizeof text, "at %g, %g, within %g m", lat, number("longitude"), number("accuracy"));
    }
    say(text);
}
