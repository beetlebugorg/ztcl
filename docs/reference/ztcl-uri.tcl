# The command reference: ztcl::uri. The format is in
# docs/dev/reference-format.md.

command ztcl::uri {
    area ztcl
    since 1.0.0-beta.30
    setup {package require ztcl::uri}
    synopsis {ztcl::uri SUBCOMMAND ?ARG ...?}
    summary {Parses, formats, and resolves URIs, and encodes their parts and queries.}
    description {
        The commands for URIs (RFC 3986). `parse` gives the parts of a URI as a dict, and `format` gives the URI of a dict. `resolve` gives the target of a relative reference. `escape` and `unescape` encode and decode percent escapes, and `query` reads and writes the pairs of a query.

        Load the module with `package require ztcl::uri`. It needs no capability. Each subcommand is also the command `ztcl::uri::NAME`.

        An error of the module has a code that starts with `ZTCL URI`, such as `CHAR` for a character that a part cannot hold and `ESCAPE` for a bad percent escape.
    }
    returns {The result of the subcommand.}
    cost {One compute unit, and one for each 256 bytes of the input. `query` costs one more for each pair.}
    page modules/uri/
    names {ztcl::uri::parse ztcl::uri::format ztcl::uri::resolve ztcl::uri::escape ztcl::uri::unescape ztcl::uri::query ztcl::uri::query::parse ztcl::uri::query::format}
    see {dict split {string map}}
    example {ztcl::uri parse http://h:80/a?b} {scheme http host h port 80 path /a query b}
    error {ztcl::uri bogus} {unknown or ambiguous subcommand "bogus": must be escape, format, parse, query, resolve, or unescape} {TCL LOOKUP SUBCOMMAND bogus}

    subcommand parse {
        synopsis {ztcl::uri parse URI}
        summary {Gives the parts of a URI as a dict.}
        description {
            Gives a dict with the parts that URI has, in this order: `scheme`, `user`, `password`, `host`, `port`, `path`, `query`, and `fragment`. The key `path` is always there. A part that is there and empty has an empty value. Each value keeps its percent escapes, and an IPv6 host keeps its brackets.

            URI can be a relative reference, with no scheme.
        }
        returns {A dict of the parts.}
        example {ztcl::uri parse https://u:p@h.example/a%2Fb#c} {scheme https user u password p host h.example path /a%2Fb fragment c}
        example {ztcl::uri parse http://h?} {scheme http host h path {} query {}}
        example {ztcl::uri parse mailto:a@b.example} {scheme mailto path a@b.example}
        error {ztcl::uri parse {http://h/a b}} {bad character " " in the path at index 10} {ZTCL URI CHAR}
        error {ztcl::uri parse /%zz} {bad percent escape "%zz" in the path} {ZTCL URI ESCAPE}
    }

    subcommand format {
        synopsis {ztcl::uri format DICT}
        summary {Gives the URI of a dict of parts.}
        description {
            Joins the parts of DICT, which has the keys of `parse`. A key that is not there gives no part. Each value has its percent escapes already: encode it with `ztcl::uri escape` first. A value with a character that the part cannot hold is an error, and so are parts that do not parse to the same parts again. An IPv6 host with no brackets gets them.
        }
        returns {The URI.}
        example {ztcl::uri format {scheme http host h path /a query b=1}} http://h/a?b=1
        example {ztcl::uri format {scheme http host ::1 port 80}} {http://[::1]:80}
        error {ztcl::uri format {host h path /a?b}} {bad character "?" in the path at index 2 of the part} {ZTCL URI CHAR}
        error {ztcl::uri format {host h path a}} {a path after a host must be empty or start with "/"} {ZTCL URI PATH}
    }

    subcommand resolve {
        synopsis {ztcl::uri resolve BASE REF}
        summary {Gives the target of a reference in a document at a base URI.}
        description {
            Resolves REF with the URI BASE (RFC 3986, section 5.2), as a browser does for a link in the page BASE. BASE must have a scheme. The segments `.` and `..` of the path go away.
        }
        returns {The URI of the target.}
        example {ztcl::uri resolve http://h/a/b/c ../d?e} http://h/a/d?e
        example {ztcl::uri resolve http://h/a //other/x} http://other/x
        error {ztcl::uri resolve /a b} {the base has no scheme} {ZTCL URI BASE}
    }

    subcommand escape {
        synopsis {ztcl::uri escape ?-part PART? STRING}
        summary {Encodes a string with percent escapes.}
        description {
            Gives the UTF-8 bytes of STRING, with each byte that the part cannot hold as `%XX`. With no `-part`, each byte other than a letter, a digit, `-`, `.`, `_`, and `~` gets an escape.
        }
        returns {The encoded text.}
        example {ztcl::uri escape "a b/c&d"} a%20b%2Fc%26d
        error {ztcl::uri escape} {wrong # args: should be "ztcl::uri escape ?-part part? string"} {TCL WRONGARGS}
        option -part {
            value PART
            type string
            default all
            summary {Names the part that the text goes into.}
            description {PART is `path`, `query`, `fragment`, `userinfo`, or `all`. The reserved characters that the part can hold stay as they are. `userinfo` encodes `:`, which ends the user. `all` encodes each reserved character.}
            example {ztcl::uri escape -part path "/a b/c?"} /a%20b/c%3F
            error {ztcl::uri escape -part host a} {bad part "host": must be path, query, fragment, userinfo, or all} {ZTCL URI PART}
        }
    }

    subcommand unescape {
        synopsis {ztcl::uri unescape STRING}
        summary {Decodes the percent escapes of a string.}
        description {
            Gives STRING with each `%XX` as its byte. The bytes must be UTF-8. A `+` stays: `ztcl::uri query parse` reads it as a space.
        }
        returns {The decoded string.}
        example {ztcl::uri unescape a%20b%2Fc} {a b/c}
        error {ztcl::uri unescape 5%} {bad percent escape "%"} {ZTCL URI ESCAPE}
        error {ztcl::uri unescape %FF} {the percent escapes are not UTF-8} {ZTCL URI UTF8}
    }

    subcommand query {
        synopsis {ztcl::uri query parse STRING}
        synopsis {ztcl::uri query format LIST}
        summary {Reads and writes the pairs of a query, in the encoding of an HTML form.}
        description {
            `parse` gives a list with a key and a value for each pair `KEY=VALUE` of STRING. The pairs have `&` between them, and `+` is a space. A key that comes twice stays twice, and the list is also a dict. A field with no `=` has an empty value.

            `format` gives the query of LIST, a list or a dict of keys and values. It writes a space as `+`.
        }
        returns {`parse`: a list of keys and values. `format`: the query, with no `?`.}
        example {ztcl::uri query parse a=1&b=x+y&a=2} {a 1 b {x y} a 2}
        example {ztcl::uri query format {q {tcl & zig} n 1}} {q=tcl+%26+zig&n=1}
        error {ztcl::uri query format a} {missing value to go with key} {TCL VALUE DICTIONARY}
        error {ztcl::uri query parse a=%4} {bad percent escape "%4"} {ZTCL URI ESCAPE}
    }
}
