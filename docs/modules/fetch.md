# Module `ztcl::fetch`

`ztcl::fetch` downloads a file over HTTP or HTTPS with a check of its SHA-256, and extracts a tar archive into a new folder. A script needs no `curl`, `tar`, or `sha256sum`.

```tcl
package require ztcl::fetch
set r [ztcl::fetch get -sha256 $hash https://example.com/tool-1.2.tar.gz tool.tar.gz]
puts "[dict get $r size] bytes from [dict get $r url]"
ztcl::fetch extract -strip 1 tool.tar.gz tool
```

The module needs the capabilities `file` and `channels`. `get` uses the package `http`, so it also needs `package`, `socket`, and `event`, and an `https` URL needs the module [`ztcl::tls`](tls.md). The option `-timeout` needs `clock`:

```sh
ztcl --allow file,channels,package,socket,event,clock script.tcl
```

## Commands

[//]: # (commands ztcl::fetch)
[//]: # (end commands)

## Downloads

`ztcl::fetch get ?-option VALUE ...? URL FILE` writes the reply into a new file beside FILE, such as `FILE.part0`. It checks the status, the size, and the SHA-256, and then renames the new file to FILE. After an error the new file is deleted, and FILE is as it was. When a limit of the interpreter ends the script, the new file stays, and FILE is as it was.

| Option | Default | Description |
|---|---|---|
| `-sha256` | none | The SHA-256 that the file must have, as 64 hex digits. With no value the file has no check, and the result gives its hash. |
| `-maxbytes` | 1,073,741,824 | The most bytes of a reply. The download stops when the reply passes it, or when its `Content-Length` does. |
| `-redirects` | 10 | The most redirects. |
| `-headers` | none | A list of names and values of request headers. |
| `-idle` | 60,000 | The most milliseconds with no new byte of the reply, and the most milliseconds of the connect and the TLS handshake. 0 is no limit. A line of the header or of a chunk size counts as new bytes only when it is whole. A reply that goes on has no limit of this option. |
| `-timeout` | 0 | The most milliseconds of each request: the connect, the TLS handshake, and the reply. 0 is no limit. The lookup of a host name for `https` has the limit of the resolver. The option needs the capability `clock`. With no limit, a server that sends one byte at a time holds the script for as long as it likes: give `-timeout` for a server that you do not control. |

- Each redirect opens its connection under the network policy of the interpreter, as the first request does. A server of the allowlist cannot send the script to another host.
- A redirect to a URL that is not `http` or `https`, or from `https` to `http`, is an error.
- The `-headers` go only to the first server: a redirect to another scheme, host, or port gets none of them.
- A reply that ends in its header, before its `Content-Length`, or before its last chunk is an error, and so is a reply with a bad `Content-Length`.
- A line of the header of a reply has a limit of 65,536 bytes. All the lines that are no data have a limit of 1 MiB: the header lines, the interim replies, the trailer, and the empty lines of a chunked body. The line with the size of a chunk has the limit of 65,536 bytes and does not count toward the 1 MiB, so a server can send much more than `-maxbytes` over the network. Only `-timeout` ends such a reply early.
- `-maxbytes`, `-idle`, and `-timeout` are for each request. A download with 10 redirects can take 11 times as long as `-timeout`.
- A reply with no length and no chunks ends at the end of the connection, so only `-sha256` finds a cut there.
- The file has the bytes that the server sent. A reply with a `Content-Encoding` is not decoded.

The result is a dict: `url` is the last URL, `size` is the count of bytes, and `sha256` is the hash.

## Archives

`ztcl::fetch extract ?-option VALUE ...? ARCHIVE FOLDER` reads a tar file, plain or with gzip. FOLDER must not exist, or it must be an empty folder. The files go into a new folder beside it, such as `FOLDER.part0`, which gets the name FOLDER at the end. After an error, and after the end of the compute limit or the time limit of the interpreter, the new folder is deleted. The end of the memory limit or of the ztcl process can leave it. An empty folder that exists keeps its mode.

| Option | Default | Description |
|---|---|---|
| `-strip` | 0 | The count of folders to remove from the start of each path. An entry with no more folders than that is skipped. |
| `-only` | all | The path in the archive of the one file or folder to extract. `-strip` applies after it. |
| `-maxbytes` | 268,435,456 | The most bytes of the archive, of the archive after gzip, and of its files. |
| `-maxfiles` | 100,000 | The most entries of the archive. A folder that only the path of a file names counts too. The headers of long names and of pax do not count: only `-maxbytes` limits them. |

The command checks the whole archive before it writes a file. Each of these is an error:

- a path that is absolute or empty, or that has a `..`, a `\`, or a NUL
- a path that is too long for the host, or a name of more than 255 bytes
- a symbolic link with an absolute target, or with a target outside FOLDER after `-strip`
- a symbolic link with a `..` after a name in its target, because that name can be a link too
- a hard link to a name that is not an earlier file of the archive
- a device, a named pipe, a sparse file, and each other kind of entry
- a wrong checksum, a cut file, and wrong gzip data
- an archive with more bytes or entries than the limits; a hard link counts the bytes of its file again
- on Windows, a name that Windows gives another meaning, such as `NUL`, `a:b`, or `a.`

The symbolic links are written after the files, so no file goes through a link of the archive. A hard link becomes a copy of its file. Two entries that are one name on the disk, such as `a` and `A` on macOS, are an error. A later entry with the same path replaces an earlier one.

The files keep only the execute bit of their mode. The owner, the times, and the bits setuid, setgid, and sticky are not used. In a root folder (`--root`) and on Windows, an archive with a symbolic link is an error.

The archive and its data are in memory during the call, so the memory limit of the interpreter applies too. The memory can reach twice `-maxbytes`, also for a small archive with gzip: give a lower `-maxbytes` for an archive from a stranger. The compute limit is checked after the decode of the gzip data. The result is a dict: `files`, `links`, and `bytes`.

## A server or an archive that lies

You often download from a server that you do not control. The tests of the module have a server and archives that lie, and this table has the result of each kind. After each of these errors FILE and FOLDER are as they were.

| The server sends | Result |
|---|---|
| less data than its `Content-Length`, or no last chunk | `ZTCL FETCH CUT` |
| more data than its `Content-Length` | The file has the bytes up to that length. |
| a length or a chunk size of 2^63 bytes | `ZTCL FETCH REPLY` |
| a body with no end | `ZTCL FETCH LIMIT` at `-maxbytes`, or `ZTCL FETCH TIMEOUT` at `-timeout` |
| a header with no end | `ZTCL FETCH REPLY` at the limit of the lines |
| one byte each second | `ZTCL FETCH TIMEOUT` at `-timeout`. With no `-timeout`, a body can go on up to `-maxbytes`. |
| nothing, also in the TLS handshake | `ZTCL FETCH TIMEOUT` at `-idle` |
| TLS records with no data, with no end | `ZTCL FETCH TIMEOUT` at `-timeout` or `-idle` |
| a redirect in a circle | `ZTCL FETCH REDIRECT` |
| a redirect to `file:` or to a bad URL | `ZTCL FETCH URL` |

| The archive has | Result |
|---|---|
| a path with `..` or with a `/` at its start | `ZTCL FETCH PATH` |
| a link to a place outside FOLDER | `ZTCL FETCH LINK` |
| a size that is not the size of the data | `ZTCL FETCH FORMAT`, or `ZTCL FETCH LIMIT` for a size above `-maxbytes` |
| a million empty folders | `ZTCL FETCH LIMIT` at `-maxfiles` |
| gzip data that grows a thousand times | `ZTCL FETCH LIMIT` at `-maxbytes` |
| two files with one path | The later file replaces the earlier one. |

## Hashes

`ztcl::fetch sha256 FILE` gives the SHA-256 of a file as 64 hex digits. It reads the file in blocks. [`ztcl::crypto hash`](crypto.md) gives the hash of a value.

## Errors

| Error code | Reason |
|---|---|
| `ZTCL FETCH HASH WANTED GOT` | The SHA-256 is not the one of `-sha256`. |
| `ZTCL FETCH STATUS CODE` | The last reply has a status other than 200. |
| `ZTCL FETCH REDIRECT` | Too many redirects, or a redirect from `https` to `http`. |
| `ZTCL FETCH URL URL` | The URL, or the URL of a redirect, is not `http` or `https`, or it has a part that no request can have, such as the port 99999. |
| `ZTCL FETCH CUT` | The connection closed before the end of the reply. |
| `ZTCL FETCH CONNECT` | The server refused the connection, or the connection failed. |
| `ZTCL FETCH REPLY` | The reply has a bad length, a bad chunk, an unknown `Transfer-Encoding`, too many header lines, or a first line that is no status line of HTTP. |
| `ZTCL FETCH TIMEOUT` | A request passed `-timeout` or `-idle`. |
| `ZTCL FETCH CAPABILITY clock` | The call has `-timeout`, and the interpreter has no `clock`. |
| `ZTCL FETCH LIMIT` | The reply or the archive passes a limit. |
| `ZTCL FETCH PATH NAME` | The path of the entry NAME, or the file of its hard link, is refused. |
| `ZTCL FETCH LINK NAME` | The symbolic link NAME leaves the folder, or links are not available. |
| `ZTCL FETCH KIND NAME` | The entry NAME is not a file, a folder, or a link. |
| `ZTCL FETCH FORMAT` | The gzip data or the tar data is bad. |
| `ZTCL FETCH EMPTY` | No entry is left after `-only` and `-strip`. |
| `ZTCL FETCH EXISTS` | FOLDER exists and is not an empty folder. |
| `ZTCL FETCH FILE` | FILE is a folder, or the file to read is not a plain file. |
| `ZTCL FETCH VALUE` | An option has a bad value. |

A connection that the network policy refuses, and an error of a file, have the code of `socket` and of `open`.
