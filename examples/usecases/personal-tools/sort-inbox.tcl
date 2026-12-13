# Copyright (c) 2026 Jeremy Collins
# SPDX-License-Identifier: BSD-2-Clause
#! sort-inbox: keeps a downloads folder in order. Each new file at the top
#! of the folder moves into a folder of its kind (images, documents,
#! archives, audio, video), with a clean name: lower case, and a dash for
#! each run of spaces and other marks. A name that exists already gets a
#! number (photo-2.jpg). A file of an unknown kind stays where it is.
#!
#!   ztcl --root INBOX --allow file sort-inbox.tcl         sort once
#!   ztcl --root INBOX --allow file,event sort-inbox.tcl   keep watching
#!
#! The root folder is INBOX, which the script sees as /. The script reads
#! and moves only below INBOX. It has no network, no clock, and no
#! programs. Without the capability event, the script sorts the files
#! that are there and ends. With it, ztcl::watch gives the new files, and
#! the script checks the watch each 250 ms.
#!
#! Without --tclsh, the script has no argv. With --tclsh and the
#! capability channels, the `ztcl` program reads the script below the root
#! folder. So the capabilities pick the mode, and the script has no
#! arguments.

set kinds {
    images    {jpg jpeg png gif webp svg heic}
    documents {pdf txt md doc docx odt rtf csv xlsx}
    archives  {zip tar gz tgz xz 7z}
    audio     {mp3 flac ogg wav m4a}
    video     {mp4 mkv webm mov}
}

proc kind_of {name} {
    set ext [string tolower [string trimleft [file extension $name] .]]
    foreach {kind exts} $::kinds {
        if {$ext in $exts} { return $kind }
    }
    return ""
}

proc clean_name {name} {
    set root [file rootname $name]
    set ext [string tolower [file extension $name]]
    # A double extension, such as .tar.gz, stays whole.
    if {[string tolower [file extension $root]] eq ".tar"} {
        set ext .tar$ext
        set root [file rootname $root]
    }
    set root [string tolower $root]
    regsub -all {[^a-z0-9]+} $root - root
    set root [string trim $root -]
    if {$root eq ""} { set root file }
    return $root$ext
}

# Moves one file. Gives a line for the log, or "" for a file it leaves.
proc sort_file {path} {
    if {![file isfile $path]} { return "" }
    set name [file tail $path]
    if {[string index $name 0] eq "."} { return "" }
    set kind [kind_of $name]
    if {$kind eq ""} { return "kept   $name (unknown kind)" }
    file mkdir /$kind
    set new [clean_name $name]
    set dest /$kind/$new
    set n 1
    while {[file exists $dest]} {
        incr n
        set dest /$kind/[file rootname $new]-$n[file extension $new]
    }
    file rename $path $dest
    return "moved  $name -> $dest"
}

proc sort_all {} {
    foreach path [lsort [glob -nocomplain -types f /*]] {
        set line [sort_file $path]
        if {$line ne ""} { puts $line }
    }
}

# The script moves files below /, so it runs only in a root folder. In
# host mode (no --root), [pwd] is a folder of the host. The top of a root
# is / with the POSIX path rules and C:/ with the rules of Windows.
if {[llength [file split [pwd]]] != 1} {
    error "sort-inbox: run it with --root INBOX"
}

sort_all
# The default `ztcl` program has no exit command: return ends the script.
if {[info commands vwait] eq ""} { return }

set w [ztcl::watch add /]
puts "watching the inbox"
proc check {} {
    foreach {kind path} [concat {*}[ztcl::watch changes $::w]] {
        # Only a file at the top of the inbox: the moves of this script
        # go to the folders of the kinds.
        if {$kind in {created modified} && [file dirname $path] eq "/"} {
            set line [sort_file $path]
            if {$line ne ""} { puts $line }
        } elseif {$kind eq "overflow"} {
            sort_all
        }
    }
    after 250 check
}
check
vwait forever
