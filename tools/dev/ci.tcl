# SPDX-License-Identifier: BSD-2-Clause
#
# ./dev ci: the jobs of CI, and the files that select each job.
#
#   ./dev ci select -base origin/main     the jobs that the changes select
#   ./dev ci why src/vm.zig               the jobs of one file, and why
#   ./dev ci graph                        the size of each root, the deep files
#   ./dev ci reach src/wasm.zig           each file that a root reaches
#
# The table JOBS below has one entry for each job of ci.yml: its names in
# ci.yml, its Zig roots, and its globs. The paths of a job are its globs
# and each file that one of its roots reaches through @import and
# @embedFile. The tool reads those lines from the source: it needs no
# build.
#
# A changed file selects jobs by these rules, in this order:
#
# 1. A deep file selects each job. A file is deep when it is in DEEP, or
#    when more than 60% of the roots reach it (the core of the
#    interpreter).
# 2. A quiet file selects no job: text for people, plans, and the files
#    of other workflows.
# 3. A file in the paths of a job selects that job.
# 4. A file in no path selects each job. So a path that the table
#    forgets makes CI run more, never less.
#
# A pull request runs each job whose paths changed, no more and no less.
# A push to main skips a job with `pr_only`, because a bigger job of main
# tests the same.
#
# A glob is a path pattern. "*" and "?" stay inside one folder, "**"
# crosses folders, and "**/" also matches no folder.

dev::command ci "The jobs of CI, and the files that select each job."

namespace eval dev::ci {
    # The named modules of build.zig: @import("NAME") -> the file.
    variable named {
        ztcl        src/ztcl.zig
        runner      src/cli/main.zig
        h2          src/h2/conn.zig
        tls_h2      src/tls/h2.zig
        aio         src/aio/aio.zig
        async       src/wasi/async.zig
        p3          src/wasi/p3.zig
        macho       src/cli/macho.zig
        json_index  src/json/index.zig
        json_x86    src/crypto/x86_json.zig
        b64_simd    src/crypto/b64_simd.zig
        bootconf    src/image/bootconf.zig
        cmdline     src/image/cmdline.zig
    }

