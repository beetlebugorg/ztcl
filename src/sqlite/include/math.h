/* The macros of math.h that SQLite uses, from the compiler, and log.
   Without SQLITE_ENABLE_MATH_FUNCTIONS, SQLite calls only log of the
   math library. */
#ifndef ZTCL_SQLITE_MATH_H
#define ZTCL_SQLITE_MATH_H
#define INFINITY __builtin_inff()
#define NAN __builtin_nanf("")
#define HUGE_VAL __builtin_huge_val()
#define isnan(x) __builtin_isnan(x)
#define isinf(x) __builtin_isinf(x)
#define fabs(x) __builtin_fabs(x)
/* FTS5 ranks with log, from the compiler runtime of Zig. */
double log(double);
#endif
