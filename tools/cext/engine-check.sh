#!/bin/sh
# Builds each test package of tests/cext for wasm32-wasi with the stub
# library of the WebAssembly path, and runs each test script on tclsh
# and on the native ztcl, where `load DIR/NAME.so` loads DIR/NAME.wasm
# with `ztcl::wasm package` (docs/dev/cext-tasks/04e-wasm-engine.md).
# The two outputs of a script must be equal. Build first:
#   zig build install cext-stubs
#   tools/cext/engine-check.sh [NAME...]
# TCLSH names that tclsh (default tclsh), ZIG names zig, and ZTCL the
# runner (default zig-out/bin/ztcl).
# SPDX-License-Identifier: BSD-2-Clause
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$here/../..
tclsh=${TCLSH:-tclsh}
zig=${ZIG:-zig}
# tclsh takes its system encoding from the locale. A container with no
# LANG gives iso8859-1, and the text of the checks is UTF-8.
export LANG=C.UTF-8 LC_ALL=C.UTF-8
# The C compiler of the native packages for tclsh: cc, or zig cc when
# the host has no cc (the container of the self-hosted runner).
if [ -n "${CC:-}" ]; then cc_cmd=$CC; elif command -v cc > /dev/null; then cc_cmd=cc; else cc_cmd="${ZIG:-zig} cc"; fi
ztcl=${ZTCL:-$root/zig-out/bin/ztcl}
cfg=$(echo 'puts [info library]' | "$tclsh")/tclConfig.sh
for c in "$cfg" "$(dirname "$(dirname "$cfg")")/tclConfig.sh" /usr/lib/tclConfig.sh /usr/lib/tcl8.6/tclConfig.sh /usr/lib/x86_64-linux-gnu/tcl8.6/tclConfig.sh /usr/local/lib/tclConfig.sh /opt/homebrew/lib/tclConfig.sh; do
  [ -f "$c" ] && { cfg=$c; break; }
done
. "$cfg"
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
# The same skips as wasm-check.sh: cxchild needs the command interp, cxfile the channels of a
# package, and cxpanic and cxscript stop the process or run threads.
# cxthr uses the thread and command info slots of the native path.
skip=" cxchild cxfile cxpanic cxscript cxthr "
names=${*:-$(cd "$root/tests/cext" && ls *.tcl | sed 's/\.tcl$//')}
mkdir "$out/inc"
for h in tcl.h tclDecls.h tclPlatDecls.h; do
  cp "${TCL_INCLUDE_SPEC#-I}/$h" "$out/inc/"
done
exports=""
for e in buf args reply dispatch interp interp_free result precision; do
  exports="$exports -Wl,--export=ztcl_cext_$e"
done
fail=0
for n in $names; do
  case "$skip" in *" $n "*) [ $# -eq 0 ] && continue ;; esac
  # The name of the init function: the first letter in upper case. \U
  # of GNU sed is absent from the sed of macOS.
  init=$(printf %s "$n" | cut -c1 | tr '[:lower:]' '[:upper:]')$(printf %s "$n" | cut -c2-)_Init
  # shellcheck disable=SC2086
  "$zig" cc -target wasm32-wasi -O1 -DUSE_TCL_STUBS -I"$out/inc" -mexec-model=reactor \
    "$root/tests/cext/$n.c" "$root/zig-out/lib/libztclstubs.a" -Wl,--export="$init" $exports -o "$out/$n.wasm"
  # shellcheck disable=SC2086
  $cc_cmd -shared -fPIC -O1 -DUSE_TCL_STUBS $TCL_INCLUDE_SPEC "$root/tests/cext/$n.c" -o "$out/$n.so" $TCL_STUB_LIB_SPEC
  { echo "set dir $out"; cat "$root/tests/cext/$n.tcl"; } > "$out/$n.tcl"
  "$tclsh" "$out/$n.tcl" > "$out/$n.want" 2>&1 || true
  # The load of a missing file: tclsh on macOS gives the text of dyld,
  # and the loader of WebAssembly gives the text of Linux, so the
  # comparison puts the text of Linux in place of that of dyld.
  if [ "$(uname -s)" = Darwin ]; then
    sed -E 's|^([0-9]+):dlopen\(([^,]*), 0x[0-9a-f]+\): tried: .*\(no such file\).*$|\1:couldn'"'"'t load file "\2": \2: cannot open shared object file: No such file or directory|' "$out/$n.want" > "$out/$n.w2"
    mv "$out/$n.w2" "$out/$n.want"
  fi
  {
    echo 'package require ztcl::wasm'
    # The rules of `load` in Tcl: a file loads once, and a missing file
    # gives the text of dlopen.
    cat <<'EOT'
proc load {file args} {
    set p [lindex $args 0]
    if {[info exists ::loaded($file)]} {
        if {$p eq "" || [string tolower $p] eq [string tolower $::loaded($file)]} return
        error "file \"$file\" is already loaded for package \"$::loaded($file)\""
    }
    set w [string map {.so .wasm} $file]
    if {![file exists $w]} {
        error "couldn't load file \"$file\": $file: cannot open shared object file: No such file or directory"
    }
    set r [uplevel 1 [list ztcl::wasm package $w {*}$args]]
    if {$p eq ""} { set p [file rootname [file tail $file]] }
    set ::loaded($file) [string totitle $p]
    return $r
}
EOT
    cat "$out/$n.tcl"
  } > "$out/$n.ztcl"
  # The tclsh of the comparison is Tcl 8.6, and the runner follows 9.1
  # by default.
  "$ztcl" --tcl 8.6 --allow file,channels,event "$out/$n.ztcl" > "$out/$n.got" 2>&1 || true
  if diff -u "$out/$n.want" "$out/$n.got" > "$out/$n.diff"; then
    echo "$n: ok ($(wc -l < "$out/$n.want") lines)"
  else
    sed "s|$out|OUT|g" "$out/$n.diff" | head -40
    fail=1
  fi
done
exit $fail
