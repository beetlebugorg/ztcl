# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The plan of a run of CI (./dev check plan, docs/dev/ci-plan.md): the
# jobs of ci.yml that the changed files select, and the Zig steps that
# the build jobs compile for them.
#
# The areas of the changed files (areas.tcl) turn on keys. Each job of
# the table below has parts: a key, and the builds that the part needs.
# A job runs when one of its keys is on. A build is
#
#   PLATFORM CONFIG {STEP ...}
#
# CONFIG names the options of one `zig build` (the table configs). The
# build job of the platform (build-linux, build-macos in ci.yml) runs one
# `zig build` for each config that a job of the run needs. It compiles
# each step of the list, and its Zig cache goes to the jobs as an
# artifact. A job then runs its own `zig build STEP` commands on that
# cache, and they only run the tests and the tools.
#
# A push to main compiles each step of each config, so the cache that it
# saves serves each later pull request with the same build inputs.

namespace eval dev::check {
    # The options of each config of a build. Each config has a Zig cache
    # of its own, so a job downloads only what it runs: web has the
    # WebAssembly libraries, and rt the runtimes of ztcl build.
    variable configs {
        debug    {}
        dtest    {}
        prt      {}
        fz       {}
        web      {}
        rt       {}
        safe     -Doptimize=ReleaseSafe
        fast     -Doptimize=ReleaseFast
        aot      -Daot-region
        gc       -Dgc-precise=true
        nojit    -Djit=false
        cext     -Dcext=true
        cwasm    -Dcext-wasm=true
        wasi     -Dtarget=wasm32-wasi
        sync     -Dwasi-lift=sync
        callback -Dwasi-lift=callback
    }
    # The steps that run a test or a tool, or need a program that the
    # build job does not have (wasm-tools for the WASI components). The
    # build job gives them to the step compile (build.zig), which
    # compiles them and runs no test.
    variable runSteps {
        test run jit-probe jit-fuzz markdown-spec markdown-fuzz proc-fuzz html-test html-fuzz html-bench
        x509-fuzz virtio-fuzz dns-fuzz tls-wycheproof tls-x509-test
        image-sample point-wasm-fuzz wasm-spec wasm-fuzz witgen
        test-cext-native wasi-spike wasi-bindings wasi-component
    }
    # The build job of each config: the configs of one group build in one
    # job, one `zig build` after the other, with one Zig cache. A group
    # shares the work of a config with the next one (the tools of the
    # build, the packages, and the code of the same mode), and each build
    # job has a fixed cost: the checkout, Zig, and the upload. A long
    # compile has a group of its own, so that the jobs that do not use it
    # do not wait for it: the runner of the Tcl suite (safe), the release
    # runner (fast), the runtime of point procs (prt: two ReleaseFast
    # programs), the fuzzers of the full run (fz: some are release
    # builds), and the runners with the AOT region and C packages. On
    # macOS each config is in one group.
    variable groups {
        debug native  aot aot  cext cext  prt point  fz fuzz
        dtest utest  gc gc  nojit nojit
        safe safe  fast fast
        web wasm  cwasm cwasm  wasi wasi  sync wasi  callback wasi
        rt rt
    }
    # The build jobs of Linux in ci.yml, one for each group, so that a job
    # starts when the groups that it needs are built. The unit tests of
    # the three builds compile in their own jobs, at the same time as the
    # runner. dtest is the debug build with only the unit tests.
    variable linuxGroups {native utest gc nojit safe fast point aot cext fuzz wasm cwasm wasi rt}
    # job -> {key -> builds}, in the order of ci.yml. A fuzzer runs only
    # in the full run of each night, so its build has the key full.
    variable jobs [dict create]
    # job -> the names of the jobs of the CI before the plan that ran its
    # checks (for ./dev check prove).
    variable oldNames [dict create]
}

