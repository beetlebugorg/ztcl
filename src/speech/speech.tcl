# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#
# The Tcl part of ztcl::speech: the catalog of models, the cache folder,
# the download of a model (fetch), the copy of a folder into the cache
# (import), `load` of a name of the catalog or of the cache, and the
# one-line calls `transcribe` and `listen` on a model that loads once.
#
# - The catalog pins each model to a commit of its repository on
#   Hugging Face, and gives the size and the SHA-256 of each file.
# - fetch reads each file with a small HTTP/1.1 client on
#   `ztcl::tls socket`: GET, the redirects of the CDN, Content-Length,
#   and a Range request to go on with a part file. Each file goes to
#   NAME.part, then gets its size and SHA-256 checked, then gets its
#   name. So a file of the cache is always whole.
# - The cache folder is `speech` in the data folder of `ztcl::appdata
#   ztcl`, or the folder of `cache DIR`.

namespace eval ::ztcl::speech {
    namespace export load families models fetch import cache transcribe listen
    namespace ensemble create
    namespace eval _ {}
    variable cacheDir ""

    # NAME {family F parameters N license L repo R rev C files {PATH {SIZE SHA256} ...}}
    variable catalog {
        cohere-transcribe-2.0-nano {
            family cohere_asr_v2 parameters 456018847 license Apache-2.0
            repo CohereLabs/cohere-transcribe-2.0-nano
            rev 5c711e69110b7a9759876fe2e1ad4d831ab7bdc8
            files {
                config.json {1936 257e3681520efc671c34dc065cb04efdb93cb0688ace7654ea2662e5ee506d95}
                tokenizer.json {1816684 e1d0e811976d86979b8d4320d26b52c626b45588b1d9bb39846613bdb054fee5}
                alignment_tokenizer/tokenizer.json {1639617 f8cc0473d6eddf38289a2084c3a12bbf211911ff95819fe5f3ee43c113bb1587}
                model.safetensors {912147414 4b59b6cec716eb988ac7e2e519293d42c5ddd6c615f58914849508f6d2bedc14}
            }
        }
        whisper-tiny {
            family whisper parameters 37760640 license Apache-2.0
            repo openai/whisper-tiny
            rev 169d4a4341b33bc18d8881c4b69c2e104e1cc0af
            files {
                config.json {1983 ffdccec4f3211f4c63310f2b7098f309fe70f3952cedc5e4d11e43f5b2379b98}
                tokenizer.json {2480466 27fc476bfe7f17299480be2273fc0608e4d5a99aba2ab5dec5374b4482d1a566}
                model.safetensors {151061672 7ebd0e69e78190ffe1438491fa05cc1f5c1aa3a4c4db3bc1723adbb551ea2395}
            }
        }
        whisper-base {
            family whisper parameters 72593920 license Apache-2.0
            repo openai/whisper-base
            rev e37978b90ca9030d5170a5c07aadb050351a65bb
            files {
                config.json {1983 a153c53883a6799b6f056b4a8d1a515c9926d03994682ba88a7616618d7da0c1}
                tokenizer.json {2480466 27fc476bfe7f17299480be2273fc0608e4d5a99aba2ab5dec5374b4482d1a566}
                model.safetensors {290403936 07cadb9f25677c8d50df603e66a98fbd842cce45047139baeb16e6219a1e807b}
            }
        }
        whisper-small {
            family whisper parameters 241734912 license Apache-2.0
            repo openai/whisper-small
            rev 973afd24965f72e36ca33b3055d56a652f456b4d
            files {
                config.json {1967 e6a2b489da1b5aed65a8eb8d1e7466fa867ad5643a8bc138ba708bd56b2875c4}
                tokenizer.json {2480466 27fc476bfe7f17299480be2273fc0608e4d5a99aba2ab5dec5374b4482d1a566}
                model.safetensors {966995080 1d7734884874f1a1513ed9aa760a4f8e97aaa02fd6d93a3a85d27b2ae9ca596b}
            }
        }
    }
}

