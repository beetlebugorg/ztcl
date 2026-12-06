# SPDX-License-Identifier: BSD-2-Clause
#
# The areas of a change, for ./dev check (check.tcl): the deep files, the
# areas of one file, and the areas of the changes since a commit.

# ---- The areas of a change --------------------------------------------

# The deep Zig files: those that more than deepShare of the roots reach.
proc dev::check::deepFiles {} {
    variable areas
    variable deepShare
    set roots [lsort -unique [concat {*}[lmap {n a} $areas {dict get $a roots}]]]
    set count [dict create]
    foreach r $roots {
        foreach f [dict keys [dev::paths::reach $r]] {dict incr count $f}
    }
    set limit [expr {$deepShare * [llength $roots]}]
    dict filter $count script {f n} {expr {$n > $limit}}
}

# The areas that one file selects, as a dict: area -> the reason.
proc dev::check::areasOf {file deepFiles} {
    variable areas
    variable deep
    variable quiet
    set why ""
    if {[set g [dev::paths::matchGlob $deep $file]] ne ""} {
        set why "deep ($g)"
    } elseif {[dict exists $deepFiles $file]} {
        set why "deep (most roots reach it)"
    } elseif {[dev::paths::matchGlob $quiet $file] ne ""} {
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
        if {![dict exists $out $name] && [set g [dev::paths::matchGlob [dict get $a globs] $file]] ne ""} {
            dict set out $name "glob $g"
        }
    }
    if {[dict size $out] == 0} {
        return [dict map {name a} $areas {string cat "in no path"}]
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
    set deepFiles [deepFiles]
    set out [dict create]
    foreach file [split [dev::git diff --name-only $base HEAD] \n] {
        dict for {name why} [areasOf $file $deepFiles] {
            if {![dict exists $out $name]} {dict set out $name "$file: $why"}
        }
    }
    return $out
}
