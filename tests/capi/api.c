/* The tests of the C API of include/ztcl.h: eval, errorInfo, variables,
 * and commands of the host. Build the library with `zig build embed
 * install`, then:
 *   cc -Izig-out/include tests/capi/api.c -Lzig-out/lib -lztcl-embed -lm -lpthread -o api && ./api
 *
 * Copyright (c) 2026 Jeremy Collins
 * SPDX-License-Identifier: BSD-2-Clause
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "ztcl.h"

static int failed;

#define CHECK(cond)                                                \
    do {                                                           \
        if (!(cond)) {                                             \
            fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #cond); \
            failed++;                                              \
        }                                                          \
    } while (0)

static int eval(ztcl *h, const char *s) { return ztcl_eval(h, s, strlen(s)); }
static const char *result(ztcl *h) { return ztcl_result(h, NULL); }

/* host::sum: the sum of its integer words, or an error with no word. */
static int sum(void *ctx, ztcl *h, size_t argc, const char *const *argv, const size_t *lens) {
    int *calls = ctx;
    char buf[32];
    long n = 0;
    (*calls)++;
    if (argc < 2) {
        ztcl_set_result(h, "wrong # args", 12);
        return 1;
    }
    for (size_t i = 1; i < argc; i++) {
        CHECK(strlen(argv[i]) == lens[i]);
        n += strtol(argv[i], NULL, 10);
    }
    snprintf(buf, sizeof buf, "%ld", n);
    ztcl_set_result(h, buf, strlen(buf));
    return 0;
}

int main(void) {
    ztcl *h = ztcl_new();
    int calls = 0;
    size_t n;
    CHECK(h != NULL);

    CHECK(eval(h, "expr {6 * 7}") == 0 && strcmp(result(h), "42") == 0);
    CHECK(eval(h, "error boom") == 1 && strcmp(result(h), "boom") == 0);
    CHECK(strstr(ztcl_error_info(h, &n), "\"error boom\"") != NULL && n > 0);

    CHECK(ztcl_set_var(h, "a(k)", 4, "hello world", 11) == 0);
    CHECK(eval(h, "set a(k)") == 0 && strcmp(result(h), "hello world") == 0);
    CHECK(ztcl_get_var(h, "a(k)", 4) == 0 && strcmp(result(h), "hello world") == 0);
    CHECK(ztcl_get_var(h, "nope", 4) == 1 && strstr(result(h), "no such variable") != NULL);
    CHECK(ztcl_set_var(h, "a", 1, "x", 1) == 1 && strstr(result(h), "variable is array") != NULL);

    CHECK(ztcl_register(h, "host::sum", 9, sum, &calls) == 0);
    CHECK(eval(h, "host::sum 1 2 39") == 0 && strcmp(result(h), "42") == 0);
    CHECK(eval(h, "catch {host::sum} m; set m") == 0 && strcmp(result(h), "wrong # args") == 0);
    CHECK(eval(h, "rename host::sum s; s 40 2") == 0 && strcmp(result(h), "42") == 0);
    CHECK(eval(h, "rename s {}; info commands s") == 0 && strcmp(result(h), "") == 0);
    CHECK(calls == 3);

    // A child with a heap of its own needs the capability interp.
    CHECK(ztcl_allow(h, "interp", 6) == 0);
    ztcl_set_child_heap(h, 1);
    CHECK(eval(h, "interp create c; c alias up string toupper; c eval {up ok}") == 0 && strcmp(result(h), "OK") == 0);
    CHECK(eval(h, "interp delete c") == 0);

    ztcl_delete(h);
    if (failed) return 1;
    puts("capi: ok");
    return 0;
}
