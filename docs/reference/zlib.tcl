# The command reference: zlib. The format is in
# docs/dev/reference-format.md.

command zlib {
    area strings
    since 1.0.0-beta.13
    synopsis {zlib SUBCOMMAND DATA ?ARG ...?}
    summary {Compresses and decompresses bytes, and gives the checksums CRC-32 and Adler-32.}
    description {
        Compresses a byte string with deflate and gives it back. There are three forms of the compressed data: the raw deflate data (`deflate` and `inflate`), the zlib form with a header of 2 bytes and an Adler-32 at the end (`compress` and `decompress`), and the gzip form of a `.gz` file (`gzip` and `gunzip`).

        DATA is a byte string: each character stands for one byte. Use `encoding convertto utf-8` first for text with characters at U+0100 or above. The result is a byte string.

        The level is 0 to 9: 0 stores the data with no compression, 1 is the fastest, and 9 gives the smallest data. The default is 6. The compressed bytes can differ from those of Tcl, but each side reads the data of the other.

        Bad compressed data gives the error "data error" with the error code `TCL ZLIB DATA`, and compressed data that ends too soon gives "stream error" with `TCL ZLIB STREAM`. `zlib` needs no capability. `zlib push` needs the channels capability.
    }
    returns {The result of the subcommand.}
    see {binary {encoding convertto}}
    example {zlib decompress [zlib compress hello]} hello
    example {zlib crc32 hello} 907060870
    error {zlib bogus x} {bad command "bogus": must be adler32, compress, crc32, decompress, deflate, gunzip, gzip, inflate, push, or stream} {TCL LOOKUP INDEX command} -tcl 8.6
    error {zlib bogus x} {unknown or ambiguous subcommand "bogus": must be adler32, compress, crc32, decompress, deflate, gunzip, gzip, inflate, push, or stream} {TCL LOOKUP SUBCOMMAND bogus} -tcl 9.1
    error {zlib} {wrong # args: should be "zlib command arg ?...?"} {TCL WRONGARGS} -tcl 8.6
    error zlib {wrong # args: should be "zlib subcommand ?arg ...?"} {TCL WRONGARGS} -tcl 9.1

    subcommand compress {
        synopsis {zlib compress DATA ?LEVEL?}
        summary {Compresses bytes into the zlib form.}
        description {
            Gives DATA in the zlib form (RFC 1950): a header of 2 bytes, the deflate data, and the Adler-32 of DATA.
        }
        returns {A byte string.}
        see {{zlib decompress} {zlib deflate} {zlib gzip}}
        argument DATA {
            type string
            summary {The bytes to compress.}
        }
        argument LEVEL {
            type int
            summary {The level of compression, 0 to 9, with 6 as the default.}
        }
        example {string length [zlib compress [string repeat a 1000] 9]} 17
        error {zlib compress x 10} {level must be 0 to 9} {TCL VALUE COMPRESSIONLEVEL}
    }

    subcommand decompress {
        synopsis {zlib decompress DATA ?BUFFERSIZE?}
        summary {Decompresses data of the zlib form.}
        description {
            Gives the bytes of DATA in the zlib form. The header, the deflate data, and the Adler-32 at the end are checked. BUFFERSIZE, 16 to 65536, is the first size of the output buffer; the buffer grows as the data needs.
        }
        returns {A byte string.}
        see {{zlib compress}}
        argument DATA {
            type string
            summary {Data in the zlib form.}
        }
        argument BUFFERSIZE {
            type int
            summary {The first size of the output buffer: 16 to 65536.}
        }
        example {zlib decompress [zlib compress abcabc]} abcabc
        error {zlib decompress abcdef} {data error} {TCL ZLIB DATA}
    }

    subcommand deflate {
        synopsis {zlib deflate DATA ?LEVEL?}
        summary {Compresses bytes into raw deflate data.}
        description {
            Gives DATA as raw deflate data (RFC 1951), with no header and no checksum.
        }
        returns {A byte string.}
        see {{zlib inflate} {zlib compress}}
        argument DATA {
            type string
            summary {The bytes to compress.}
        }
        argument LEVEL {
            type int
            summary {The level of compression, 0 to 9, with 6 as the default.}
        }
        example {zlib inflate [zlib deflate hello 0]} hello
        error {zlib deflate x 10} {level must be 0 to 9} {TCL VALUE COMPRESSIONLEVEL}
    }

    subcommand inflate {
        synopsis {zlib inflate DATA ?BUFFERSIZE?}
        summary {Decompresses raw deflate data.}
        description {
            Gives the bytes of DATA, raw deflate data with no header.
        }
        returns {A byte string.}
        see {{zlib deflate}}
        argument DATA {
            type string
            summary {Raw deflate data.}
        }
        argument BUFFERSIZE {
            type int
            summary {The first size of the output buffer: 16 to 65536.}
        }
        example {zlib inflate [zlib deflate hello]} hello
        error {zlib inflate \xff\xff\xff} {data error} {TCL ZLIB DATA}
    }

    subcommand gzip {
        synopsis {zlib gzip DATA ?-level LEVEL? ?-header HEADER?}
        summary {Compresses bytes into the gzip form.}
        description {
            Gives DATA in the gzip form (RFC 1952), the form of a `.gz` file. HEADER is a dict with the optional keys `filename`, `comment`, and `time` (seconds since 1970); the other keys are ignored.
        }
        returns {A byte string.}
        see {{zlib gunzip} {zlib compress}}
        argument DATA {
            type string
            summary {The bytes to compress.}
        }
        option -level {
            value LEVEL
            type int
            summary {The level of compression, 0 to 9, with 6 as the default.}
            description {0 stores the data with no compression, 1 is the fastest, and 9 gives the smallest data.}
            example {zlib gunzip [zlib gzip hello -level 0]} hello
            error {zlib gzip x -level 11} {level must be 0 to 9} {TCL VALUE COMPRESSIONLEVEL}
        }
        option -header {
            value HEADER
            type dict
            summary {The fields of the gzip header: filename, comment, and time.}
            description {The keys `filename` and `comment` go into the header as bytes, and `time` as an integer of 32 bits. Other keys are ignored.}
            example {zlib gunzip [zlib gzip hi -header {comment note}] -headerVar h; dict get $h comment} note
            error {zlib gzip x -header {filename}} {missing value to go with key} {TCL VALUE DICTIONARY}
        }
        example {zlib gunzip [zlib gzip hello -level 9]} hello
        error {zlib gzip x -bogus 1} {bad option "-bogus": must be -header or -level} {TCL LOOKUP INDEX option -bogus}
    }

    subcommand gunzip {
        synopsis {zlib gunzip DATA ?-buffersize SIZE? ?-headerVar VARNAME?}
        summary {Decompresses data of the gzip form.}
        description {
            Gives the bytes of DATA in the gzip form. The header, the CRC-32, and the length at the end are checked. With `-headerVar`, VARNAME gets a dict of the header: `crc`, `os`, `size`, `time`, `type`, and `filename` and `comment` when the header has them.
        }
        returns {A byte string.}
        see {{zlib gzip}}
        argument DATA {
            type string
            summary {Data in the gzip form.}
        }
        option -buffersize {
            value SIZE
            type integer
            summary {The size of the output buffer, from 16 to 65,536.}
            description {ztcl checks SIZE and picks its own size. The result is the same with each SIZE. Tcl 8.6 takes one option in a call, and Tcl 9.1 takes both.}
            example {zlib gunzip [zlib gzip hey] -buffersize 4096} hey
            error {zlib gunzip x -buffersize 5} {buffer size must be 16 to 65536} {TCL VALUE BUFFERSIZE}
        }
        option -headerVar {
            value VARNAME
            type string
            summary {The name of a variable for the dict of the header.}
            description {The variable gets the dict after the data and its checks pass.}
            example {zlib gunzip [zlib gzip hey] -headerVar h; dict get $h size} 3
            error {zlib gunzip x -bogus h} {bad option "-bogus": must be -buffersize or -headerVar} {TCL LOOKUP INDEX option -bogus}
        }
        example {zlib gunzip [zlib gzip hi -header {filename a.txt}] -headerVar h; dict get $h filename} a.txt
        error {zlib gunzip hello} {data error} {TCL ZLIB DATA}
    }

    subcommand crc32 {
        synopsis {zlib crc32 DATA ?STARTVALUE?}
        summary {Gives the CRC-32 of bytes.}
        description {
            Gives the CRC-32 of DATA, the checksum of gzip and zip, as an integer. With STARTVALUE, the CRC-32 of earlier data, the result is the CRC-32 of the earlier data and DATA together.
        }
        returns {An integer from 0 to 4294967295.}
        see {{zlib adler32}}
        argument DATA {
            type string
            summary {The bytes.}
        }
        argument STARTVALUE {
            type int
            summary {The CRC-32 of the data before DATA, with 0 as the default.}
        }
        example {zlib crc32 abc} 891568578
        example {expr {[zlib crc32 def [zlib crc32 abc]] == [zlib crc32 abcdef]}} 1
        error {zlib crc32} {wrong # args: should be "zlib crc32 data ?startValue?"} {TCL WRONGARGS}
    }

    subcommand adler32 {
        synopsis {zlib adler32 DATA ?STARTVALUE?}
        summary {Gives the Adler-32 of bytes.}
        description {
            Gives the Adler-32 of DATA, the checksum of the zlib form, as an integer. With STARTVALUE, the Adler-32 of earlier data, the result is the Adler-32 of the earlier data and DATA together.
        }
        returns {An integer from 0 to 4294967295.}
        see {{zlib crc32}}
        argument DATA {
            type string
            summary {The bytes.}
        }
        argument STARTVALUE {
            type int
            summary {The Adler-32 of the data before DATA, with 1 as the default.}
        }
        example {zlib adler32 abc} 38600999
        error {zlib adler32} {wrong # args: should be "zlib adler32 data ?startValue?"} {TCL WRONGARGS}
    }

    subcommand push {
        synopsis {zlib push MODE CHANNEL ?OPTION VALUE ...?}
        summary {Adds a compression or decompression transform to a channel.}
        description {
            Adds a transform to CHANNEL, as `chan push` does. MODE is `compress`, `decompress`, `deflate`, `inflate`, `gzip`, or `gunzip`. The options are `-level`, `-header`, `-dictionary` (not with gzip), and `-limit` (only of a MODE that decompresses). A write to the channel compresses, and a read decompresses. Needs the channels capability.
        }
        returns {The name of the channel.}
        see {{zlib stream} {zlib gzip} {zlib gunzip}}
        example {catch {zlib push bogus stdout} m; set m} {bad mode "bogus": must be compress, decompress, deflate, gunzip, gzip, or inflate}
        error {zlib push bogus stdout} {bad mode "bogus": must be compress, decompress, deflate, gunzip, gzip, or inflate} {TCL LOOKUP INDEX mode bogus}
    }

    subcommand stream {
        synopsis {zlib stream MODE ?OPTION VALUE ...?}
        summary {Makes a stream object for data in parts.}
        description {
            Makes a command that compresses or decompresses data in parts. MODE is as for `zlib push`. The object has the subcommands `put`, `get`, `add`, `flush`, `finalize`, `reset`, `close`, and `checksum`. `add` is `put` and then `get`, and its option `-buffer N` gives at most N bytes.

            The options are `-level` of a MODE that compresses, `-header` of `gzip`, and `-dictionary` of each MODE but `gzip` and `gunzip`. The option `-dictionary`, also of `put`, gives a preset dictionary. A compress stream names it in the zlib header, with its Adler-32; ztcl does not copy from it in the data. A decompress stream needs the same dictionary for such data, or fails with `need dictionary` and the error code `TCL ZLIB NEED_DICT ID`. A dictionary given in the middle of a raw `inflate` has no effect on it; in Tcl it replaces the data before that place, and the output can be wrong.
        }
        returns {The name of the stream command.}
        see {{zlib compress} {zlib decompress} {zlib push}}
        example {set s [zlib stream compress]; $s put -finalize abc; set r [zlib decompress [$s get]]; $s close; set r} abc
        example {set s [zlib stream compress -dictionary hello]; $s put -finalize abc; set c [$s get]; $s close; catch {zlib decompress $c} e o; dict get $o -errorcode} {TCL ZLIB NEED_DICT 103547413}
        error {zlib stream bogus} {bad mode "bogus": must be compress, decompress, deflate, gunzip, gzip, or inflate} {TCL LOOKUP INDEX mode bogus}
    }
}
