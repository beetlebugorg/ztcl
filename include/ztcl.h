/* The C API of ztcl for a native app (src/capi.zig, docs/embedding.md).
 *
 * The interpreter has no capability: no command reaches the files, the
 * network, the processes, the clock, or the environment of the host, and
 * puts goes to the function of ztcl_set_output. ztcl_set_root turns on
 * the files of one folder. A handle is for one
 * thread at a time.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */
#ifndef ZTCL_H
#define ZTCL_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct ztcl ztcl;
typedef void (*ztcl_output_fn)(void *ctx, const char *bytes, size_t len);

/* An interpreter of Tcl 9.1, or NULL when the memory is full. */
ztcl *ztcl_new(void);
void ztcl_delete(ztcl *h);
void ztcl_set_output(ztcl *h, ztcl_output_fn f, void *ctx);
/* puts stderr; with no function it goes to the one of ztcl_set_output. */
void ztcl_set_error_output(ztcl *h, ztcl_output_fn f, void *ctx);
/* "8.6", "9.0", or "9.1": 0, 1 for other text, 2 when the memory is full. */
int ztcl_set_tcl_version(ztcl *h, const char *v, size_t len);
void ztcl_set_compute_limit(ztcl *h, uint64_t units);
uint64_t ztcl_compute_left(ztcl *h);
void ztcl_set_mem_limit(ztcl *h, size_t bytes);
/* Turns on the file commands and the file channels in the folder dir,
 * the root folder of the scripts: 0, 1 when the folder cannot be opened
 * or the build has no file layer, 2 when the memory is full. */
int ztcl_set_root(ztcl *h, const char *dir, size_t len);

/* Turns on the capabilities of a list of names with commas, such as
 * "event,package", as the flag --allow of the ztcl program does. clock
 * and event get the clock of the host, in UTC, and channels makes stdin,
 * stdout, and stderr channels on the descriptors 0, 1, and 2 of the
 * process. file and channels give the files of the host when there is
 * no root of ztcl_set_root. exec and env get a copy of the environment
 * of the process. A capability gives a script that power of the host:
 * exec gives it the power of the user. Gives 0, 1 for an unknown name or
 * a build with no file layer, or 2 when the memory is full. */
int ztcl_allow(ztcl *h, const char *names, size_t len);
/* 0, or 1 with the error message in the result. */
int ztcl_eval(ztcl *h, const char *script, size_t len);
/* Valid until the next call with h. len may be NULL. */
const char *ztcl_result(ztcl *h, size_t *len);
/* 1 when the build has the JIT. An iOS build gives 0. */
int ztcl_has_jit(void);
const char *ztcl_version(void);

#ifdef __cplusplus
}
#endif

#endif
