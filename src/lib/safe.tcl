# The safe package 0.10: the Safe Base of Tcl, as the manual page
# safe.n of Tcl 8.6 describes it. src/tcllib.zig has this file, and
# src/library.tcl puts its commands in auto_index.
#
# safe::interpCreate makes a safe child and gives it aliases into this
# interpreter: source, load, glob, encoding, exit, clock, and the file
# subcommands. A child sees a directory of its access path only as a
# token, $p(:N:) for the place N in the list. An alias turns the
# tokens of a path back into the real directories and checks the path
# against the access path before it reads a file. The state of a child
# is the array ::safe::S<child>.
#
# Tcl 9 adds the sync mode of auto_path, off by default:
# ::safe::setSyncMode, the option -autoPath, and ::safe::DetokPath. The
# module paths of the parent join the access path of the child. These
# follow library/safe.tcl of Tcl 9.1.0 (BSD license), InterpSetConfig
# and interpConfigure.
#
# A safe child of ztcl has a hidden source only when its parent has
# the capability channels, so the source alias reads the file here and
# evaluates the text in the child. The child
# has the small package command, which runs no ifneeded script.
# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause

package require opt 0.4.9

namespace eval ::safe {
    namespace export interpCreate interpInit interpConfigure interpDelete \
        interpAddToAccessPath interpFindInAccessPath setLogCmd
    variable Log {}
    # Tcl 9 calls the safe interpreter a child; Tcl 8.6 calls it a slave.
    variable W [expr {$::tcl_version >= 9 ? "child" : "slave"}]
    # The file subcommands that a child runs here, with ~ as a plain
    # name.
    variable FileSafe {dirname extension rootname tail}
    variable FileBad {atime attributes copy delete executable exists
        isdirectory isfile link lstat mkdir mtime nativename normalize
        owned readable readlink rename size stat tempfile type volumes
        writable}
}

# Tcl 9 adds the option -autoPath when the sync mode is off (safe.tcl
# of Tcl 9.1, Setup). Tcl 8.6 has the sync mode on and no setSyncMode.
namespace eval ::safe {variable AutoPathSync [expr {$::tcl_version >= 9 ? 0 : 1}]}

proc ::safe::Setup {} {
    variable AutoPathSync
    set ap [expr {$AutoPathSync ? "" : {{-autoPath -list {} "::auto_path for the child"}}}]
    eval [string map [list @AP@ $ap @W@ $::safe::W] {::tcl::OptKeyRegister {
        {?@W@? -name {} "name of the @W@ (optional)"}
        {-accessPath -list {} "access path for the @W@"}
        {-noStatics -boolflag "prevent loading of statically linked pkgs"}
        {-statics -boolean true "loading of statically linked pkgs"}
        {-nestedLoadOk -boolflag "allow nested loading"}
        {-nested -boolean false "nested loading"}
        {-deleteHook -script {} "delete hook"}
        @AP@
    } ::safe::interpCreate}]
    eval [string map [list @AP@ $ap @W@ $::safe::W] {::tcl::OptKeyRegister {
        {@W@ -name {} "name of the @W@"}
        {-accessPath -list {} "access path for the @W@"}
        {-noStatics -boolflag "prevent loading of statically linked pkgs"}
        {-statics -boolean true "loading of statically linked pkgs"}
        {-nestedLoadOk -boolflag "allow nested loading"}
        {-nested -boolean false "nested loading"}
        {-deleteHook -script {} "delete hook"}
        @AP@
    } ::safe::interpIC}]
}
::safe::Setup

