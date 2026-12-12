# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
# The runtimes and the SDKs of a release (src/cli/runtimes.zig,
# `ztcl runtime`, `ztcl sdk`, ztcl#2066).
#
#   tclsh tools/release/runtimes.tcl sdk OUT TARGET
#       builds the SDK of the zig target TARGET (such as
#       x86_64-linux-musl) into OUT/sdk-NAME/, where NAME is the runtime
#       name of the target (x86_64-linux): lib/ (libztcl-embed.a of
#       `zig build embed`), include/ztcl.h, ztcl.pc, rust/ (the crate of
#       bindings/rust/ztcl), go/ (the package of bindings/go/ztcl),
#       LICENSE, and licenses/.
#   tclsh tools/release/runtimes.tcl runtime OUT TARGET PROGRAM
#       copies the ztcl program PROGRAM of the zig target TARGET into
#       OUT/NAME/ztcl (ztcl.exe on Windows).
#   tclsh tools/release/runtimes.tcl pack VERSION RUNTIMES DIST
#       writes DIST/ztcl-runtime-VERSION-NAME.gz for each folder of
#       RUNTIMES (for an SDK, of a zip of the folder), the manifest
#       DIST/ztcl-runtimes-VERSION.json, and its signature with
#       tools/vm-guest/sign.zig and the secret key of
#       ZTK_RUNTIME_SIGNING_KEY. The form of the manifest is the one of
#       src/cli/release.zig.
#
# It needs zig, gzip, zip, and sha256sum (or shasum on macOS).
# Exit status: 1 on a missing file, 2 on a wrong call.

set root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
cd $root

proc usage {} {
    puts stderr "usage: runtimes.tcl sdk OUT TARGET | runtime OUT TARGET PROGRAM | pack VERSION RUNTIMES DIST"
    exit 2
}

proc run {args} {
    exec {*}$args >@ stdout 2>@ stderr
}

# The runtime name of a zig target: x86_64-linux-musl is x86_64-linux.
proc name {target} {
    join [lrange [split $target -] 0 1] -
}

proc sha256 {path} {
    if {[auto_execok sha256sum] ne ""} {
        return [lindex [exec sha256sum $path] 0]
    }
    lindex [exec shasum -a 256 $path] 0
}

proc writeFile {path text} {
    set f [open $path w]
    fconfigure $f -translation lf
    puts -nonewline $f $text
    close $f
}

if {![llength $argv]} usage
set argv [lassign $argv cmd]
switch -- $cmd {
    sdk {
        if {[llength $argv] != 2} usage
        lassign $argv out target
        set dir [file join $out sdk-[name $target]]
        file delete -force $dir $out/.embed
        file mkdir $dir/lib $dir/include
        run zig build embed -Dtarget=$target -Doptimize=ReleaseFast --prefix $out/.embed
        foreach f [glob -directory $out/.embed/lib *] { file copy $f $dir/lib/ }
        file copy $out/.embed/include/ztcl.h $dir/include/
        file delete -force $out/.embed
        # The Go and Rust files of the bindings are not in git: bindgen
        # writes them into the tree (ztcl#2365).
        run zig build bindgen
        file copy bindings/rust/ztcl $dir/rust
        file copy bindings/go/ztcl $dir/go
        file copy LICENSE $dir/
        file copy licenses $dir/licenses
        set f [open build.zig.zon]
        regexp {\.version = "([^"]+)"} [read $f] -> version
        close $f
        # The flags of pkg-config: the folder of the .pc file is the
        # prefix, so the SDK can move.
        set libs "-L\${libdir} -lztcl-embed"
        if {![string match *windows* $target]} { append libs " -lm -lpthread" }
        writeFile $dir/ztcl.pc "prefix=\${pcfiledir}
libdir=\${prefix}/lib
includedir=\${prefix}/include

Name: ztcl
Description: The C API of the ztcl interpreter (ztcl.h), in a static library
Version: $version
Cflags: -I\${includedir}
Libs: $libs
"
    }
    runtime {
        if {[llength $argv] != 3} usage
        lassign $argv out target program
        set file [expr {[string match *windows* $target] ? "ztcl.exe" : "ztcl"}]
        set dir [file join $out [name $target]]
        file mkdir $dir
        file copy -force $program $dir/$file
    }
    pack {
        if {[llength $argv] != 3} usage
        lassign $argv version rt dist
        file mkdir $dist
        set dirs [lsort [glob -nocomplain -types d -directory $rt *]]
        if {![llength $dirs]} {
            puts stderr "runtimes.tcl: no runtime in $rt"
            exit 1
        }
        set entries {}
        foreach d $dirs {
            set t [file tail $d]
            if {[file isfile $d/ztcl.pc]} {
                # An SDK is one zip of its folder (src/cli/release.zig).
                file delete -force $rt/.sdk.zip $d/sdk.zip
                set old [pwd]
                cd $d
                run zip -qr9X ../.sdk.zip {*}[lsort [glob *]]
                cd $old
                file rename -force $rt/.sdk.zip $d/sdk.zip
            }
            set f ""
            foreach n {sdk.zip ztcl.exe ztcl} {
                if {[file isfile $d/$n]} { set f $n; break }
            }
            if {$f eq ""} {
                puts stderr "runtimes.tcl: no runtime in $d/"
                exit 1
            }
            set asset ztcl-runtime-$version-$t.gz
            exec gzip -9n -c $d/$f > $dist/$asset
            lappend entries [format {{"target":"%s","file":"%s","asset":"%s","size":%d,"sha256":"%s"}} \
                $t $f $asset [file size $d/$f] [sha256 $d/$f]]
        }
        set manifest $dist/ztcl-runtimes-$version.json
        writeFile $manifest "{\"version\":\"$version\",\"runtimes\":\[[join $entries ,]\]}"
        run zig run tools/vm-guest/sign.zig -- $manifest
    }
    default usage
}