    # The files that select each job: the build, CI, and this tool.
    variable deep {
        build.zig build.zig.zon .github/workflows/** .github/actions/**
        dev dev.cmd tools/dev.tcl tools/dev/lib.tcl tools/dev/ci.tcl
    }
    # A Zig file that more than this share of the roots reach is deep.
    variable deepShare 0.6

    # The files that select no job: text for people, and the files of
    # other workflows.
    variable quiet {
        LICENSE licenses/** .gitignore .gitattributes .mcp.json
        AGENTS.md CLAUDE.md PROCESS.md WRITING.md DISCUSSIONS.md
        .github/ISSUE_TEMPLATE/** .github/DISCUSSION_TEMPLATE/**
        docs/dev/** specs/** ci/runner/** bench/** tools/bench*
        tools/vm-guest/** tools/vm-image-verify/**
    }

    # The groups of globs that several jobs share.
    variable docs {
        docs/** *.md changes/** examples/** src/shell/reference.txt
        tools/changelog.py tools/build-docs.py tools/docs-requirements.txt
        tools/compat-md.py tools/compat-chart.py tools/suite-md.py
        tools/suite-table.py tools/doc-* tools/ref* tools/cli-doc.tcl
        tools/wit-doc.tcl tools/observe-tui.tcl tools/docs-live.mjs
        tools/site-* tests/site.sh tests/targets.sh
    }
    variable web {
        web/** npm/** wit/** enclave/** examples/web/** tests/web/**
        tools/wasm* tools/web*
    }
    variable nativeTests {
        tests/** tools/*.sh tools/*.tcl tools/*.py src/**/*.tcl packaging/**
    }
    variable runner src/cli/main.zig

    # The jobs, in the order of the output. The key is the output of the
    # job `changes` of ci.yml: needs.changes.outputs.KEY.
    variable jobs [dict create]
    proc job {key names roots globs {flags {}}} {
        variable jobs
        dict set jobs $key [dict create names $names roots $roots globs $globs \
            pr_only [expr {"pr_only" in $flags}]]
    }

    job quick "Quick check (format, build, unit tests)" \
        [list $runner src/ztcl.zig src/shell_tests.zig src/capi.zig] \
        {src/**/*.zig tools/**/*.zig tests/**} \
        pr_only
    job docs "docs (the site, the reference checks)" \
        [list $runner src/wasm.zig src/wasm_shell.zig] \
        [concat $docs $web tools/*.tcl]
    job code "Check targets, iOS library" \
        [list $runner src/ztcl.zig src/capi.zig src/libztcl.zig] \
        {src/**/*.zig packaging/** tests/targets.sh}
    job test "Test, ztcl build, Android, Size cliffs" \
        [list $runner src/ztcl.zig src/shell_tests.zig src/capi.zig tools/boot/ztinit.zig] \
        [concat src/**/*.zig $nativeTests tools/size-* tools/sqlite-* tools/tls-* tools/fetch-*]
    job doc_examples "Doc examples" \
        [list $runner] \
        [concat $docs tools/*.tcl tools/*.py]
    job native "JIT (ubuntu-24.04-arm), unit tests" \
        [list $runner src/ztcl.zig src/shell_tests.zig] \
        {tests/jit/** tools/jit-*}
    job jit "JIT (ubuntu-24.04-arm), differential test and fuzzer" \
        {src/jit.zig tools/jit-fuzz.zig} \
        {src/jit/** src/vm.zig tests/jit/** tools/jit-*}
    job suite "Tcl 8.6.16 suite" \
        [list $runner tools/suite_cmds.zig] \
        {tools/suite* tests/tcl/**}
    job cext "C packages (Linux, macOS)" \
        {src/libztcl.zig src/tclstub.zig src/cext_stubs.zig} \
        {src/cext/** tests/cext/** tests/libztcl/** tools/cext/** tools/libztcl/** packaging/libztcl/**}
    job cext_wasm "C packages (WebAssembly)" \
        {src/cext_stubs.zig src/wasm.zig} \
        {src/cext/** tests/cext/** tools/cext/**}
    job wasm "WebAssembly" \
        {src/wasm.zig src/wasm_shell.zig src/enclave_core.zig} \
        $web
    job wasm_compile "WebAssembly, compiled procs and point procs" \
        {src/wasm.zig src/point_rt.zig tools/point-wasm-ref.zig tools/point-rt-ref.zig} \
        {src/wasm_aot/** tests/point/** tools/point* tools/wasm-aot*}
    job wasi "WASI, Device examples" \
        [list $runner src/cli/wasi_run.zig src/wasi/p3.zig] \
        {src/wasi/** wit/** tests/wasi* tools/wasi* tools/witgen/** examples/wasm/** tests/device-examples.sh}
    job wasm_engine "wasm engine" \
        [list $runner src/wasm_spec.zig src/wasm_fuzz.zig] \
        {src/wasmrt/** tests/wasm/** tests/wasm-spec.sh tools/cext/**}

    # The caches: file -> its imports; root -> {file -> the file that
    # imports it}, which is also the set of the files that the root reaches.
    variable importsOf [dict create]
    variable reachOf [dict create]
}

# ---- The graph of imports --------------------------------------------

# A relative path with each "." and ".." taken out.
proc dev::ci::normpath {path} {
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
proc dev::ci::imports {file} {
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

# Each file that a root reaches, as a dict: file -> the file that
# imports it (the root maps to itself). A walk of the dict gives the
# chain of imports from the root to a file.
proc dev::ci::reach {root} {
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
proc dev::ci::chain {root file} {
    set from [reach $root]
    set path [list $file]
    while {$file ne $root} {
        set file [dict get $from $file]
        set path [linsert $path 0 $file]
    }
    join $path " > "
}

# The roots of all jobs, each one time.
proc dev::ci::roots {} {
    variable jobs
    set roots {}
    dict for {key job} $jobs {
        foreach r [dict get $job roots] {
            if {$r ni $roots} {lappend roots $r}
        }
    }
    return $roots
}

# The deep Zig files: those that more than deepShare of the roots reach.
proc dev::ci::deepFiles {} {
    variable deepShare
    set roots [roots]
    set count [dict create]
    foreach r $roots {
        foreach f [dict keys [reach $r]] {dict incr count $f}
    }
    set limit [expr {$deepShare * [llength $roots]}]
    dict filter $count script {f n} {expr {$n > $limit}}
}

# ---- The rules ---------------------------------------------------------

# The regular expression of a glob, anchored at both ends.
proc dev::ci::globRe {glob} {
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
proc dev::ci::matchGlob {globs file} {
    foreach g $globs {
        if {[regexp [globRe $g] $file]} {return $g}
    }
    return ""
}

# The jobs that one file selects, as a dict: job -> the reason.
proc dev::ci::jobsOf {file deepFiles} {
    variable jobs
    variable deep
    variable quiet
    set all [dict keys $jobs]
    if {[set g [matchGlob $deep $file]] ne ""} {
        return [dict create {*}[concat {*}[lmap k $all {list $k "deep ($g)"}]]]
    }
    if {[dict exists $deepFiles $file]} {
        return [dict create {*}[concat {*}[lmap k $all {list $k "deep (most roots reach it)"}]]]
    }
    if {[matchGlob $quiet $file] ne ""} {
        return [dict create]
    }
    set why [dict create]
    dict for {key job} $jobs {
        foreach root [dict get $job roots] {
            if {[dict exists [reach $root] $file]} {
                dict set why $key [chain $root $file]
                break
            }
        }
        if {![dict exists $why $key] && [set g [matchGlob [dict get $job globs] $file]] ne ""} {
            dict set why $key "glob $g"
        }
    }
    if {[dict size $why] == 0} {
        return [dict create {*}[concat {*}[lmap k $all {list $k "in no path"}]]]
    }
    return $why
}

# The changed files: the diff from BASE to HEAD, or the lines of stdin.
# An empty result with a reason means: run each job.
proc dev::ci::changedFiles {base} {
    if {$base eq ""} {
        return [list [lsearch -all -inline -not [split [::read stdin] \n] {}] ""]
    }
    if {[catch {dev::git cat-file -e $base^{commit}}]} {
        return [list {} "no commit $base"]
    }
    return [list [split [dev::git diff --name-only $base HEAD] \n] ""]
}

# ---- The subcommands -------------------------------------------------

dev::sub ci select {
    Print the jobs of CI that the changed files select: one line for each
    job, with "run" and the file that selected it, or "skip". The changed
    files are the diff from -base to HEAD, else the lines of stdin.
} {
    -base   ""   "the commit to compare HEAD with"
    -full   flag "select each job (the schedule, a full run by hand)"
    -pr     flag "the run is a pull request: no job skips for pr_only"
    -github ""   "also write KEY=true or KEY=false for each job to this file"
} {
    set reason [expr {$full ? "full run" : ""}]
    set files {}
    if {!$full} {
        lassign [dev::ci::changedFiles $base] files reason
        if {$reason ne ""} {puts "Each job runs: $reason."}
    }
    set deepFiles [dev::ci::deepFiles]
    set why [dict create]
    foreach file $files {
        dict for {key r} [dev::ci::jobsOf $file $deepFiles] {
            if {![dict exists $why $key]} {dict set why $key "$file: $r"}
        }
    }
    set lines {}
    dict for {key job} $::dev::ci::jobs {
        if {$reason ne ""} {
            set run 1
            set state "run   $reason"
        } elseif {![dict exists $why $key]} {
            set run 0
            set state "skip  (no change in its paths)"
        } elseif {!$pr && [dict get $job pr_only]} {
            set run 0
            set state "skip  (pull requests only)"
        } else {
            set run 1
            set state "run   [dict get $why $key]"
        }
        puts [format "%-13s %s" $key $state]
        lappend lines "$key=[expr {$run ? "true" : "false"}]"
    }
    if {$github ne ""} {
        dev::write $github [join $lines \n]\n -append
    }
}

dev::sub ci why {
    Print the jobs that one file selects, and the reason for each job: the
    chain of imports from a root of the job, or the glob that matches.
} {
    file "" "a path from the root of the tree, such as src/vm.zig"
} {
    set why [dev::ci::jobsOf $file [dev::ci::deepFiles]]
    if {[dict size $why] == 0} {
        puts "$file selects no job (QUIET)."
        return
    }
    dict for {key r} $why {
        puts [format "%-13s %s" $key $r]
    }
}

dev::sub ci graph {
    Print the number of files that each root reaches, and the deep files:
    the files that each change of them runs each job.
} {} {
    set roots [dev::ci::roots]
    foreach r $roots {
        puts [format "%5d %s" [dict size [dev::ci::reach $r]] $r]
    }
    set deepFiles [lsort [dict keys [dev::ci::deepFiles]]]
    puts "deep: [llength $deepFiles] files reached by more than [expr {round($::dev::ci::deepShare * 100)}]% of [llength $roots] roots"
    foreach f $deepFiles {puts "  $f"}
}

dev::sub ci reach {
    Print each file that a root reaches through @import and @embedFile.
} {
    root "" "a Zig file, such as src/wasm.zig"
} {
    foreach f [lsort [dict keys [dev::ci::reach $root]]] {puts $f}
}
