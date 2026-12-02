/* SQLite builds with NDEBUG, so assert is an empty statement. */
#ifndef ZTCL_SQLITE_ASSERT_H
#define ZTCL_SQLITE_ASSERT_H
#define assert(x) ((void)0)
#endif
