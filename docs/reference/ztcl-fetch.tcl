# The command reference: ztcl::fetch. The format is in
# docs/dev/reference-format.md.

command ztcl::fetch {
    area ztcl
    since 1.0.0-beta.28
    capability file
    flags {--root . --allow file,channels,package,socket,event,clock}
    setup {
        package require ztcl::fetch
        # A server on 127.0.0.1 that gives "hello" for /file, and a redirect
        # to it for each other path.
        proc serve {ch args} {
            fconfigure $ch -translation crlf
            fileevent $ch readable [list answer $ch]
        }
        proc answer {ch} {
            gets $ch line
            while {[gets $ch next] > 0} {}
            if {[string match "GET /file *" $line]} {
                puts -nonewline $ch "HTTP/1.1 200 OK\nContent-Length: 5\n\nhello"
            } else {
                puts -nonewline $ch "HTTP/1.1 302 Found\nLocation: /file\nContent-Length: 0\n\n"
            }
            close $ch
        }
        set url http://127.0.0.1:[lindex [fconfigure [socket -server serve -myaddr 127.0.0.1 0] -sockname] 2]
        # A tar archive with the folder tool-1 and two files in it.
        proc tar {name text} {
            set head [binary format a100a8a8a8a12a12 $name 0000644 0000000 0000000 [format %011o [string length $text]] 00000000000]
            set tail [binary format a1a100a6a2a247 0 {} ustar 00 {}]
            binary scan "$head        $tail" cu* bytes
            append head [format "%06o\0 " [tcl::mathop::+ {*}$bytes]] $tail $text
            append head [string repeat \0 [expr {-[string length $text] & 511}]]
        }
        set ch [open tool.tgz wb]
        puts -nonewline $ch [zlib gzip [tar tool-1/README Read][tar tool-1/bin/tool Run][string repeat \0 1024]]
        close $ch
    }
    synopsis {ztcl::fetch SUBCOMMAND ?ARG ...?}
    summary {Downloads files with a hash check, and extracts tar archives.}
    description {
        `get` downloads a file over HTTP or HTTPS, `sha256` gives the hash of a file, and `extract` writes the files of a tar archive into a new folder. A download or an archive that fails a check leaves no file.

        Load the module with `package require ztcl::fetch`. It needs the capabilities `file` and `channels`. `get` also needs `package`, `socket`, and `event`, the capability `clock` for `-timeout`, and the module `ztcl::tls` for `https`. The network policy applies to each request and each redirect.

        An error of the module has a code that starts with `ZTCL FETCH`.
    }
    returns {The result of the subcommand.}
    page modules/fetch/
    see {ztcl::crypto ztcl::tls zlib socket}
    example {dict get [ztcl::fetch get $url/file a] size} 5
    error {ztcl::fetch bogus} {unknown or ambiguous subcommand "bogus": must be extract, get, or sha256} {TCL LOOKUP SUBCOMMAND bogus}

    subcommand get {
        synopsis {ztcl::fetch get ?-option VALUE ...? URL FILE}
        summary {Downloads a file and checks it before it gets its name.}
        description {
            Writes the reply into a new file beside FILE, checks the status, the size, and the hash, and renames the new file to FILE. After an error the new file is deleted, and FILE is as it was.

            A redirect to a URL that is not `http` or `https`, or from `https` to `http`, is an error. The file has the bytes that the server sent: a reply with a `Content-Encoding` is not decoded.
        }
        returns {A dict: `url` is the last URL, `size` is the count of bytes, and `sha256` is the hash.}
        argument URL {
            type URL
            summary {An `http` or `https` URL.}
        }
        argument FILE {
            type path
            summary {The file to write, in place of an old file of this name.}
        }
        example {
            ztcl::fetch get $url/file a
            ztcl::fetch sha256 a
        } 2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824
        error {ztcl::fetch get ftp://host/f f} {bad URL "ftp://host/f": must start with http:// or https://} {ZTCL FETCH URL ftp://host/f}
        error {ztcl::fetch get $url/file} {wrong # args: should be "ztcl::fetch get ?-option value ...? url file"} {TCL WRONGARGS}
        option -sha256 {
            value HASH
            type {64 hex digits}
            summary {Sets the SHA-256 that the file must have.}
            description {A file with another hash is deleted, and the error code has both hashes. With no `-sha256` the file has no check.}
            example {
                set hash 2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824
                dict get [ztcl::fetch get -sha256 $hash $url/file a] size
            } 5
            error {ztcl::fetch get -sha256 12 $url/file a} {bad value "12" for -sha256: must be 64 hex digits} {ZTCL FETCH VALUE}
        }
        option -maxbytes {
            value N
            type integer
            default 1073741824
            summary {Sets the most bytes of a reply.}
            description {The download stops when the reply, or its `Content-Length`, passes N.}
            example {dict get [ztcl::fetch get -maxbytes 5 $url/file a] size} 5
            error {ztcl::fetch get -maxbytes x $url/file a} {bad value "x" for -maxbytes: must be an integer of 0 or more} {ZTCL FETCH VALUE}
        }
        option -redirects {
            value N
            type integer
            default 10
            summary {Sets the most redirects.}
            description {The command follows the statuses 301, 302, 303, 307, and 308 with a `Location`. More than N of them is an error.}
            example {expr {[dict get [ztcl::fetch get -redirects 1 $url/old a] url] eq "$url/file"}} 1
            error {ztcl::fetch get -redirects 0 $url/old a} {more than 0 redirects} {ZTCL FETCH REDIRECT}
        }
        option -headers {
            value LIST
            type {list of names and values}
            summary {Adds headers to the request.}
            description {A redirect to another scheme, host, or port gets none of the headers, so a key goes only to the first server.}
            example {dict get [ztcl::fetch get -headers {Authorization {Bearer K}} $url/file a] size} 5
            error {ztcl::fetch get -headers x $url/file a} {bad value for -headers: must be a list of names and values} {ZTCL FETCH VALUE}
        }
        option -idle {
            value MS
            type integer
            default 60000
            summary {Sets the most milliseconds with no new byte of the reply.}
            description {The connect and the TLS handshake have the same limit. So a server that sends no byte cannot hold the script, and a long download that goes on has no limit. The error code is `ZTCL FETCH TIMEOUT`. 0 is no limit.}
            example {dict get [ztcl::fetch get -idle 5000 $url/file a] size} 5
            error {ztcl::fetch get -idle x $url/file a} {bad value "x" for -idle: must be an integer of 0 or more} {ZTCL FETCH VALUE}
        }
        option -timeout {
            value MS
            type integer
            default 0
            summary {Sets the most milliseconds of each request.}
            description {The time is for the connect, the TLS handshake, and the reply. A request that passes it is an error with the code `ZTCL FETCH TIMEOUT`. 0 is no limit. The lookup of a host name for `https` has the limit of the resolver. The option needs the capability `clock`: without it, the error code is `ZTCL FETCH CAPABILITY clock`.}
            example {dict get [ztcl::fetch get -timeout 10000 $url/file a] size} 5
            error {ztcl::fetch get -timeout -1 $url/file a} {bad value "-1" for -timeout: must be an integer of 0 or more} {ZTCL FETCH VALUE}
        }
    }

    subcommand sha256 {
        synopsis {ztcl::fetch sha256 FILE}
        summary {Gives the SHA-256 of a file.}
        description {
            Reads the file in blocks and gives its hash as 64 hex digits in lower case. The file can be larger than the memory limit. A folder or a device is an error.
        }
        returns {The hash.}
        argument FILE {
            type path
            summary {The file to read.}
        }
        example {
            close [open empty w]
            ztcl::fetch sha256 empty
        } e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855
        error {ztcl::fetch sha256} {wrong # args: should be "ztcl::fetch sha256 file"} {TCL WRONGARGS}
    }

    subcommand extract {
        synopsis {ztcl::fetch extract ?-option VALUE ...? ARCHIVE FOLDER}
        summary {Extracts a tar archive, plain or with gzip, into a new folder.}
        description {
            FOLDER must not exist, or it must be an empty folder. The command checks the whole archive before it writes, and an error leaves no file. It refuses an absolute path, a path with `..`, a link that leaves the folder, a device, bad data, and more data than the limits. A hard link becomes a copy of its file, and the files keep only the execute bit of their mode.

            In a root folder and on Windows, an archive with a symbolic link is an error.
        }
        returns {A dict: `files` and `links` are the counts of what it wrote, and `bytes` is the size of the files.}
        argument ARCHIVE {
            type path
            summary {The tar file.}
        }
        argument FOLDER {
            type path
            summary {The folder to make.}
        }
        example {
            set r [ztcl::fetch extract tool.tgz x1]
            list $r [glob -directory x1 -tails *]
        } {{files 2 links 0 bytes 7} tool-1}
        error {ztcl::fetch extract a.tar} {wrong # args: should be "ztcl::fetch extract ?-option value ...? archive folder"} {TCL WRONGARGS}
        option -strip {
            value N
            type integer
            default 0
            summary {Removes N folders from the start of each path.}
            description {An entry with no more than N parts in its path is skipped. The checks of the links are for the new paths.}
            example {
                ztcl::fetch extract -strip 1 tool.tgz x2
                lsort [glob -directory x2 -tails *]
            } {README bin}
            error {ztcl::fetch extract -strip 9 tool.tgz x3} {the archive has no entry to extract} {ZTCL FETCH EMPTY}
        }
        option -only {
            value PATH
            type path
            summary {Extracts one file or one folder of the archive.}
            description {PATH is a path in the archive, before `-strip`. The checks are still for the whole archive.}
            example {ztcl::fetch extract -only tool-1/bin -strip 2 tool.tgz x4} {files 1 links 0 bytes 3}
            error {ztcl::fetch extract -only none tool.tgz x5} {the archive has no entry to extract} {ZTCL FETCH EMPTY}
        }
        option -maxbytes {
            value N
            type integer
            default 1073741824
            summary {Sets the most bytes of the archive and of its files.}
            description {The limit is for the archive, for the archive after gzip, and for the files. The decode stops at the limit, so a small archive cannot fill the memory or the disk.}
            example {ztcl::fetch extract -maxbytes 4096 tool.tgz x6} {files 2 links 0 bytes 7}
            error {ztcl::fetch extract -maxbytes 1000 tool.tgz x7} {the archive has more data or more entries than the limit} {ZTCL FETCH LIMIT}
        }
        option -maxfiles {
            value N
            type integer
            default 100000
            summary {Sets the most entries of the archive.}
            description {Files, folders, and links all count, also a folder that only the path of a file names.}
            example {ztcl::fetch extract -maxfiles 4 tool.tgz x8} {files 2 links 0 bytes 7}
            error {ztcl::fetch extract -maxfiles 3 tool.tgz x9} {the archive has more data or more entries than the limit} {ZTCL FETCH LIMIT}
        }
    }
}
