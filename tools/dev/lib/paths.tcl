# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The paths of the tree, for ./dev check (docs/dev/dev-tool.md):
#
#   dev::paths::reach ROOT        each file that a Zig file reaches
#   dev::paths::chain ROOT FILE   the chain of imports from ROOT to FILE
#   dev::paths::matchGlob GLOBS FILE
#                                 the first glob that matches, or ""
#
# The graph of imports comes from the text of the Zig files: each
# @import and @embedFile with a path, and each named module of build.zig
# (`named` below). It needs no build.
#
# A glob is a path pattern. "*" and "?" stay inside one folder, "**"
# crosses folders, and "**/" also matches no folder.

namespace eval dev::paths {
    # The named modules of build.zig: @import("NAME") -> the file.
    variable named {
        ztcl        src/ztcl.zig
        capi        src/capi.zig
        runner      src/cli/main.zig
        h2          src/h2/conn.zig
        tls_h2      src/tls/h2.zig
        aio         src/aio/aio.zig
        async       src/wasi/async.zig
        macho       src/cli/macho.zig
        json_index  src/json/index.zig
        json_x86    src/crypto/x86_json.zig
        b64_simd    src/crypto/b64_simd.zig
        bootconf    src/image/bootconf.zig
        cmdline     src/image/cmdline.zig
        pdf         src/pdf/pdf.zig
        wit         src/wasmrt/wit.zig
        inflate     src/inflate.zig
        html        src/html/html.zig
        bytescan    src/bytescan.zig
        crypto_x86_avx2 src/crypto/x86_avx2.zig
        crypto_arm_aes  src/crypto/arm_aes.zig
        speech_matmul   src/speech/matmul.zig
        speech_avx2     src/speech/cpu_avx2.zig
        speech_avx512   src/speech/cpu_avx512.zig
        speech_avxvnni  src/speech/cpu_avxvnni.zig
        speech_dotprod  src/speech/cpu_dotprod.zig
    }
    # The names of @import with no path that are not files of the tree:
    # Zig itself, the options of the build, and the packages of
    # build.zig.zon, and the files that the build makes in its cache
    # (wasi_p3 and p3, the WASI 0.3 bindings of witgen, ztcl#2365). The
    # check area-map fails on each other name with no
    # entry in `named`, because a file that only such a name reaches
    # selects too few areas.
    variable external {std builtin root build_options ghostty-vt vz wasi_p3 p3}
    # The caches: file -> its imports; root -> {file -> its importer}.
    variable importsOf [dict create]
    variable reachOf [dict create]
}

# A relative path with each "." and ".." taken out.
proc dev::paths::normpath {path} {
    set out {}
    foreach part [split $path /] {
        if {$part in {"" .}} continue
        if {$part eq ".." && [llength $out] > 0 && [lindex $out end] ne ".."} {
            set out [lrange $out 0 end-1]
        } else {
            lappend out $part
        }
    }
    join $out /
}

# The files that one file names in @import and @embedFile.
proc dev::paths::imports {file} {
    variable importsOf
    variable named
    if {[dict exists $importsOf $file]} {return [dict get $importsOf $file]}
    set out {}
    if {![catch {dev::read [dev::path $file]} text]} {
        set dir [file dirname $file]
        foreach {- name} [regexp -all -inline {@(?:import|embedFile)\("([^"]+)"\)} $text] {
            if {[dict exists $named $name]} {
                lappend out [dict get $named $name]
            } elseif {[string match {*[./]*} $name]} {
                set p [normpath $dir/$name]
                if {[file isfile [dev::path $p]]} {lappend out $p}
            }
        }
    }
    dict set importsOf $file $out
    return $out
}

# The names of @import with no path in the Zig files of src/ and tools/
# that `named` and `external` do not know, as a dict: name -> a file
# that uses it.
proc dev::paths::unknownNames {} {
    variable named
    variable external
    set out [dict create]
    foreach file [split [dev::git ls-files -- src tools] \n] {
        if {![string match *.zig $file] || [catch {dev::read [dev::path $file]} text]} continue
        # The comments name imports as examples.
        regsub -all -line {^\s*//.*$} $text "" text
        foreach {- name} [regexp -all -inline {@import\("([A-Za-z0-9_-]+)"\)} $text] {
            if {[dict exists $named $name] || $name in $external} continue
            if {![dict exists $out $name]} {dict set out $name $file}
        }
    }
    return $out
}

# Each file that a root reaches, as a dict: file -> the file that
# imports it (the root maps to itself). A walk of the dict gives the
# chain of imports from the root to a file.
proc dev::paths::reach {root} {
    variable reachOf
    if {[dict exists $reachOf $root]} {return [dict get $reachOf $root]}
    set from [dict create $root $root]
    set todo [list $root]
    while {[llength $todo] > 0} {
        set todo [lassign $todo file]
        if {![string match *.zig $file]} continue
        foreach next [imports $file] {
            if {![dict exists $from $next]} {
                dict set from $next $file
                lappend todo $next
            }
        }
    }
    dict set reachOf $root $from
    return $from
}

# The chain of imports from a root to a file: "root > a.zig > file".
proc dev::paths::chain {root file} {
    set from [reach $root]
    set path [list $file]
    while {$file ne $root} {
        set file [dict get $from $file]
        set path [linsert $path 0 $file]
    }
    join $path " > "
}

# The regular expression of a glob, anchored at both ends.
proc dev::paths::globRe {glob} {
    set re ^
    for {set i 0} {$i < [string length $glob]} {incr i} {
        set c [string index $glob $i]
        if {[string range $glob $i $i+2] eq "**/"} {
            append re {(?:.*/)?}
            incr i 2
        } elseif {[string range $glob $i $i+1] eq "**"} {
            append re {.*}
            incr i
        } elseif {$c eq "*"} {
            append re {[^/]*}
        } elseif {$c eq "?"} {
            append re {[^/]}
        } elseif {[string is alnum $c] || $c eq "/"} {
            append re $c
        } else {
            append re \\$c
        }
    }
    append re $
}

# The first glob of the list that the file matches, or "".
proc dev::paths::matchGlob {globs file} {
    foreach g $globs {
        if {[regexp [globRe $g] $file]} {return $g}
    }
    return ""
}