# The default model of the platform: the smaller Whisper base on a
# phone, Cohere Transcribe 2 nano elsewhere.
proc ::ztcl::speech::_::default {} {
    if {$::tcl_platform(os) in {Android iOS}} { return whisper-base }
    return cohere-transcribe-2.0-nano
}

proc ::ztcl::speech::cache {args} {
    variable cacheDir
    if {[llength $args] > 1} {
        return -code error -errorcode {TCL WRONGARGS} {wrong # args: should be "ztcl::speech cache ?dir?"}
    }
    if {[llength $args] == 1} {
        set cacheDir [lindex $args 0]
        return $cacheDir
    }
    if {$cacheDir eq ""} {
        set cacheDir [file join [ztcl::appdata ztcl] speech]
    }
    return $cacheDir
}

# True when each file of the catalog entry E is in DIR with its size.
proc ::ztcl::speech::_::whole {dir e} {
    dict for {f info} [dict get $e files] {
        set p [file join $dir $f]
        if {![file isfile $p] || [file size $p] != [lindex $info 0]} { return 0 }
    }
    return 1
}

proc ::ztcl::speech::models {} {
    variable catalog
    set out {}
    set def [_::default]
    set cache [cache]
    dict for {name e} $catalog {
        set bytes 0
        dict for {f info} [dict get $e files] { incr bytes [lindex $info 0] }
        lappend out [dict create name $name family [dict get $e family] \
            parameters [dict get $e parameters] bytes $bytes \
            license [dict get $e license] \
            source https://huggingface.co/[dict get $e repo] \
            cached [_::whole [file join $cache $name] $e] \
            default [expr {$name eq $def}]]
    }
    # The folders of `import` that are not in the catalog.
    if {[file isdirectory $cache]} {
        foreach d [lsort [glob -nocomplain -types d -directory $cache *]] {
            set name [file tail $d]
            if {[dict exists $catalog $name] || ![file isfile [file join $d config.json]]} continue
            lappend out [dict create name $name family {} parameters {} bytes {} \
                license {} source $d cached 1 default 0]
        }
    }
    return $out
}

# One GET of URL into the file OUT, from byte FROM. Gives the list
# {STATUS LOCATION}. With status 200 or 206, it copies the body and runs
# PROGRESS with the count of bytes.
proc ::ztcl::speech::_::get {url out from progress} {
    if {![regexp {^https://([^/:]+)(?::(\d+))?(/.*)?$} $url -> host port path]} {
        return -code error -errorcode {ZTCL SPEECH URL} "ztcl::speech fetch: the URL \"$url\" is not https"
    }
    if {$port eq ""} { set port 443 }
    package require ztcl::tls
    if {$path eq ""} { set path / }
    set s [ztcl::tls socket -servername $host $host $port]
    try {
        fconfigure $s -translation binary -buffersize 1048576
        set req "GET $path HTTP/1.1\r\nHost: $host\r\nUser-Agent: ztcl-speech\r\nAccept: */*\r\nAccept-Encoding: identity\r\nConnection: close\r\n"
        if {$from > 0} { append req "Range: bytes=$from-\r\n" }
        puts -nonewline $s "$req\r\n"
        flush $s
        set status [gets $s]
        if {![regexp {^HTTP/1\.[01] (\d+)} $status -> code]} {
            return -code error -errorcode {ZTCL SPEECH HTTP} "ztcl::speech fetch: no HTTP answer from $host"
        }
        set len -1
        set loc ""
        while {[gets $s line] > 0} {
            set line [string trimright $line \r]
            if {$line eq ""} break
            if {[regexp -nocase {^content-length:\s*(\d+)} $line -> n]} { set len $n }
            if {[regexp -nocase {^location:\s*(\S+)} $line -> l]} { set loc $l }
        }
        if {$code ni {200 206}} { return [list $code $loc] }
        set f [open $out [expr {$code == 206 ? "ab" : "wb"}]]
        try {
            set done [expr {$code == 206 ? $from : 0}]
            while {$len < 0 || $done < ($code == 206 ? $from : 0) + $len} {
                set b [read $s 1048576]
                if {$b eq ""} {
                    if {[eof $s]} break
                    continue
                }
                puts -nonewline $f $b
                incr done [string length $b]
                if {$progress ne ""} { {*}$progress $done }
            }
        } finally {
            close $f
        }
        return [list $code ""]
    } finally {
        close $s
    }
}

# Downloads URL into OUT and follows at most 8 redirects.
proc ::ztcl::speech::_::download {url out progress} {
    set from [expr {[file isfile $out] ? [file size $out] : 0}]
    for {set hop 0} {$hop < 8} {incr hop} {
        lassign [get $url $out $from $progress] code loc
        switch -glob -- $code {
            200 - 206 { return }
            416 {
                # The part file is whole or wrong: start again.
                file delete $out
                set from 0
                continue
            }
            3?? {
                if {$loc eq ""} break
                if {[string match /* $loc]} {
                    regexp {^https://[^/]+} $url origin
                    set loc $origin$loc
                }
                set url $loc
            }
            default {
                return -code error -errorcode [list ZTCL SPEECH HTTP $code] \
                    "ztcl::speech fetch: HTTP status $code for $url"
            }
        }
    }
    return -code error -errorcode {ZTCL SPEECH HTTP} "ztcl::speech fetch: too many redirects for $url"
}

proc ::ztcl::speech::_::progress {cmd name file total done} {
    {*}$cmd [dict create model $name file $file done $done total $total]
}

proc ::ztcl::speech::fetch {args} {
    variable catalog
    set usage {wrong # args: should be "ztcl::speech fetch ?name? ?-progress command?"}
    set name ""
    set progress ""
    for {set i 0} {$i < [llength $args]} {incr i} {
        set a [lindex $args $i]
        if {$a eq "-progress"} {
            if {$i + 1 >= [llength $args]} { return -code error -errorcode {TCL WRONGARGS} $usage }
            set progress [lindex $args [incr i]]
        } elseif {$name eq "" && ![string match -* $a]} {
            set name $a
        } else {
            return -code error -errorcode {TCL WRONGARGS} $usage
        }
    }
    if {$name eq ""} { set name [_::default] }
    if {![dict exists $catalog $name]} {
        return -code error -errorcode [list ZTCL SPEECH MODEL $name] \
            "ztcl::speech fetch: no model \"$name\" in the catalog: must be [join [dict keys $catalog] {, }]"
    }
    set e [dict get $catalog $name]
    set dir [file join [cache] $name]
    file mkdir $dir
    dict for {f info} [dict get $e files] {
        lassign $info size sum
        set p [file join $dir $f]
        if {[file isfile $p] && [file size $p] == $size} continue
        file mkdir [file dirname $p]
        set url https://huggingface.co/[dict get $e repo]/resolve/[dict get $e rev]/$f
        set cb [expr {$progress eq "" ? "" : [list ::ztcl::speech::_::progress $progress $name $f $size]}]
        try {
            _::download $url $p.part $cb
        } trap {ZTCL SPEECH} {msg opts} {
            return -options $opts $msg
        } on error {msg} {
            return -code error -errorcode {ZTCL SPEECH OFFLINE} \
                "ztcl::speech fetch: cannot download $f of $name: $msg. A download needs the capability socket with a network policy that allows huggingface.co and *.hf.co. With no network, get the files of [dict get $e repo] at [dict get $e rev] and use ztcl::speech import"
        }
        if {[file size $p.part] != $size || [_digest $p.part] ne $sum} {
            file delete $p.part
            return -code error -errorcode {ZTCL SPEECH DIGEST} \
                "ztcl::speech fetch: the file $f of $name does not have the size and SHA-256 of the catalog"
        }
        file rename -force $p.part $p
    }
    return $dir
}

proc ::ztcl::speech::import {args} {
    variable catalog
    set usage {wrong # args: should be "ztcl::speech import path ?-name name?"}
    if {[llength $args] ni {1 3} || ([llength $args] == 3 && [lindex $args 1] ne "-name")} {
        return -code error -errorcode {TCL WRONGARGS} $usage
    }
    set src [lindex $args 0]
    set name [expr {[llength $args] == 3 ? [lindex $args 2] : [file tail [file normalize $src]]}]
    if {$name eq "" || [regexp {[/\\:]} $name] || $name in {. ..}} {
        return -code error -errorcode {ZTCL SPEECH NAME} "ztcl::speech import: the name \"$name\" is not valid"
    }
    foreach f {config.json tokenizer.json model.safetensors} {
        if {![file isfile [file join $src $f]]} {
            return -code error -errorcode {ZTCL SPEECH FILES} "ztcl::speech import: the folder \"$src\" has no $f"
        }
    }
    if {[dict exists $catalog $name]} {
        set files [dict get $catalog $name files]
    } else {
        set files {config.json {} tokenizer.json {} model.safetensors {}}
        if {[file isfile [file join $src alignment_tokenizer tokenizer.json]]} {
            dict set files alignment_tokenizer/tokenizer.json {}
        }
    }
    set dir [file join [cache] $name]
    dict for {f info} $files {
        set from [file join $src $f]
        if {[llength $info]} {
            lassign $info size sum
            if {![file isfile $from] || [file size $from] != $size || [_digest $from] ne $sum} {
                return -code error -errorcode {ZTCL SPEECH DIGEST} \
                    "ztcl::speech import: the file $f of \"$src\" does not have the size and SHA-256 of the catalog for $name"
            }
        }
    }
    dict for {f info} $files {
        set to [file join $dir $f]
        file mkdir [file dirname $to]
        file copy -force [file join $src $f] $to.part
        file rename -force $to.part $to
    }
    return $dir
}

# load PATH or NAME: a NAME of the catalog or of the cache gives the
# folder in the cache. A name of the catalog that is not in the cache
# gets a fetch first.
proc ::ztcl::speech::load {args} {
    variable catalog
    if {[llength $args] ni {1 3}} {
        return -code error -errorcode {TCL WRONGARGS} {wrong # args: should be "ztcl::speech load path ?-weights file|int8?"}
    }
    set path [lindex $args 0]
    if {[regexp {^[A-Za-z0-9][A-Za-z0-9._-]*$} $path] && ![file exists $path]} {
        set dir [file join [cache] $path]
        if {[dict exists $catalog $path]} {
            if {![_::whole $dir [dict get $catalog $path]]} { fetch $path }
            set path $dir
        } elseif {[file isfile [file join $dir config.json]]} {
            set path $dir
        }
    }
    tailcall _load $path {*}[lrange $args 1 end]
}

# The model of each name for `transcribe` and `listen`, loaded once.
# `listen` opens a stream of the model and the microphone of
# `ztcl::audio listen` at 16 kHz, and gives a command with `stop` and
# `info`.
namespace eval ::ztcl::speech::_ {
    variable loaded {}
    variable listeners
    array set listeners {}
    variable nlisten 0
}

proc ::ztcl::speech::_::model {name} {
    variable loaded
    if {$name eq ""} { set name [default] }
    if {![dict exists $loaded $name] || [info commands [dict get $loaded $name]] eq ""} {
        # int8 weights for Cohere Transcribe 2: about 2 times the speed
        # with the same text (docs/dev/speech-plan.md). Whisper keeps its
        # weights, where int8 gave no gain.
        variable ::ztcl::speech::catalog
        set w file
        if {[dict exists $catalog $name] && [dict get $catalog $name family] eq "cohere_asr_v2"} {
            set w int8
        }
        dict set loaded $name [uplevel #0 [list ::ztcl::speech::load $name -weights $w]]
    }
    return [dict get $loaded $name]
}

proc ::ztcl::speech::transcribe {args} {
    if {[llength $args] < 1} {
        return -code error -errorcode {TCL WRONGARGS} {wrong # args: should be "ztcl::speech transcribe file|-samples data ?-model name? ?option value ...?"}
    }
    # The options start after FILE, or at -samples.
    set at [expr {[lindex $args 0] eq "-samples" ? 0 : 1}]
    if {([llength $args] - $at) % 2} {
        return -code error -errorcode {TCL WRONGARGS} {wrong # args: should be "ztcl::speech transcribe file|-samples data ?-model name? ?option value ...?"}
    }
    set name ""
    set rest [lrange $args 0 [expr {$at - 1}]]
    foreach {k v} [lrange $args $at end] {
        if {$k eq "-model"} { set name $v } else { lappend rest $k $v }
    }
    tailcall [_::model $name] transcribe {*}$rest
}

proc ::ztcl::speech::listen {args} {
    variable _::nlisten
    set usage {wrong # args: should be "ztcl::speech listen ?-model name? ?-command command? ?-partial command? ?-final command? ?-language lang? ?-device name? ?-silence ms?"}
    if {[llength $args] % 2} { return -code error -errorcode {TCL WRONGARGS} $usage }
    set o [dict create -model "" -command "" -partial "" -final "" -language auto -device "" -silence ""]
    foreach {k v} $args {
        if {![dict exists $o $k]} {
            return -code error -errorcode [list TCL LOOKUP INDEX option $k] \
                "bad option \"$k\": must be [join [dict keys $o] {, }]"
        }
        dict set o $k $v
    }
    if {[info commands ::ztcl::audio] eq ""} {
        return -code error -errorcode {ZTCL SPEECH MIC} \
            "ztcl::speech listen: the microphone needs the capabilities audio and mic"
    }
    set m [_::model [dict get $o -model]]
    set id ::ztcl::speech::listen[incr _::nlisten]
    set sopts [list -rate 16000 -language [dict get $o -language] \
        -final [list ::ztcl::speech::_::heard $id final] \
        -partial [list ::ztcl::speech::_::heard $id partial]]
    if {[dict get $o -silence] ne ""} { lappend sopts -silence [dict get $o -silence] }
    # The stream command goes in the global namespace, where the event
    # loop and the callbacks find it.
    set s [uplevel #0 [list $m stream {*}$sopts]]
    set aopts [list -rate 16000 -command [list $s feed]]
    if {[dict get $o -device] ne ""} { lappend aopts -device [dict get $o -device] }
    if {[catch {ztcl::audio listen {*}$aopts} mic opts]} {
        $s close
        return -options $opts $mic
    }
    set _::listeners($id) [dict create stream $s mic $mic \
        command [dict get $o -command] partial [dict get $o -partial] final [dict get $o -final]]
    proc $id {sub} [format {::ztcl::speech::_::listener %s $sub} [list $id]]
    return $id
}

proc ::ztcl::speech::_::heard {id kind d} {
    variable listeners
    if {![info exists listeners($id)]} return
    set l $listeners($id)
    if {$kind eq "final" && [dict get $l command] ne ""} {
        uplevel #0 [linsert [dict get $l command] end [dict get $d text]]
    }
    if {[dict get $l $kind] ne ""} {
        uplevel #0 [linsert [dict get $l $kind] end $d]
    }
}

proc ::ztcl::speech::_::listener {id sub} {
    variable listeners
    switch -- $sub {
        stop {
            set l $listeners($id)
            ztcl::audio stop [dict get $l mic]
            [dict get $l stream] flush
            [dict get $l stream] close
            unset listeners($id)
            rename $id {}
            return
        }
        info { return [[dict get $listeners($id) stream] info] }
        default {
            return -code error -errorcode [list TCL LOOKUP SUBCOMMAND $sub] \
                "bad subcommand \"$sub\": must be info or stop"
        }
    }
}
