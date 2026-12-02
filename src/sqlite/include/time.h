/* The types of time.h that SQLite names. With SQLITE_OMIT_LOCALTIME it
   calls no time function: the VFS gives the time. */
#ifndef ZTCL_SQLITE_TIME_H
#define ZTCL_SQLITE_TIME_H
typedef long long time_t;
struct tm {
  int tm_sec, tm_min, tm_hour, tm_mday, tm_mon, tm_year, tm_wday, tm_yday, tm_isdst;
};
#endif
