/* The functions of stdlib.h that SQLite calls, from src/sqlite/libc.zig. */
#ifndef ZTCL_SQLITE_STDLIB_H
#define ZTCL_SQLITE_STDLIB_H
#include <stddef.h>
void *malloc(size_t);
void *realloc(void *, size_t);
void free(void *);
#endif