if {$::tcl_version >= 9} {
    # Turns the sync mode of auto_path on or off, or gives it.
    proc ::safe::setSyncMode {args} {
        variable AutoPathSync
        if {[llength $args] == 0} {return $AutoPathSync}
        if {[llength $args] > 1} {
            return -code error {wrong # args: should be "safe::setSyncMode ?newValue?"}
        }
        set new [lindex $args 0]
        if {![string is boolean -strict $new]} {
            return -code error "new value must be a valid boolean"
        }
        set new [expr {!!$new}]
        if {$new != $AutoPathSync} {
            if {[info vars ::safe::S*] ne {}} {
                return -code error "cannot set new value while Safe Base child interpreters exist"
            }
            set AutoPathSync $new
            ::tcl::OptKeyDelete ::safe::interpCreate
            ::tcl::OptKeyDelete ::safe::interpIC
            Setup
        }
        return $AutoPathSync
    }
    namespace eval ::safe {namespace export setSyncMode}
}

# Checks the options of a parse of interpCreate or interpIC, and gives
# the dict accessPath statics nested deleteHook, with only the options
# that the words had.
proc ::safe::Options {key} {
    upvar 1 accessPath accessPath noStatics noStatics statics statics \
        nestedLoadOk nestedLoadOk nested nested deleteHook deleteHook \
        autoPath autoPath
    set given $::tcl::OptGiven($key)
    set out [dict create]
    if {"-accessPath" in $given} {dict set out accessPath $accessPath}
    if {"-noStatics" in $given} {
        if {"-statics" in $given && $statics} {
            return -code error "conflicting values given for -statics and -noStatics"
        }
        dict set out statics 0
    } elseif {"-statics" in $given} {
        dict set out statics $statics
    }
    if {"-nestedLoadOk" in $given} {
        if {"-nested" in $given && !$nested} {
            return -code error "conflicting values given for -nested and -nestedLoadOk"
        }
        dict set out nested 1
    } elseif {"-nested" in $given} {
        dict set out nested $nested
    }
    if {"-deleteHook" in $given} {dict set out deleteHook $deleteHook}
    if {"-autoPath" in $given} {dict set out autoPath $autoPath}
    return $out
}

proc ::safe::interpCreate {args} {
    ::tcl::OptKeyParse ::safe::interpCreate $args
    set opts [Options ::safe::interpCreate]
    # The command of the child goes in the global namespace, as in
    # safe.tcl InterpCreate of Tcl 8.6: interp create makes it in the
    # current namespace.
    if {"?$::safe::W?" in $::tcl::OptGiven(::safe::interpCreate)} {
        set slave [set $::safe::W]
        set child [namespace eval :: [list interp create -safe -- $slave]]
    } else {
        set child [namespace eval :: {interp create -safe}]
    }
    if {[catch {Init $child $opts} msg o]} {
        catch {interp delete $child}
        return -options $o $msg
    }
    return $child
}

proc ::safe::interpInit {args} {
    ::tcl::OptKeyParse ::safe::interpIC $args
    set opts [Options ::safe::interpIC]
    set slave [set $::safe::W]
    if {![interp exists $slave]} {
        return -code error "\"$slave\" is not an interpreter"
    }
    Init $slave $opts
    return $slave
}

proc ::safe::interpConfigure {args} {
    if {[llength $args] == 1 || [llength $args] == 2} {
        if {[string match -* [lindex $args 0]]} {
            # The error of the parser for a missing child.
            ::tcl::OptKeyParse ::safe::interpIC $args
        }
        set child [lindex $args 0]
        CheckInterp $child
        upvar #0 [State $child] state
        set all [list -accessPath $state(access_path) \
            -statics $state(staticsok) -nested $state(nestedok) \
            -deleteHook $state(cleanupHook)]
        if {[info exists state(auto_path)]} {lappend all -autoPath $state(auto_path)}
        if {[llength $args] == 1} {return $all}
        # A get of one option: the flag of the description of
        # interpConfigure, as safe::interpConfigure of Tcl's safe.tcl
        # finds it with OptHits, and its errors.
        set want [lindex $args 1]
        set items {}
        foreach d $::tcl::OptDesc(::safe::interpIC) {
            if {[dict get $d kind] eq "flag"} {lappend items $d}
        }
        set d [::tcl::OptFindFlag $items $want]
        if {$d eq ""} {
            return -code error "bad flag \"$want\", must be one of\n[::tcl::OptTable $items 0]"
        }
        set n [dict get $d name]
        switch -- $n {
            -noStatics {
                return -code error "ambigous query (get or set -noStatics ?) use -statics instead"
            }
            -nestedLoadOk {
                return -code error "ambigous query (get or set -nestedLoadOk ?) use -nested instead"
            }
        }
        return [list $n [dict get $all $n]]
    }
    ::tcl::OptKeyParse ::safe::interpIC $args
    set opts [Options ::safe::interpIC]
    set slave [set $::safe::W]
    CheckInterp $slave
    Init $slave $opts 1
    return
}

# The name of the array of CHILD. A name with :: would name a variable of
# another namespace.
proc ::safe::State {child} {
    return ::safe::S[string map {:: @N @ @A} $child]
}

proc ::safe::CheckInterp {child} {
    if {![info exists [State $child]]} {
        return -code error "\"$child\" is not an interpreter managed by ::safe::"
    }
}

proc ::safe::Log {child msg {type ERROR}} {
    variable Log
    if {$Log eq ""} return
    uplevel #0 [linsert $Log end "$type for $::safe::W $child : $msg"]
}

proc ::safe::setLogCmd {args} {
    variable Log
    if {[llength $args] == 0} {return $Log}
    if {[llength $args] == 1} {
        set Log [lindex $args 0]
    } else {
        set Log $args
    }
    return
}

# The access path when the options give none: tcl_library first, the
# folders of auto_path, and the folders one level below them.
proc ::safe::DefaultPath {{rawVar ""}} {
    if {$rawVar ne ""} {upvar 1 $rawVar raw}
    set path {}
    if {[info exists ::tcl_library] && $::tcl_library ne ""} {lappend path $::tcl_library}
    if {[info exists ::auto_path]} {
        foreach d $::auto_path {
            if {$d ni $path} {lappend path $d}
        }
    }
    set raw $path
    foreach d $raw {
        if {[catch {glob -nocomplain -types d -directory $d *} subs]} continue
        foreach s [lsort $subs] {
            if {$s ni $path} {lappend path $s}
        }
    }
    return $path
}

# Sets up a child, or changes its options with reconfigure 1.
proc ::safe::Init {child opts {reconfigure 0}} {
    variable FileSafe
    variable FileBad
    set var [State $child]
    upvar #0 $var state
    if {!$reconfigure || ![info exists state]} {
        array set state {access_path {} staticsok 1 nestedok 0 cleanupHook {}}
        set reconfigure 0
    }
    if {[dict exists $opts statics]} {set state(staticsok) [dict get $opts statics]}
    if {[dict exists $opts nested]} {set state(nestedok) [dict get $opts nested]}
    if {[dict exists $opts deleteHook]} {set state(cleanupHook) [dict get $opts deleteHook]}
    variable AutoPathSync
    if {[dict exists $opts accessPath] || !$reconfigure} {
        set path {}
        if {[dict exists $opts accessPath]} {set path [dict get $opts accessPath]}
        if {[llength $path] == 0} {
            # With no access path, the auto_path of the child is the one
            # of the parent (safe.tcl of Tcl 9.1, InterpSetConfig).
            set path [DefaultPath raw]
            if {!$reconfigure || ![dict exists $opts autoPath]} {set state(auto_path) $raw}
        } elseif {!$reconfigure} {
            set state(auto_path) {}
        }
        if {[dict exists $opts autoPath]} {set state(auto_path) [dict get $opts autoPath]}
        set uniq {}
        foreach d $path {
            if {$d ni $uniq} {lappend uniq $d}
        }
        SetPath $child $uniq
    } elseif {[dict exists $opts autoPath]} {
        set state(auto_path) [dict get $opts autoPath]
        SetPath $child $state(access_path,base)
    }
    if {$AutoPathSync} {unset -nocomplain state(auto_path)}
    if {!$reconfigure} {
        Log $child Created NOTICE
        foreach {name target} {
            source AliasSource load AliasLoad glob AliasGlob
            encoding AliasEncoding exit interpDelete
        } {
            interp alias $child $name {} ::safe::$target $child
        }
        if {[llength [info commands ::clock]]} {
            interp alias $child clock {} ::clock
        }
        interp alias $child ::tcl::info::nameofexecutable {} ::safe::AliasExeName $child
        foreach sub $FileSafe {
            interp alias $child ::tcl::file::$sub {} ::safe::AliasFile $child $sub
        }
        foreach sub $FileBad {
            interp alias $child ::tcl::file::$sub {} ::safe::BadSubcommand $child file $sub
        }
        # As in Tcl 8.6, the file ensemble of the child is visible: its
        # subcommands that read a file are the aliases above. Tcl 9
        # keeps `file` hidden and gives the child an alias to it, so
        # `interp hidden` still lists it (Tk 9.1 test safe-1.2, #2451).
        # A strict child keeps its hidden file.
        set nine [expr {[lindex [split [info tclversion] .] 0] >= 9 &&
            "tcl:file:atime" in [interp hidden $child]}]
        if {!$nine && "tcl:file:atime" in [interp hidden $child]} {
            interp expose $child file
        }
        interp eval $child [ChildFile]
        # At Tcl 9 the hidden ensemble runs the ::tcl::file commands of
        # the child, which are the aliases above, so the alias takes the
        # place of the proc of ChildFile.
        if {$nine} {
            interp eval $child {rename ::file {}}
            interp alias $child file {} interp invokehidden $child file
        }
        # Tcl sources init.tcl in the child here: its library procs
        # (auto_load, unknown, the pkgIndex.tcl search, and tcl::tm) run
        # through the aliases of the child.
        # The procs read files through this interpreter: it needs file.
        if {[llength [info commands ::tcl::LibraryScript]] &&
                [llength [info commands ::file]] &&
                [interp eval $child {info commands ::package}] ne ""} {
            set ap [interp eval $child {set ::auto_path}]
            interp eval $child [::tcl::LibraryScript]
            interp eval $child [list set ::auto_path $ap]
            SetTmPath $child
        }
        # The child of the Safe Base runs init.tcl of Tcl, whose procs
        # min and max of TIP 255 take the place of the aliases that a
        # safe child gets (library/init.tcl of Tcl 8.6.16).
        foreach f {min max} {
            if {$f in [lmap a [interp aliases $child] {namespace tail $a}]} {
                interp alias $child ::tcl::mathfunc::$f {}
            }
        }
        interp eval $child [MathFuncs]
    } elseif {[dict exists $opts accessPath]} {
        # A new path gives the child a new index of its commands, a new
        # module path, and no package that it did not provide.
        if {[catch {interp eval $child {auto_reset}} msg]} {
            Log $child "auto_reset failed: $msg"
        } else {
            Log $child "successful auto_reset" NOTICE
        }
        SetTmPath $child
        catch {
            foreach pkg [interp eval $child {package names}] {
                if {[interp eval $child [list package provide $pkg]] eq ""} {
                    interp eval $child [list package forget $pkg]
                }
            }
        }
    }
    Log $child "Setting accessPath=($state(access_path)) staticsok=$state(staticsok)\
        nestedok=$state(nestedok) deletehook=($state(cleanupHook))" NOTICE
}

# The path, its tokens, and the variables of the child that name them.
proc ::safe::SetPath {child path} {
    variable AutoPathSync
    upvar #0 [State $child] state
    set state(access_path,base) $path
    set map [dict create]
    set remap [dict create]
    set tokens {}
    set i 0
    foreach d $path {
        set t "\$p(:$i:)"
        dict set map $t $d
        dict set remap $d $t
        lappend tokens $t
        incr i
    }
    # The module paths of the parent and the folders below them join
    # the access path. The child gets the tokens of the first level as
    # its module path (InterpSetConfig of safe.tcl of Tcl 9.1).
    set tm {}
    set more {}
    if {[llength [info commands ::tcl::tm::path]]} {set more [::tcl::tm::path list]}
    set first 1
    while {[llength $more]} {
        set add $more
        set more {}
        foreach d $add {
            if {[dict exists $remap $d]} {
                if {$first} {lappend tm [dict get $remap $d]}
                continue
            }
            set t "\$p(:$i:)"
            lappend path $d
            dict set map $t $d
            dict set remap $d $t
            lappend tokens $t
            if {$first} {lappend tm $t}
            incr i
            catch {lappend more {*}[glob -nocomplain -directory $d -types d *]}
        }
        set first 0
    }
    set state(access_path) $path
    set state(access_path,map) $map
    set state(access_path,remap) $remap
    set state(access_path,slave) $tokens
    set state(tm_path_child) $tm
    if {$AutoPathSync || ![info exists state(auto_path)]} {
        interp eval $child [list set auto_path $tokens]
        Log $child "auto_path in $child has been set to $tokens" NOTICE
    } else {
        set ap {}
        foreach d $state(auto_path) {
            if {[dict exists $remap $d]} {lappend ap [dict get $remap $d]}
        }
        interp eval $child [list set auto_path $ap]
    }
    if {[llength $tokens]} {
        interp eval $child [list set tcl_library [lindex $tokens 0]]
    }
}

# Gives the child the module path of its state, as a new one.
proc ::safe::SetTmPath {child} {
    upvar #0 [State $child] state
    if {[interp eval $child {info commands ::tcl::tm::path}] eq ""} return
    interp eval $child {::tcl::tm::path remove {*}[::tcl::tm::path list]}
    if {[llength $state(tm_path_child)]} {
        interp eval $child [list ::tcl::tm::path add {*}[lreverse $state(tm_path_child)]]
    }
}

# The directories of a list of tokens; another word stays as it is.
proc ::safe::DetokPath {child tokenPath} {
    upvar #0 [State $child] state
    lmap token $tokenPath {
        if {[dict exists $state(access_path,map) $token]} {
            dict get $state(access_path,map) $token
        } else {
            set token
        }
    }
}

proc ::safe::interpAddToAccessPath {child path} {
    CheckInterp $child
    upvar #0 [State $child] state
    if {[dict exists $state(access_path,remap) $path]} {
        return [dict get $state(access_path,remap) $path]
    }
    SetPath $child [concat $state(access_path,base) [list $path]]
    return [dict get $state(access_path,remap) $path]
}

proc ::safe::interpFindInAccessPath {child path} {
    CheckInterp $child
    upvar #0 [State $child] state
    if {![dict exists $state(access_path,remap) $path]} {
        return -code error "$path not found in access path"
    }
    return [dict get $state(access_path,remap) $path]
}

proc ::safe::interpDelete {child} {
    Log $child "About to delete" NOTICE
    # The safe children of the child go first.
    set own [string range [State $child] 9 end]
    foreach v [info vars ::safe::S*] {
        set c [string range $v 9 end]
        if {[llength $c] > [llength $own] && [lrange $c 0 [llength $own]-1] eq $own} {
            unset -nocomplain $v
        }
    }
    set var [State $child]
    if {[info exists $var]} {
        upvar #0 $var state
        set hook $state(cleanupHook)
        if {$hook ne ""} {
            # The hook runs once, before the child goes.
            set state(cleanupHook) {}
            if {[catch {uplevel #0 [linsert $hook end $child]} msg]} {
                Log $child "Delete hook error ($msg)"
            }
        }
        unset -nocomplain $var
    }
    if {[interp exists $child]} {interp delete $child}
    Log $child Deleted NOTICE
    return
}

# The real path of a path of the child: a token at its start becomes
# its directory.
proc ::safe::TranslatePath {child path} {
    upvar #0 [State $child] state
    dict for {t d} $state(access_path,map) {
        if {$path eq $t} {return $d}
        if {[string first "$t/" $path] == 0} {
            return $d[string range $path [string length $t] end]
        }
    }
    return $path
}

# Checks that a real file is in a directory of the access path.
proc ::safe::DirInPath {child dir} {
    upvar #0 [State $child] state
    return [expr {$dir in $state(access_path)}]
}

proc ::safe::AliasSource {child args} {
    set argc [llength $args]
    set enc {}
    if {$argc == 3 && [lindex $args 0] eq "-encoding"} {
        set enc [lindex $args 1]
        set file [lindex $args 2]
    } elseif {$argc == 1} {
        set file [lindex $args 0]
    } else {
        return -code error "wrong # args: should be \"source ?-encoding E? fileName\""
    }
    set real [TranslatePath $child $file]
    if {[file isdirectory $real]} {
        Log $child "\"$file\": is a directory"
        return -code error "permission denied"
    }
    if {![DirInPath $child [file dirname $real]]} {
        Log $child "\"$file\": not in access_path"
        return -code error "permission denied"
    }
    if {![file exists $real]} {
        Log $child "$real:no such file or directory"
        return -code error "no such file or directory"
    }
    if {[catch {
        set f [open $real]
        if {$enc ne ""} {fconfigure $f -encoding $enc}
        set text [read $f]
        close $f
    } msg]} {
        catch {close $f}
        Log $child $msg
        return -code error "permission denied"
    }
    # info script in the file gives the name that source got, with the token
    # of the folder, as in Tcl: the real path stays hidden (ztcl#2632).
    set before [interp eval $child {::info script}]
    interp eval $child [list ::info script $file]
    set code [catch {interp eval $child $text} r o]
    catch {interp eval $child [list ::info script $before]}
    if {$code == 2} {
        # interp eval took one level off, as source does: the alias
        # passes the rest on, with one more for this proc (safe-8.10).
        set level [dict get $o -level]
        return -level [expr {$level + 1}] -code [dict get $o -code] $r
    }
    if {$code == 1} {
        Log $child $r
    }
    return -options [dict remove $o -level] -level 1 $r
}

proc ::safe::AliasLoad {child file args} {
    upvar #0 [State $child] state
    set target [lindex $args 1]
    if {$target ne "" && !$state(nestedok)} {
        Log $child "loading to a sub interp (nestedok) disabled"
        return -code error "permission denied (nested load)"
    }
    if {$file eq ""} {
        if {!$state(staticsok)} {
            Log $child "static packages loading disabled"
            return -code error "permission denied (static package)"
        }
        return -code error "load of binary library for package [lindex $args 0] failed:\
            can't use package in a safe interpreter"
    }
    set real [TranslatePath $child $file]
    if {![DirInPath $child [file dirname $real]]} {
        Log $child "\"$file\": not in access_path"
        return -code error "permission denied"
    }
    return -code error "permission denied"
}

proc ::safe::AliasExeName {child} {
    return ""
}

proc ::safe::AliasEncoding {child args} {
    # The alias has its own usage, as in the Safe Base of Tcl 8.6: the
    # subcommands are a prefix of convertfrom, convertto, names, or
    # system, and `encoding dirs` is not there (safe-11.1a).
    # Tcl 9 names a subcommand where Tcl 8.6 names an option.
    set nine [package vsatisfies [package provide Tcl] 9-]
    if {[llength $args] == 0} {
        set what [expr {$nine ? "subcommand" : "option"}]
        return -code error "wrong # args: should be \"encoding $what ?arg ...?\""
    }
    set args [lassign $args option]
    set subs {convertfrom convertto names system}
    if {$nine} {
        if {[catch {::tcl::prefix match $subs $option} match]} {
            return -code error -errorcode [list TCL LOOKUP SUBCOMMAND $option] \
                "unknown or ambiguous subcommand \"$option\": must be [join [lrange $subs 0 end-1] ", "], or [lindex $subs end]"
        }
        set option $match
    } else {
        set option [::tcl::prefix match -error [list -level 1 \
            -errorcode [list TCL LOOKUP INDEX option $option]] $subs $option]
    }
    if {$option eq "system" && [llength $args]} {
        return -code error -errorcode {TCL WRONGARGS} \
            "wrong # args: should be \"encoding system\""
    }
    # The encodings are those of the process, in the order of the parent
    # (safe-11.4).
    if {$option eq "names"} {
        tailcall ::encoding names {*}$args
    }
    # The hidden encoding of the child runs it, as in Tcl, so its
    # errors name the command of the child (safe-11.7.1).
    # In Tcl 9 the trace has no line for this call, as with the alias of
    # Tcl 9 to the hidden command; Tcl 8.6 has it (safe-11.7.1).
    if {"encoding" in [::interp hidden $child]} {
        if {!$nine} {
            tailcall ::interp invokehidden $child encoding $option {*}$args
        }
        if {[catch {::interp invokehidden $child encoding $option {*}$args} r o]} {
            set info [dict get $o -errorinfo]
            set cut [string first "\n    invoked from within\n\"::interp invokehidden" $info]
            if {$cut >= 0} {dict set o -errorinfo [string range $info 0 $cut-1]}
            dict incr o -level
            return -options $o $r
        }
        return $r
    }
    tailcall ::encoding $option {*}$args
}

# The file subcommands that read no file. A name that starts with ~ is
# a plain name.
proc ::safe::AliasFile {child sub args} {
    # Tcl 9 reads ~ as a plain name, so only Tcl 8.6 needs the ./ form.
    set tilde [expr {$::tcl_version < 9}]
    set plain {}
    foreach a $args {
        if {$tilde && [string match ~* $a]} {set a ./$a}
        lappend plain $a
    }
    if {[catch {::file $sub {*}$plain} r]} {
        return -code error [string map [list ./~ ~] $r]
    }
    if {$tilde && $sub eq "tail" && [string match ~* $r]} {set r ./$r}
    if {$sub eq "dirname"} {
        if {$r eq "./" || $r eq "."} {return .}
    }
    return $r
}

proc ::safe::BadSubcommand {child command sub args} {
    return -code error "not allowed to invoke subcommand $sub of $command"
}

# glob for a child: only with -directory in the access path, and each
# result in a directory of the access path. A subdirectory pattern with
# wildcards finds only pkgIndex.tcl files.
proc ::safe::AliasGlob {child args} {
    set nocomplain 0
    set dir ""
    set join 0
    set opts {}
    set i 0
    while {$i < [llength $args]} {
        set a [lindex $args $i]
        if {![string match -* $a]} break
        switch -glob -- $a {
            -nocomplain {set nocomplain 1}
            -join {set join 1}
            -directory {incr i; set dir [lindex $args $i]}
            -types - -path - -tails {incr i; lappend opts $a [lindex $args $i]}
            -- {incr i; break}
            default {return -code error "bad option \"$a\""}
        }
        incr i
    }
    set patterns [lrange $args $i end]
    if {$join} {set patterns [list [join $patterns /]]}
    if {$dir eq ""} {
        Log $child "Safe base rejecting glob command \"$args\": no -directory"
        if {$nocomplain} return
        return -code error "permission denied"
    }
    set real [TranslatePath $child $dir]
    if {![DirInPath $child $real]} {
        Log $child "\"$dir\": not in access_path"
        if {$nocomplain} return
        return -code error "permission denied"
    }
    set out {}
    foreach p $patterns {
        if {[string match ../* $p] || [string match */../* $p] || $p eq ".."} {
            Log $child "\"$p\": has .."
            if {$nocomplain} return
            return -code error "permission denied"
        }
        set sub [file dirname $p]
        if {$sub ne "." && [string match {*[*?[]*} $sub] && [file tail $p] ne "pkgIndex.tcl"} continue
        if {[catch {glob -nocomplain {*}$opts -directory $real $p} hits]} continue
        foreach h [lsort $hits] {
            if {![DirInPath $child [file dirname $h]]} continue
            lappend out $dir[string range $h [string length $real] end]
        }
    }
    if {[llength $out] == 0 && !$nocomplain} {
        return -code error "no files matched glob pattern \"[join $patterns]\""
    }
    return $out
}

# The file ensemble of a child: the subcommands that read no file are
# procs of the child, the others go to the aliases ::tcl::file::*.
# The procs min and max of init.tcl of Tcl 8.6.16 (TIP 255).
proc ::safe::MathFuncs {} {
    return {
        namespace eval ::tcl::mathfunc {
            proc min {args} {
                if {![llength $args]} {
                    return -code error "not enough arguments to math function \"min\""
                }
                set val Inf
                foreach arg $args {
                    if {[catch {expr {double($arg)}} err]} {
                        return -code error $err
                    }
                    if {$arg < $val} {set val $arg}
                }
                return $val
            }
            proc max {args} {
                if {![llength $args]} {
                    return -code error "not enough arguments to math function \"max\""
                }
                set val -Inf
                foreach arg $args {
                    if {[catch {expr {double($arg)}} err]} {
                        return -code error $err
                    }
                    if {$arg > $val} {set val $arg}
                }
                return $val
            }
            namespace export min max
        }
    }
}

proc ::safe::ChildFile {} {
    return {
        # Tcl 9 reads ~ as a plain name; Tcl 8.6 reads it as a home.
        namespace eval ::tcl::file {variable tilde [expr {$::tcl_version < 9}]}
        proc ::tcl::file::separator {{name ""}} {return /}
        proc ::tcl::file::pathtype {name} {
            if {[string match /* $name] || ($::tcl::file::tilde && [string match ~* $name])} {return absolute}
            return relative
        }
        proc ::tcl::file::split {name} {
            set out {}
            if {[string match /* $name]} {lappend out /}
            foreach part [::split $name /] {
                if {$part eq ""} continue
                if {$::tcl::file::tilde && [llength $out] && [string match ~* $part]} {set part ./$part}
                lappend out $part
            }
            return $out
        }
        proc ::tcl::file::join {name args} {
            set out ""
            foreach part [linsert $args 0 $name] {
                if {$::tcl::file::tilde && $out ne "" && [string match ./~* $part]} {
                    set part [string range $part 2 end]
                    set out [string trimright $out /]/$part
                    continue
                }
                if {[string match /* $part] || ($::tcl::file::tilde && [string match ~* $part]) || $out eq ""} {
                    set out $part
                } elseif {$part ne ""} {
                    set out [string trimright $out /]/$part
                }
            }
            regsub -all {/+} $out / out
            if {$out ne "/"} {set out [string trimright $out /]}
            return $out
        }
        proc ::file {{cmd ""} args} {
            set subs {atime attributes copy delete dirname executable exists
                extension isdirectory isfile join link lstat mkdir mtime
                nativename normalize owned pathtype readable readlink rename
                rootname separator size split stat tail tempfile type volumes
                writable}
            if {$cmd eq ""} {
                return -code error "wrong # args: should be \"file subcommand ?arg ...?\""
            }
            set hits [lsearch -all -inline -glob $subs [string map {* \\* ? \\? [ \\[} $cmd]*]
            if {$cmd in $subs} {set hits [list $cmd]}
            if {[llength $hits] != 1} {
                return -code error "unknown or ambiguous subcommand \"$cmd\": must be\
                    [join [lrange $subs 0 end-1] {, }], or [lindex $subs end]"
            }
            return [uplevel 1 [list ::tcl::file::[lindex $hits 0] {*}$args]]
        }
    }
}

package provide safe 0.10