# Declares a job of ci.yml: its parts, and the old jobs that it replaces.
proc dev::check::job {name parts {old {}}} {
    variable jobs
    variable oldNames
    dict set jobs $name $parts
    dict set oldNames $name $old
}

namespace eval dev::check {
    job modmap         {test {}} {{Module map}}
    job check-targets  {code {}} {{Check targets (Linux)}}
    job test           {test {linux debug {install run} linux dtest test linux gc test linux nojit test}} {{Quick check} {Test (ubuntu-latest)}}
    job cli            {test {linux debug {install image-sample ztinit}} jit {linux aot install}
                        markdown {linux debug markdown-spec}
                        full {linux fz markdown-fuzz}} {{Test (ubuntu-latest)}}
    job fuzz           {full {linux fz {proc-fuzz x509-fuzz virtio-fuzz dns-fuzz}}
                        tls {linux safe {tls-wycheproof tls-x509-test} linux debug {install tls-interop}}} {{Test (ubuntu-latest)}}
    job sqlite         {sqlite {linux debug install}} {}
    job html           {html {}} {}
    job doc-examples   {doc_examples {linux debug install}} {{Doc examples 0} {Doc examples 1}}
    job docs           {docs {linux debug install} test {linux debug install}} {docs}
    job site           {site {linux debug install linux safe install linux web {wasm wasm-threads wasm-shell wasm-host}}
                        docs {linux debug install linux safe install linux web {wasm wasm-threads wasm-shell wasm-host}}
                        pages {linux debug install linux safe install linux web {wasm wasm-threads wasm-shell wasm-host}}} {docs}
    job site-chrome    {pages {linux debug install linux safe install linux web {wasm wasm-threads wasm-shell wasm-host}}} {}
    job cext           {cext {linux cext {install test-cext-native libztcl}}} {{C packages (Linux)}}
    job cext-macos     {cext {macos cext {install test-cext-native} macos web cext-stubs}} {{C packages (macOS)}}
    job cext-wasm      {cext_wasm {linux debug install linux cwasm {cext-stubs wasm-host}}} {{C packages (WebAssembly)}}
    job build-native   {test {linux debug install linux rt runtimes}} {{ztcl build (ubuntu-latest)}}
    job android        {code {}} {{Android cross-build (Linux)}}
    job ios            {code {macos debug install}} {{iOS library (macos-latest)}}
    job jit-macos      {full {macos safe {install suite-runner jit-probe} macos debug jit-fuzz}} {{JIT (macos-latest)}}
    job jit-arm64-linux {native {}} {{JIT (ubuntu-24.04-arm)}}
    job suite          {suite {linux safe install}} {{Tcl 8.6.16 suite}}
    job wasm           {wasm {linux web {wasm wasm-shell wasm-host enclave-core wasm-threads} linux debug install}} {WebAssembly}
    job wasm-aot       {wasm_compile {linux debug install linux web {wasm wasm-aot}} full {linux fz jit-fuzz}} {{WebAssembly, compiled procs}}
    job wasm-point     {wasm_compile {linux debug install linux prt point-rt linux web wasm-simd} full {linux fz point-wasm-fuzz}} {{WebAssembly, point procs}}
    job wasm-point-macos {wasm_compile {macos debug {install point-rt} macos web wasm-simd} full {macos debug point-wasm-fuzz}} {{WebAssembly, point procs (macOS)}}
    job wasi           {wasi {linux wasi install linux debug {install witgen} linux web {wasi-bindings wasi-component}
                              linux sync wasi-spike linux callback wasi-spike}} {WASI}
    job size-cliffs    {full {linux fast install linux debug install}} {{Size cliffs}}
    job device-examples {wasi {linux debug install}} {{Device examples}}
    job wasm-engine    {wasm_engine {linux debug {install wasm-spec} linux web cext-stubs} full {linux fz wasm-fuzz}} {{wasm engine}}
    job suite-full     {full {linux safe suite-runner linux debug install}} {{Tcl 8.6.16 suite, all files}}
    job suite-9        {full {linux debug install linux safe suite-runner}} {{Tcl 9.1.0 suite}}
    job test-full      {full {}} {}
    job build-native-full {full {}} {}
}

