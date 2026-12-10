# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# Shared helpers of the tests of the WebAssembly builds in a headless
# browser (tests/web/*.tcl). Load it with `source`. It needs the
# capabilities file, channels, socket, package, clock, event, and exec.
#
# `webtest::start` serves the folder of the repository on the loopback
# address and configures the pool of ztcl::browser. It gives the URL of
# an empty page that is in the same origin as web/ztcl.mjs and the
# builds in zig-out/lib/. In a test block, `js` runs a body of an async
# function in that page, and `chk` runs one check.

source [file join [file dirname [file normalize [info script]]] serve.tcl]
package require ztcl::browser
namespace import ztcl::browser

namespace eval webtest {
    variable root [file dirname [file dirname [file dirname [file normalize [info script]]]]]
    variable count 0
}

# The path of FILE below the folder of the repository, as a URL path.
proc webtest::url {file} {
    variable root
    set f [file normalize $file]
    if {[string first $root/ $f] != 0} {error "webtest: $file is not below $root"}
    return /[string range $f [string length $root/] end]
}

proc webtest::start {} {
    variable root
    set chrome ""
    foreach b {chromium chromium-browser google-chrome} {
        set path [auto_execok $b]
        if {$path ne ""} {set chrome [lindex $path 0]; break}
    }
    if {$chrome eq ""} {
        puts "skip: this test needs chromium"
        exit 0
    }
    # A first start of Chromium on a cold CI runner can take more than the
    # 20 s of the default.
    browser configure -chromium $chrome -poolsize 1 -poolmax 1 -args {--no-sandbox} -starttimeout 60000
    return [serve::start $root -virtual {/blank.html {<!doctype html><title>test</title><body></body>}}]/blank.html
}

namespace eval ::ztcl::browser::dsl {
    # Runs the statements BODY as the body of an async function in the
    # page, and gives its return value.
    proc js {body} {
        eval "(async () => {\n$body\n})()"
    }
    # A check: EXPR is a JavaScript expression. The test fails with NAME
    # and the value DETAIL (an expression, the default is the empty text)
    # when EXPR is not true.
    proc chk {name expr {detail {""}}} {
        incr ::webtest::count
        set r [js "const ok = ($expr); return ok ? 'ok' : 'FAIL:' + String($detail);"]
        if {$r ne "ok"} {error "FAIL $name\n[string range $r 5 end]"}
    }
}
