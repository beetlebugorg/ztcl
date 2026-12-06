# Plan: time zones on Windows

On Windows `clock` has no zone data of the host, so a named zone such as `:Europe/Berlin` is the error `time zone ":Europe/Berlin" not found`, and the local zone is UTC ([issue 1104](https://github.com/beetlebugorg/ztcl/issues/1104)). tclsh on Windows has zone data of its own, and its local zone on a host in New York gives `EST`. This plan gives ztcl the IANA zone data in the Windows build, and the local zone from the zone setting of Windows.

## The interface today

`clock` gets the zones from `ClockHost` (`src/clock.zig`):

- `zone(name)` gives the TZif bytes of a name such as `Europe/Berlin`. `safeZoneName` checks the name first: letters, digits, `_`, `+`, `-`, and `/`, with no `..` and no `/` at the start.
- `local()` gives the TZif bytes of the zone of the system.

The `ztcl` program (`src/cli/main.zig`) reads `/usr/share/zoneinfo/NAME` for `zone`, and for `local` the zone of `TZ`, then `/etc/localtime`. On Windows `local` gives null, so the local zone is UTC, and `zone` finds no file.

This plan changes the two functions of the `ztcl` program on Windows only. `clock`, the WebAssembly build, and the embedders keep the interface.

## The choice of the data

Three sources were measured on Windows 11 (build 26300):

| Source | Result |
|---|---|
| ICU of Windows (`icu.dll`, ICU 72.1, from Windows 10 1903) | The offsets and the transitions of each IANA name match tclsh 8.6.16, back to the local mean time of Berlin in 1893, and an unknown name such as `Foo/Bar` is an error. The data is tzdata 2022g, and the short names are not those of tzdata: `GMT+1` for CET, `GMT+9` for JST, `GMT-3` for `-03`, and no `LMT`, so `%Z` differs for most zones. |
| IANA data in the binary, as tclsh has its own | tzdata 2026f: 598 names, 345 distinct TZif files in the slim form of `zic -b slim`, 207,069 bytes, and 50,641 bytes with deflate. `%Z` is the name of tzdata, as in tclsh. The ztcl.exe of a debug build is 25,050,112 bytes. |
| A folder of TZif files (`TZDIR`) | Only for a user who has one, such as the `tzdata` package of Python or Cygwin. |

The IANA data in the binary gives the names of tclsh, the same answers on each version of Windows, and newer data than the ICU of Windows. It needs no file at run time, so it works in the AppContainer of an isolated thread (`src/isolate_windows.zig`). A folder of `TZDIR` comes first, for a user with newer data. ICU is used only for the name of the local zone (below).

The data of tzdata is in the public domain, and so are the TZif files that `zic` makes from it.

## The data in the build

- `tools/fetch/tzdata-update.tcl` (Linux): fetches `tzdata-VERSION.tar.gz` and its `.asc` from IANA, checks the signature with the key of the tz project, runs `zic -b slim`, and packs the result with `tools/gen/tzpack.zig` into `src/tzdata/zones.bin`. The script records the version in `src/tzdata/VERSION`. A new release of tzdata is one run of the script and one commit.
- `zones.bin`: a header with the version, a table of the 598 names sorted by name, each with the index of its file, and the 345 distinct files in one deflate stream. A link such as `US/Eastern` has the index of its target.
- `src/tzdata.zig`: `lookup(a, name) ?[]u8` finds the name with a binary search and gives a copy of its TZif bytes. The first call inflates the stream (207,069 bytes) once for the process, under a `std.once`, with the allocator of the process. The interpreter gets a copy in its own allocator, as it gets the bytes of a file today, so the memory limit counts only the zones that a script uses.
- `build.zig` embeds `zones.bin` with `@embedFile` in the `ztcl` program and in libztcl for Windows. The other targets read the zone data of the host, so its updates follow the system. An option `-Dtzdata=embed` turns the data on for another target, such as WebAssembly, later.

## `zone` on Windows

1. When `TZDIR` names a folder, the file `TZDIR/NAME`, if it exists.
2. Else `tzdata.lookup(NAME)`.

The name passes `safeZoneName` before either step, as today.

## `local` on Windows

1. A `TZ` that names a zone (`:America/Detroit` or `America/Detroit`) comes first, as on Linux, so a run with a fixed `TZ` gives the same times on each machine.
2. `GetDynamicTimeZoneInformation` gives the key of the zone of Windows, such as `Eastern Standard Time`. `ucal_getTimeZoneIDForWindowsID` of `icu.dll` maps it to the IANA name (`America/New_York`), and `zone` gives its data. The `ztcl` program loads `icu.dll` with `LoadLibraryExW` and `LOAD_LIBRARY_SEARCH_SYSTEM32` at the first use, so a program on a Windows with no `icu.dll` still starts. The ICU of the host was checked: `Eastern Standard Time` gives `America/New_York`.
3. With no `icu.dll`, or a key that ICU does not map, the `ztcl` program makes a POSIX rule from the `Bias`, `StandardBias`, `DaylightBias`, `StandardDate`, and `DaylightDate` of the same answer: a date with a year of 0 is the day `wDayOfWeek` of week `wDay` of month `wMonth` (week 5 is the last), the form `Mm.w.d/h`. The names are numeric in angle brackets, such as `<-05>5<-04>,M3.2.0,M11.1.0`, since the names of Windows are long names.
4. With `DynamicDaylightTimeDisabled` set (the user turned off the change of the clock), the zone is the fixed offset of `Bias`.

The child of an isolated thread runs in an AppContainer that can read the files of Windows, so it loads `icu.dll` too. A `TZDIR` under the folder of a user is out of its reach, and it gets the data of the build.

## Docs

- `docs/reference/clock.tcl`: the sentence on Windows in the description of `-timezone` names the IANA data of the build and `TZDIR`, in place of the error.
- `docs/language.md`: a line in the Windows part with the version of the data and `TZDIR`.
- `docs/dev/README.md`: this plan.

## Tests

- A unit test of `tzdata.zig` on each target: 598 names, `Europe/Berlin` gives TZif data with the footer `CET-1CEST,M3.5.0,M10.5.0/3`, `US/Eastern` gives the bytes of `America/New_York`, and `Foo/Bar` gives null.
- A unit test of `clock` with a slim file from `zones.bin`: a slim file has the transitions up to the last change of its rules and the footer for the later times, so a time in 2030 must come from the footer. The zone data of most Linux hosts is the fat form, so the tests on Linux cover this case only with this test.
- A unit test on Windows of the POSIX rule of step 3 of `local`, from a fixed `DYNAMIC_TIME_ZONE_INFORMATION` of New York, Berlin, Sydney (a change in the south), and Tokyo (no change).
- `tools/zone-compare.tcl`: for each of the 598 names, `clock format` with `%Y-%m-%d %H:%M:%S %z %Z` one second before and after each transition from 1900 to 2100, in ztcl and in tclsh 8.6.16 and 9.0.4 on Windows. A difference is in the report with the name. Only the zones that changed between the tzdata of tclsh and that of the build can differ.
- The core suite on Windows: the 5 tests of `clock` of issue 1104 pass.

## The order of the work

Steps 1 and 2 are done: the data and `src/tzdata.zig` (#1182), and `src/winzone.zig` with the `ztcl` program and libztcl.

1. `tools/fetch/tzdata-update.tcl`, `tools/gen/tzpack.zig`, `src/tzdata/zones.bin`, `src/tzdata.zig`, and its unit test, with the slim test of `clock`.
2. `zone` and `local` of the `ztcl` program on Windows, and the POSIX rule with its test.
3. `tools/zone-compare.tcl` and the docs.

## Open points

- The size of the data in libztcl: 50,641 bytes, the same as in the `ztcl` program.
- The update of the data: a release of tzdata comes a few times a year, and each release of ztcl names the version of its data.