# The keys that the selected areas turn on: key -> 1. The key full is on
# only in a full run.
proc dev::check::keysOf {selected full} {
    variable areas
    set on [dict create]
    dict for {a v} $areas {
        if {$full || [dict exists $selected $a]} {
            foreach k [dict get $v ci] {dict set on $k 1}
        }
    }
    if {$full} {dict set on full 1}
    return $on
}

# Each key of the table, in order.
proc dev::check::allKeys {} {
    variable areas
    variable jobs
    set keys {}
    dict for {a v} $areas {lappend keys {*}[dict get $v ci]}
    dict for {j parts} $jobs {lappend keys {*}[dict keys $parts]}
    lsort -unique $keys
}

# The jobs that the keys run.
proc dev::check::jobsOf {on} {
    variable jobs
    set out {}
    dict for {j parts} $jobs {
        foreach k [dict keys $parts] {
            if {[dict exists $on $k]} {lappend out $j; break}
        }
    }
    return $out
}

# The builds of the keys: platform -> config -> the list of steps. With
# all 1, the builds of each part of each job.
proc dev::check::buildsOf {on {all 0}} {
    variable jobs
    set out [dict create]
    dict for {j parts} $jobs {
        dict for {k builds} $parts {
            if {!$all && ![dict exists $on $k]} continue
            foreach {platform config steps} $builds {
                set have [expr {[dict exists $out $platform $config] ? [dict get $out $platform $config] : {}}]
                foreach s $steps {if {$s ni $have} {lappend have $s}}
                dict set out $platform $config $have
            }
        }
    }
    return $out
}

# The arguments of the `zig build` of one config: its options, the steps
# that install, and the step compile for the steps that run.
proc dev::check::buildArgs {config steps} {
    variable configs
    variable runSteps
    set plain {}
    set compile {}
    foreach s $steps {
        if {$s in $runSteps} {lappend compile -Dcompile=$s} else {lappend plain $s}
    }
    if {[llength $compile]} {lappend plain compile {*}$compile}
    concat [dict get $configs $config] $plain
}

# The matrix of the build job of a platform, as JSON: one object for
# each config, with its arguments of zig build.
proc dev::check::groupOf {platform config} {
    variable groups
    expr {$platform eq "macos" ? "all" : [dict get $groups $config]}
}

# The matrix of the build job of a platform, as JSON: one object for
# each group, with the arguments of each of its `zig build` commands,
# joined with ";".
proc dev::check::matrixJson {builds platform} {
    if {![dict exists $builds $platform]} {return {[]}}
    set byGroup [dict create]
    dict for {config steps} [dict get $builds $platform] {
        dict lappend byGroup [groupOf $platform $config] [buildArgs $config $steps]
    }
    set items {}
    dict for {group args} $byGroup {
        lappend items "{\"group\":\"$group\",\"args\":\"[join $args {;}]\"}"
    }
    return "\[[join $items ,]\]"
}

# The files of the build: build.zig, build.zig.zon, each file of src/,
# each file that a Zig root of build.zig reaches, and each other path of
# b.path in build.zig. The cache of a build is valid for the hash of
# these files.
proc dev::check::buildInputs {} {
    set files [dict create build.zig 1 build.zig.zon 1]
    foreach f [split [dev::git ls-files src] \n] {dict set files $f 1}
    foreach {- p} [regexp -all -inline {b\.path\("([^"]+)"\)} [dev::read [dev::path build.zig]]] {
        if {$p in {. ""}} continue
        if {[string match *.zig $p]} {
            foreach f [dict keys [dev::paths::reach $p]] {dict set files $f 1}
        } else {
            foreach f [split [dev::git ls-files -- $p] \n] {if {$f ne ""} {dict set files $f 1}}
        }
    }
    lsort [dict keys $files]
}

