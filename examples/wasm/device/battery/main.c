// The battery example of docs/modules/wasm-device.md in C, with the import
// family `info` of ztcl::wasm::host. Build it with
// `zig cc -target wasm32-wasi -mexec-model=reactor -O2 main.c -o c.wasm`,
// then run `ztcl --allow package,file,channels,event,device --fake-device host.tcl c`.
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

__attribute__((import_module("info"), import_name("battery_level")))
int battery_level(void);
__attribute__((import_module("info"), import_name("watch")))
int watch(int what, int cb);
__attribute__((import_module("info"), import_name("event_f64")))
double event_f64(const char *key, size_t len);

#define BATTERY 1

__attribute__((export_name("app_init")))
void app_init(void) {
    int level = battery_level();
    if (level < 0) {
        say("no battery level");
        return;
    }
    char text[64];
    snprintf(text, sizeof text, "now %d %%", level);
    say(text);
    // watched: battery = 0, network = 1
    watch(0, BATTERY);
}

__attribute__((export_name("app_event")))
void app_event(int cb) {
    if (cb == BATTERY) {
        char text[64];
        snprintf(text, sizeof text, "changed to %g %%", event_f64("level", 5));
        say(text);
    }
}
