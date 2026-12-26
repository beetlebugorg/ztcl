/* The check of libztcl-embed.a in the iOS Simulator (tests/ios-sim.tcl).
 * It runs scripts through include/ztcl.h and prints one line for each
 * check, then "ok" or the count of the failures.
 *
 * Copyright (c) 2026 Jeremy Collins
 * SPDX-License-Identifier: BSD-2-Clause
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "ztcl.h"

static char out[4096];
static size_t out_len;
static int failures;

static void take(void *ctx, const char *bytes, size_t len) {
    (void)ctx;
    if (out_len + len < sizeof out) {
        memcpy(out + out_len, bytes, len);
        out_len += len;
    }
}

static void check(ztcl *h, const char *script, int code, const char *want) {
    int got = ztcl_eval(h, script, strlen(script));
    const char *r = ztcl_result(h, NULL);
    int pass = got == code && (want == NULL || strcmp(r, want) == 0);
    if (!pass) failures++;
    printf("%s %d %s -> %s\n", pass ? "pass" : "FAIL", got, script, r);
}

int main(void) {
    ztcl *h = ztcl_new();
    if (h == NULL) {
        puts("FAIL ztcl_new");
        return 1;
    }
    ztcl_set_output(h, take, NULL);
    printf("ztcl %s, jit %d\n", ztcl_version(), ztcl_has_jit());
    if (ztcl_has_jit() != 0) failures++;
    check(h, "proc fib n {expr {$n < 2 ? $n : [fib [expr {$n-1}]] + [fib [expr {$n-2}]]}}; fib 20", 0, "6765");
    check(h, "puts hello; string toupper ios", 0, "IOS");
    check(h, "lsort -integer {10 2 33 4}", 0, "2 4 10 33");
    check(h, "dict get [dict create a 1 b 2] b", 0, "2");
    check(h, "regsub -all {o} foo 0", 0, "f00");
    check(h, "error boom", 1, "boom");
    /* The clock is the one part of the host that is on by default. */
    check(h, "expr {[clock seconds] > 1700000000}", 0, "1");
    static const char *host[] = {"open /etc/hosts", "file exists /", "socket localhost 80", "exec true", "set ::env(HOME)", "after 1", "load x"};
    for (size_t i = 0; i < sizeof host / sizeof host[0]; i++) check(h, host[i], 1, NULL);
    /* The files of one folder: the temporary folder of the process. */
    const char *tmp = getenv("TMPDIR");
    if (tmp == NULL || ztcl_set_root(h, tmp, strlen(tmp)) != 0) {
        failures++;
        puts("FAIL ztcl_set_root");
    } else {
        check(h, "set f [open notes.txt w]; puts $f hello; close $f; set f [open notes.txt]; set t [read -nonewline $f]; close $f; file delete notes.txt; set t", 0, "hello");
        check(h, "file exists notes.txt", 0, "0");
        check(h, "open /etc/hosts", 1, NULL);
        check(h, "exec true", 1, NULL);
    }
    ztcl_set_compute_limit(h, 100000);
    check(h, "while 1 {}", 1, NULL);
    if (out_len != 6 || memcmp(out, "hello\n", 6) != 0) {
        failures++;
        puts("FAIL output");
    }
    ztcl_delete(h);
    if (failures) {
        printf("%d failures\n", failures);
        return 1;
    }
    puts("ok");
    return 0;
}