# The hash of the build inputs at HEAD: the git hash of the list of the
# blobs of the files.
proc dev::check::inputsHash {} {
    # One list of each file, filtered here: on Windows the paths are longer
    # than a command line can be. The lines keep the order of git.
    set want [dict create]
    foreach f [buildInputs] { dict set want $f 1 }
    set lines {}
    foreach line [split [dev::git ls-files -s] \n] {
        if {[dict exists $want [lindex [split $line \t] 1]]} { lappend lines $line }
    }
    set list [join $lines \n]
    set f [open |[list git -C [dev::path] hash-object --stdin] r+]
    # The bytes of the list, with \n: a pipe of Windows writes \r\n, and the
    # hash of each system must be the same for the store of builds.
    fconfigure $f -translation lf
    puts -nonewline $f $list
    chan close $f write
    set hash [string trim [read $f]]
    close $f
    string range $hash 0 15
}

dev::sub check plan {
    For the job `plan` of ci.yml: print the areas, the keys, the jobs,
    and the builds that the changes since -base select, and write the
    outputs of the job to -github: KEY=true or false for each key,
    inputs (the hash of the build inputs), and build_linux and
    build_macos (the matrix of each build job, as JSON).
} {
    -base   ""   "the commit to compare HEAD with; none runs each area"
    -files  ""   "a file with the changed paths, one on each line, in place of -base"
    -full   flag "select each area and the key full (the schedule, a full run by hand)"
    -main   flag "a push to main: build each step of each config needed, for the cache"
    -github ""   "the file of the outputs of the job"
} {
    if {$full || ($base eq "" && $files eq "")} {
        set selected [dict map {a v} $::dev::check::areas {string cat "full run"}]
        set full 1
    } elseif {$files ne ""} {
        set selected [dev::check::filesAreas [split [dev::read $files] \n]]
    } else {
        set selected [dev::check::changedAreas $base]
    }
    dict for {a v} $::dev::check::areas {
        puts [format "area  %-9s %s" $a [expr {[dict exists $selected $a] ? "run   [dict get $selected $a]" : "skip"}]]
    }
    set on [dev::check::keysOf $selected $full]
    set run [dev::check::jobsOf $on]
    puts "jobs  [join $run { }]"
    # The builds: on main, each step of each config that a job of the
    # run needs, so the saved cache has them all.
    set builds [dev::check::buildsOf $on]
    if {$main} {
        set every [dev::check::buildsOf $on 1]
        dict for {platform cfgs} $builds {
            dict for {config steps} $cfgs {
                dict set builds $platform $config [dict get $every $platform $config]
            }
        }
    }
    dict for {platform cfgs} $builds {
        dict for {config steps} $cfgs {
            puts [format "build %-6s %-8s %-8s zig build %s" $platform [dev::check::groupOf $platform $config] $config [dev::check::buildArgs $config $steps]]
        }
    }
    set hash [dev::check::inputsHash]
    puts "inputs $hash"
    if {$github ne ""} {
        set lines {}
        foreach k [dev::check::allKeys] {
            lappend lines "$k=[expr {[dict exists $on $k] ? "true" : "false"}]"
        }
        # The configs of each job: cfg_JOB, for the action use-build.
        dict for {j parts} $::dev::check::jobs {
            set cfgs {}
            dict for {k b} $parts {
                if {![dict exists $on $k]} continue
                foreach {platform config steps} $b {
                    set g [dev::check::groupOf $platform $config]
                    if {$g ni $cfgs} {lappend cfgs $g}
                }
            }
            lappend lines "cfg_[string map {- _} $j]=[join $cfgs { }]"
        }
        lappend lines "inputs=$hash"
        lappend lines "build_linux=[dev::check::matrixJson $builds linux]"
        lappend lines "build_macos=[dev::check::matrixJson $builds macos]"
        # The arguments of each build job of Linux: one `zig build` for
        # each config, split by `;`. Empty: the job does not run.
        set byGroup [dict create]
        if {[dict exists $builds linux]} {
            dict for {config steps} [dict get $builds linux] {
                dict lappend byGroup [dev::check::groupOf linux $config] [dev::check::buildArgs $config $steps]
            }
        }
        foreach g $::dev::check::linuxGroups {
            lappend lines "bl_$g=[expr {[dict exists $byGroup $g] ? [join [dict get $byGroup $g] {;}] : {}}]"
        }
        dev::write $github [join $lines \n]\n a
    }
}

