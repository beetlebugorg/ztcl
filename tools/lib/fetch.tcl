# SPDX-License-Identifier: BSD-2-Clause
#
# Shared helpers of the fetch tools: the SHA-256 of a file, a download
# with curl, and a tar unpack. Load it with `source`. It runs in ztcl and
# in tclsh 8.6. The capabilities file, channels, and exec are enough.
#
# ztcl has no HTTP client and no tar reader, so `fetch::download` and
# `fetch::untar` start curl and tar.

namespace eval fetch {}

# The SHA-256 of a file, as hex.
proc fetch::sha256 {path} {
    set f [open $path rb]
    set data [read $f]
    close $f
    if {![catch {package require ztcl::crypto}]} {
        return [binary encode hex [ztcl::crypto hash sha256 $data]]
    }
    if {![catch {exec sha256sum $path} out]} {return [lindex $out 0]}
    return [lindex [exec shasum -a 256 $path] 0]
}

# True when PATH is a file with the SHA-256 SUM.
proc fetch::sumok {path sum} {
    expr {[file isfile $path] && [fetch::sha256 $path] eq $sum}
}

# Downloads URL to PATH (a failure raises an error).
proc fetch::download {url path} {
    exec curl -sSfL --retry 3 -o $path $url 2>@stderr
}

# Downloads URL, a tar.gz, and unpacks it into DIR. The flags of tar
# follow DIR.
proc fetch::untar {url dir args} {
    exec curl -fsSL $url | tar -xz --strip-components=1 -C $dir {*}$args 2>@stderr
}

# The folder of the repository: the parent of tools/.
proc fetch::root {script} {
    file dirname [file dirname [file normalize $script]]
}
