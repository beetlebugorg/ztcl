# Building blocks for cloud services

This folder has four small tools for talking to a cloud provider such as AWS: sign a request, find the credentials, read an XML answer, and pack a folder into a tar archive. They are the groundwork of a planned `ztcl::cloud`. No command uses them yet, so today only the tests call this code.

None of the four does I/O. The caller sends the requests and reads the files.

## How it works

One signed request to AWS uses two of them:

1. `load` in [creds.zig](creds.zig) looks for a key, in the environment or in the shared credentials file. The caller chooses the order, and gives a function that reads a file.
2. `sign` in [sigv4.zig](sigv4.zig) puts the request in one fixed form, hashes it, and signs the hash with a key made from the secret, the date, the region, and the service. It returns the headers to add. `presign` makes a URL that works for a limited time.
3. The caller sends the request, and gives an XML answer to `parse` in [xml.zig](xml.zig). `child` and `childText` pick the parts out of the tree.

[tarball.zig](tarball.zig) stands apart: `pack` makes an archive in memory and `unpack` reads one.

## Where to look

| To change | Open |
|---|---|
| Where credentials come from | [creds.zig](creds.zig) |
| The signature, or signed URLs | [sigv4.zig](sigv4.zig) |
| What XML is accepted, and its limits | [xml.zig](xml.zig) |
| Archives | [tarball.zig](tarball.zig) |

## What to watch out for

- Secrets must not leak. `creds.zig` overwrites each buffer with zeros before it frees it, with `rawFree`, because the normal `free` of a debug build writes its own pattern first. Its messages name files and variables, never values.
- A signature fails when one byte of the fixed form differs, such as the case of a header or the order of the query. Compare against the test vectors before you change it.
- `unpack` and the XML reader get bytes from the network. They have limits on size, depth, and count, and `unpack` rejects unsafe paths. The data of a file in the result points into the archive, so keep the archive in memory.
- The XML reader gives an error for a DTD, so a document cannot define entities. That stops the attacks that expand entities.

## How to test it

`zig build test` runs the `test` blocks of the four files, with the signing examples of the AWS documentation, and a fixed run of the XML fuzzer. `src/tests.zig` does not import `tarball_fuzz.zig`, so the fixed run of that fuzzer is not part of `zig build test`. To run a fuzzer for longer:

```sh
zig run src/cloud/xml_fuzz.zig -- --seconds 60
zig run src/cloud/tarball_fuzz.zig -- --seconds 60
```

## Read more

- [The table of a cloud service](../../docs/dev/cloud-table.md), which `tools/gen/cloud-models.tcl` writes from the published API models
- [The sources](../../docs/references/stdlib.md)