dev::sub check prove {
    Compare the plan with the runs of CI of the last merged pull
    requests, with gh. For each one it prints the jobs that ran, the jobs
    of the plan, the runner time of the old jobs that the plan leaves
    out, and the time of the compile steps (`zig build` alone) in the old
    jobs that the plan keeps: the build job does that work once. It
    prints a Markdown table.
} {
    -n    30                  "the count of pull requests"
    -repo beetlebugorg/ztcl   "the repository"
} {
    set rows [split [string trim [::exec gh pr list -R $repo --state merged -L $n --json number,headRefOid,files \
        --jq {.[] | [.number, .headRefOid, (.files | length), ([.files[].path] | join(" "))] | @tsv}]] \n]
    puts "| PR | Files | Jobs before | Jobs of the plan | Runner time before | Left-out jobs | Compile steps in kept jobs |"
    puts "|---|---|---|---|---|---|---|"
    set sum [dict create before 0 out 0 compile 0]
    foreach row $rows {
        lassign [split $row \t] pr sha count paths
        set selected [dev::check::filesAreas [split $paths " "]]
        set on [dev::check::keysOf $selected 0]
        set run [dev::check::jobsOf $on]
        # The old jobs that the plan still runs.
        set keep {changes {Linux ok}}
        foreach j $run {lappend keep {*}[dict get $::dev::check::oldNames $j]}
        set id [::exec gh run list -R $repo -w ci.yml -c $sha --json databaseId,event,status \
            --jq {[.[] | select(.event == "pull_request" and .status == "completed")][0].databaseId // ""}]
        set shown [expr {[llength $run] <= 4 ? "[llength $run]: [join $run {, }]" : [llength $run]}]
        if {$id eq ""} {
            puts "| #$pr | $count | no run | $shown | | | |"
            continue
        }
        set jobs [split [string trim [::exec gh run view $id -R $repo --json jobs --jq {
            def secs: ((.completedAt | fromdate) - (.startedAt | fromdate));
            .jobs[] | select(.conclusion != "skipped" and .startedAt != null and .completedAt != null)
            | [.name, secs, ([.steps[] | select(.startedAt != null and .completedAt != null
                and (.name | test("^Run zig build( |$)|^Build the stub library|^Build the runtimes$"))) | secs] | add // 0)]
            | @tsv}]] \n]
        set before 0
        set out 0
        set compile 0
        set ran 0
        foreach j $jobs {
            lassign [split $j \t] name secs build
            if {$secs < 0} {set secs 0}
            incr ran
            incr before $secs
            if {$name ni $keep} {
                incr out $secs
            } else {
                incr compile $build
            }
        }
        dict incr sum before $before
        dict incr sum out $out
        dict incr sum compile $compile
        set more [expr {$count >= 100 ? "100+" : $count}]
        puts "| #$pr | $more | $ran | $shown | $before s | $out s | $compile s |"
    }
    set b [dict get $sum before]
    set o [dict get $sum out]
    set c [dict get $sum compile]
    puts ""
    puts "Total: $b s before. The plan leaves out jobs of $o s ([expr {$b ? 100 * $o / $b : 0}]%). The kept jobs have $c s of compile steps ([expr {$b ? 100 * $c / $b : 0}]%)."
}
