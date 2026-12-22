# The cloud table

`tools/gen/cloud-models.tcl` reads the published API models of one service of a
provider and writes the table of that service in the format
`ztcl-cloud-table 1`. For AWS the models are `service-2.json`,
`paginators-1.json`, and `waiters-2.json` in the botocore format. The tool
is a build tool: it uses only the standard library of Python and runs
offline on the files that the caller gives.

```
zig-out/bin/ztcl --allow file,channels --tclsh tools/gen/cloud-models.tcl FOLDER SERVICE > OUT.tbl
```

`FOLDER` has `service-2.json` and, when the service has them,
`paginators-1.json` and `waiters-2.json`. `SERVICE` is the short name of
the service in ztcl, such as `ec2`. The tool writes the table to standard
output and each warning to standard error. It exits 0 on success, 2 with
`usage: cloud-models.tcl FOLDER SERVICE` for a wrong count of arguments, and
1 with `cloud-models: FILE: MESSAGE` for a file that is absent or not JSON,
or a model with no `metadata.protocol`.

## The format `ztcl-cloud-table 1`

A UTF-8 text with one record on each line and `\n` at the end of each line.
The fields of a record are separated by one space. A value never has a
space: in each value, write `%` as `%25`, a space as `%20`, a tab as `%09`,
a newline as `%0A`, and `=` as `%3D`.

1. `ztcl-cloud-table 1`
2. `provider NAME`. This tool writes `provider aws`.
3. `service NAME protocol=P version=V prefix=E sign=v4 signname=S target=T json=J xmlns=X`.
   `P` is `metadata.protocol`. `V` is `apiVersion`. `E` is
   `endpointPrefix`. `S` is `signingName`, or `E` when it is absent. `T` is
   `targetPrefix`, `J` is `jsonVersion`, and `X` is `xmlNamespace`; each is
   `-` when it is absent.
4. One `op NAME METHOD URI in=SHAPE out=SHAPE wrap=W ?root=R?` for each
   operation, sorted by name (byte order). `in` and `out` are the input and
   output shapes, or `-`. `W` is `output.resultWrapper`, or `-`. `root=R`
   is written only when the model has `input.locationName` (the root
   element of an XML request body).
5. One `shape` record for each shape that an operation reaches through its
   input or output, sorted by name. A shape that no operation reaches is
   not written.
   - `shape NAME structure ?payload=M?`, then one `m` record for each
     member, in the order of the model:
     `m NAME SHAPE ?in=W? ?out=W? ?loc=L? ?req? ?flat? ?attr?`.
     - `in` is the name of the member in a request. For the protocol `ec2`
       it is `queryName`, else `locationName` with its first letter in
       capitals, else the member name. For the other protocols it is
       `locationName`, else the member name.
     - `out` is the name in an answer: `locationName`, else the member
       name.
     - Write `in=` and `out=` only when the value differs from the member
       name.
     - `loc` is `location` (`header`, `headers`, `querystring`, `uri`, or
       `statusCode`) when the model has it.
     - `req` when the structure lists the member in `required`. `flat`
       when the member has `flattened`. `attr` when the member has
       `xmlAttribute`.
   - `shape NAME list MEMBERSHAPE ?m=W? ?flat?`. `m` is the `locationName`
     of the member.
   - `shape NAME map KEYSHAPE VALUESHAPE ?k=W? ?v=W? ?flat?`.
   - `shape NAME TYPE ?ts=F?` for each other type (`string`, `integer`,
     `long`, `boolean`, `double`, `float`, `timestamp`, `blob`). `ts` is
     `timestampFormat`. An `enum` list is not written.
6. One `page OP in=T out=T limit=K result=R` for each paginator, sorted by
   operation. `limit` is `-` when absent. A paginator whose `input_token`,
   `output_token`, or `result_key` is a list, or whose operation is not in
   the model, is not written: warn `cloud-models: skip the pages of OP`.
7. One `wait NAME op=OP delay=D max=N` for each waiter, sorted by name,
   then one `a STATE MATCHER ARGUMENT EXPECTED` for each acceptor in order.
   `ARGUMENT` is `-` for `status` and `error`. `EXPECTED` is `true` or
   `false` for a boolean, and the decimal text of a number. A waiter with a
   `path`, `pathAll`, or `pathAny` acceptor whose argument does not match
   `^[A-Za-z0-9_]+(\[\])?(\.[A-Za-z0-9_]+(\[\])?)*$` is not written: warn
   `cloud-models: skip the waiter NAME`.
8. Documentation text of the model is never written.
## The reader

`src/cloud/table.zig` reads a table into Zig structures with `load`.
The generic client uses them. The reader has nothing that only AWS has.

1. A value of `-` is the empty string, except in the `in=` and `out=` of
   an `op` record, where `-` is no shape.
2. `%XX` (two hex digits, either case) is decoded in each value. A `%`
   with no two hex digits after it is an error.
3. A shape name in an `m`, `list`, `map`, or `op` record is resolved to
   the index of its `shape` record after the whole text is read.
4. The ops, shapes, pages, and waiters must be sorted by name in byte
   order. The reader checks the order, and the lookups use binary
   search.
5. An `m` record belongs to the last `shape ... structure` record before
   it.
6. A table has at most 100,000 shapes, 10,000 operations, and 64 MiB of
   text.

An error gives `error.BadTable` with the line (counted from 1) and one
of these texts: `not a table of version 1`, `no provider`, `no service`,
`unknown record`, `unknown field`, `bad escape`, `unknown shape`,
`duplicate name`, `not sorted`, `member outside a structure`,
`bad number`, `not a structure`, and `too large`. An empty line, or a
line with a field and no name, is `unknown record`.

`src/cloud/val.zig` has the value tree that the protocols read and
write, and `src/cloud/models.zig` the list of the tables in the build.
