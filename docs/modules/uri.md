# Module `ztcl::uri`

`ztcl::uri` cuts a URI into its parts, makes a URI from parts, and resolves a relative reference (RFC 3986). It also encodes and decodes percent escapes and the pairs of a query. The module opens no connection and needs no capability.

<!-- run -->
```tcl
package require ztcl::uri
set d [ztcl::uri parse https://example.com:8443/a/b?q=tcl+zig#top]
puts [dict get $d host]                                 ;# example.com
puts [dict get [ztcl::uri query parse [dict get $d query]] q]   ;# tcl zig
dict set d path /files/[ztcl::uri escape {a b/c}]
puts [ztcl::uri format $d]
puts [ztcl::uri resolve https://example.com/a/b/c ../d] ;# https://example.com/a/d
```

## Commands

[//]: # (commands ztcl::uri)
[//]: # (end commands)

## Parts

`ztcl::uri parse URI` gives a dict with these keys, in this order:

| Name | Description |
|---|---|
| `scheme` | The text before the first `:`, such as `https`. A relative reference has none. |
| `user` | The text before the first `:` of the user information. |
| `password` | The text after that `:`. |
| `host` | A name, an IPv4 address, or an address in brackets, such as `[::1]`. The brackets stay in the value. |
| `port` | The digits after the host. |
| `path` | The path. Each URI has one, and it can be empty. |
| `query` | The text after the first `?`. |
| `fragment` | The text after the first `#`. |

A key other than `path` is there only when the URI has the part. A part can be there and empty: `http://h?` has an empty `query`, and `http://h` has none. So `ztcl::uri format [ztcl::uri parse $u]` gives `$u` again, byte for byte.

Each value keeps its percent escapes, since `%2F` in a segment of a path differs from `/`. Cut the value first, then decode each piece with `ztcl::uri unescape`. Encode each value with `ztcl::uri escape` before it goes into `ztcl::uri format`.

The module changes no part: it does not change the case of a scheme or a host, and it does not remove a default port.

`ztcl::uri parse` and `ztcl::uri format` check the grammar of RFC 3986. A space, a character outside ASCII, a `%` with no two hexadecimal digits after it, or a bad IPv6 address is an error. `format` also checks that the text parses to the same parts. For example, a path cannot start with `//` when there is no host. It takes an IPv6 address with no brackets and adds them.

## Escapes

`ztcl::uri escape ?-part PART? STRING` gives the UTF-8 bytes of STRING, with each byte that PART cannot hold as `%XX`. Letters, digits, `-`, `.`, `_`, and `~` always stay.

| Name | Description |
|---|---|
| `all` | The default. Keeps no reserved character. Use it for one segment of a path, or for a value inside another part. |
| `path` | Keeps `/`, `:`, `@`, and the characters `!$&'()*+,;=`. |
| `query`, `fragment` | Keeps the characters of `path` and `?`. |
| `userinfo` | Keeps `!$&'()*+,;=`. It encodes `:`, which ends the user. |

`-part query` keeps `&`, `=`, and `+`. Use `ztcl::uri query format` for keys and values.

`ztcl::uri unescape STRING` gives the string of the bytes, which must be UTF-8. A `+` stays a `+`.

## Queries

`ztcl::uri query parse STRING` and `ztcl::uri query format LIST` use the encoding of an HTML form: pairs `KEY=VALUE` with `&` between them, and `+` for a space. `parse` gives a list with a key and a value for each pair. A key that comes twice stays twice in the list. The list is also a dict, where the last value of a key counts. A field with no `=` has an empty value, and an empty field gives no pair.

## Errors

| Name | Description |
|---|---|
| `ZTCL URI CHAR` | A character that the part cannot hold. The message has the part and the index. |
| `ZTCL URI ESCAPE` | A `%` with no two hexadecimal digits after it. |
| `ZTCL URI UTF8` | Percent escapes that are not UTF-8, or a string with a surrogate half. |
| `ZTCL URI SCHEME` | A scheme that is empty or does not start with a letter. |
| `ZTCL URI HOST` | A bad address in brackets, or a user or a port with no host. |
| `ZTCL URI USER` | A password with no user. |
| `ZTCL URI PATH` | A path that does not fit the other parts. |
| `ZTCL URI BASE` | A base of `resolve` with no scheme. |
| `ZTCL URI PART` | A bad key of `format`, or a bad value of `-part`. |
| `ZTCL URI OPTION` | An option other than `-part`. |

A message has no text of a password.

## Limits

A command costs one compute unit and one for each 256 bytes of its input. `query` costs one more for each pair. The module does not change an international domain name to its ASCII form.
