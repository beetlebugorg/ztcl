# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The areas of a change, for ./dev check (check.tcl): the areas of one
# file, and the areas of the changes since a commit.

# ---- The areas of a change --------------------------------------------

# The areas that one file selects, as a dict: area -> the reason. A Zig
# file selects each area whose roots reach it, so a change of a file
# that only a fuzzer imports runs only that fuzzer.
proc dev::check::areasOf {file} {
    variable areas
    variable deep
    variable quiet
    variable loud
    set why ""
    if {[set g [dev::paths::matchGlob $deep $file]] ne ""} {
        set why "deep ($g)"
    } elseif {[dev::paths::matchGlob $quiet $file] ne "" && [dev::paths::matchGlob $loud $file] eq ""} {
        return {}
    }
    set out [dict create]
    dict for {name a} $areas {
        if {$why ne ""} {
            dict set out $name $why
            continue
        }
        foreach root [dict get $a roots] {
            if {[dict exists [dev::paths::reach $root] $file]} {
                dict set out $name [dev::paths::chain $root $file]
                break
            }
        }
        if {![dict exists $out $name] && [set g [dev::paths::matchGlob [dict get $a globs] $file]] ne ""
                && [dev::paths::matchGlob [dict get $a skip] $file] eq ""} {
            dict set out $name "glob $g"
        }
        if {![dict exists $out $name]} {
            foreach {g re} [dict get $a match] {
                if {[dev::paths::matchGlob [list $g] $file] eq ""} continue
                if {[catch {dev::read [dev::path $file]} text] || [regexp -- $re $text]} {
                    dict set out $name "match $g"
                    break
                }
            }
        }
    }
    if {[dict size $out] == 0} {
        return [dict map {name a} $areas {string cat "in no path"}]
    }
    return $out
}

# The areas that a list of changed files selects: area -> the reason.
proc dev::check::filesAreas {files} {
    set out [dict create]
    foreach file $files {
        if {$file eq ""} continue
        dict for {name why} [areasOf $file] {
            if {![dict exists $out $name]} {dict set out $name "$file: $why"}
        }
    }
    return $out
}

# The areas that the changes since `base` select: area -> the reason.
# An unknown base selects each area.
proc dev::check::changedAreas {base} {
    variable areas
    if {[catch {dev::git cat-file -e $base^{commit}}]} {
        return [dict map {name a} $areas {string cat "no commit $base"}]
    }
    filesAreas [split [dev::git diff --name-only $base HEAD] \n]
}
