# The cloud table

`tools/gen/cloud-models.tcl` reads the published API models of one service of a
provider and writes the table of that service in the format
`ztcl-cloud-table 1`. For AWS the models are `service-2.json`,
`paginators-1.json`, and `waiters-2.json` in the botocore format. The tool
is a build tool. It runs offline on the files that the caller gives.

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
   `-` when it is absent. A model with no `metadata.xmlNamespace`, such as
   that of S3, can have the namespace on the inputs and the members. `X` is
   that namespace when all of them have the same one.
4. One `op NAME METHOD URI in=SHAPE out=SHAPE wrap=W ?root=R? ?auth=none?` for each
   operation, sorted by name (byte order). `in` and `out` are the input and
   output shapes, or `-`. `W` is `output.resultWrapper`, or `-`. `root=R`
   is written only when the model has `input.locationName` (the root
   element of an XML request body). `auth=none` is for an operation whose
   request has no signature, such as `AssumeRoleWithWebIdentity` of STS. The
   tool leaves out an operation with `endpoint.hostPrefix`, because its
   request goes to another host, and an operation with a signature other
   than v4: warn `cloud-models: skip the operation NAME: REASON`.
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
     A deprecated member with the wire name of another member is not
     written: warn `cloud-models: skip the member SHAPE.NAME: another member has its name`.
   - `shape NAME list MEMBERSHAPE ?m=W? ?flat?`. `m` is the `locationName`
     of the member. `flat` when the list or its member has `flattened`.
   - `shape NAME map KEYSHAPE VALUESHAPE ?k=W? ?v=W? ?flat?`.
   - `shape NAME TYPE ?ts=F?` for each other type (`string`, `integer`,
     `long`, `boolean`, `double`, `float`, `timestamp`, `blob`). `ts` is
     `timestampFormat`. An `enum` list is not written.
6. One `page OP in=T out=T limit=K result=R` for each paginator, sorted by
   operation. `limit` is `-` when absent. `R` is one
   member or two or more with `,` between them. A paginator whose
   `input_token` or `output_token` is a list, whose token or result is not
   the name of a member, or whose operation is not in the table, is not
   written: warn `cloud-models: skip the pages of OP`.
7. One `wait NAME op=OP delay=D max=N` for each waiter, sorted by name,
   then one `a STATE MATCHER ARGUMENT EXPECTED` for each acceptor in order.
   `ARGUMENT` is `-` for `status` and `error`. `EXPECTED` is `true` or
   `false` for a boolean, and the decimal text of a number. A waiter with a
   `path`, `pathAll`, or `pathAny` acceptor whose argument does not match
   `^[A-Za-z0-9_]+(\[\])?(\.[A-Za-z0-9_]+(\[\])?)*$` is not written: warn
   `cloud-models: skip the waiter NAME`. The same is true when its operation
   is not in the table.
8. Documentation text of the model is never written.

## The reader

`src/cloud/table.zig` reads the table into the structures that the
generic client uses. `src/cloud/val.zig` has the value tree of the
protocols, and `src/cloud/models.zig` lists the tables that the build
puts in. `load` receives an arena, the text, and a `Diag`. It copies
each value into the arena, so the table does not point into the text.

- Line 1 must be `ztcl-cloud-table 1`, line 2 must be `provider NAME`,
  and line 3 must be the `service` record. Each later line is one
  record. The reader counts lines from 1.
- A value is a positional word or the text after `=`. A value of `-` is
  the empty string, except for `in` and `out` of an `op`, where it is
  null. The reader decodes `%XX` in each value. A `%` with no two hex
  digits after it is an error.
- An empty line, a line with an unknown first word, and a line that has
  a field where its name belongs are `unknown record`. A field that the
  record does not have, and a flag other than `req`, `flat`, or `attr`,
  are `unknown field`.
- An `m` record belongs to the last `shape` record, and that shape must
  be a `structure`. An `a` record belongs to the last `wait`.
- A shape name in an `m`, `list`, `map`, or `op` record resolves to the
  index of its `shape` record after the whole text is read. The `in`
  and `out` shapes of an operation must be structures.
- The `payload` of a structure is one of its members, and a structure has
  no member twice. The operation of a `page` or a `wait` is in the table.
- The protocol is `ec2`, `query`, `json`, `rest-json`, or `rest-xml`, and
  `sign` is `v4`. The prefix has the characters of a host name. The
  `signname`, `target`, `json`, and `version` have only letters, digits, `.`,
  `_`, and `-`.
- The method of an operation has only capital letters. Its URI starts with
  `/` and has printable ASCII characters. The path has no empty segment, no
  dot segment, and no `%`. Each `{NAME}` of the path is an input member with
  `loc=uri`, and each such member is in the path.
- A member of the path is a scalar, and a member with `loc=headers` is a map
  of scalars. The key of a map is a scalar. The name of a header has only
  the characters of RFC 9110. In a protocol with XML, the name of each
  element is an XML name.
- Two members of a structure do not have one wire name at one place.
- The tokens, the limit, and the results of a `page` are members of its
  operation. The state of an acceptor is `success`, `failure`, or `retry`, and
  its matcher is `path`, `pathAll`, `pathAny`, `status`, or `error`.
- A `ts` is `iso8601`, `rfc822`, or `unixTimestamp`. The `delay` and the `max`
  of a waiter are 1 or more.
- The operations, shapes, pages, and waiters come sorted by name in byte
  order. The reader checks the order and rejects a duplicate name, so
  `op`, `shapeNamed`, `page`, and `waiter` are binary searches.
- The limits are 100,000 shapes, 10,000 operations, and 64 MiB of text.
- On an error, `load` returns `error.BadTable` and sets `diag.line` and
  `diag.what`. The texts of `diag.what` are `not a table of version 1`,
  `no provider`, `no service`, `unknown record`, `unknown field`,
  `bad escape`, `unknown shape`, `duplicate name`, `not sorted`,
  `member outside a structure`, `bad number`, `not a structure`,
  `unknown member`, `unknown operation`, `unknown time form`,
  `unknown protocol`, `unknown signature`, `unknown state`, `unknown matcher`,
  `bad method`, `bad URI`, `bad prefix`, `bad word`, `bad name`, `bad kind`, and
  `too large`.

## The parameters of a call

Each protocol reads a value tree (`src/cloud/val.zig`). A structure and a
map are a `.map`, a list is a `.list`, and each other shape is a `.str`.
The scalars have these rules:

- `string`: UTF-8 text. A value in the path of a REST request can have other
  bytes.
- `integer` and `long`: an optional `-` and 1 to 19 digits that fit in 64
  bits. The request has the number with no zeros at its start.
- `boolean`: `1`, `0`, `true`, `false`, `yes`, `no`, `on`, or `off` in any
  case. The request has `true` or `false`.
- `double` and `float`: a finite number that `std.fmt.parseFloat` reads.
  The request has the text as given.
- `timestamp`: `YYYY-MM-DDTHH:MM:SSZ`, the same with a fraction of 1 to 9
  digits before the `Z`, or a decimal count of Unix seconds. The years are 1
  to 9999. Each protocol has a default form for the request, and the `ts`
  of the shape selects another form.
- `blob`: the bytes. The request has standard base64 with padding.

A fault gives `error.Param`. `diag.path` names the value, such as
`Filters.1.Name`, and `diag.what` is one of these texts: `unknown member`,
`missing member`, `wrong kind`, `not an integer`, `not a boolean`,
`not a number`, `not a timestamp`, `not UTF-8`, `repeated key`, and `too deep`
(more than 64 levels).

A scalar of an answer keeps its text, but the text must have the form of
its shape in each protocol: an integer, `true`, `false`, `1`, or `0`, a finite
JSON number, `NaN`, `Infinity`, or `-Infinity`, and a time in one of the three
forms. Another text, an element with children in place of a scalar, and a
repeated key of a map give `error.Response`.

## The protocols ec2 and query

`src/cloud/proto_query.zig` makes the form body of a request and reads the
XML answer. The two protocols differ in the names of the items of a list
and in the element that has the members of an answer.

The body has `Action=OP`, `Version=V`, and then the members of the input in
the order of the table, each one only when the input has it:

1. The name of a member is its `in` name. A member of a nested structure
   adds `.IN` to the name of the structure.
2. `ec2`: item N of a list is `PREFIX.N`, with N from 1. An empty list
   writes no pair. The `flat` flag and the `m=` name have no use.
3. `query`: item N of a list is `PREFIX.M.N`. `M` is the `m=` name of the
   list, or `member`. For a flat list, item N is `P.N`. `P` is the prefix,
   and its last part is the `in` name of the member when that name differs
   from the member name, else the `m=` name of the list, else the member
   name. An empty list writes `PREFIX=` with an empty value.
4. Entry N of a map is `PREFIX.entry.N.K` and `PREFIX.entry.N.V`, or
   `PREFIX.N.K` and `PREFIX.N.V` when it is flat. `K` is the `k=` name or
   `key`. `V` is the `v=` name or `value`. The entries have the order of
   the input.
5. Each name and each value has the byte rule of the signer: each byte
   other than `A`-`Z`, `a`-`z`, `0`-`9`, `-`, `_`, `.`, and `~` is `%XX`.
   A space is `%20`.

An answer with the status 2xx has these rules:

1. The root element is `OPResponse`. Another root, XML that does not parse,
   and bad base64 give `error.Response`.
2. `ec2`: the members are children of the root. `query`: they are children
   of the element with the `wrap` name of the operation. An answer without
   that element gives an empty map.
3. A member is the first child with the `out` name of the member. A member
   with no element is absent from the result.
4. `ec2`: each child of the element of a list is an item. `query`: the same
   for a list that is not flat. The items of a flat list are the children of
   the parent with the name of rule 3 of the request.
5. Each `entry` child of a map gives a pair. For a flat map, each child of
   the parent with the `out` name gives a pair.
6. A scalar is the text of its element. A blob is decoded. The members have
   the order of the table.

`decodeError` reads the error of `ec2` (`Response`, `Errors`, `Error`) and of
`query` (`ErrorResponse`, `Error`). Another body gives the code `Http` with
the status, such as `Http503`.

## The parts of a REST request

`src/cloud/wire.zig` has the request and the answer on the wire.
`Wire.path` is encoded, and `Wire.query` has raw names and values.
`src/cloud/rest.zig` has the rules that `rest-json` and `rest-xml` use:

1. The template is the URI of the operation. The items after its `?` go
   first in the query. An item with no `=` has an empty value.
2. `{NAME}` is the value of the member with `loc=uri` and that `in` name,
   with the byte rule of the signer. A `/` is `%2F`. `{NAME+}` keeps each
   `/`. An absent or empty value is `missing member`. A segment `.`
   or `..` is `bad path segment`, except in `{NAME+}` of S3, because the key of
   an object can have one.
3. A member with `loc=querystring` adds `IN=VALUE`. A list adds one item for
   each value, and a map adds `KEY=VALUE` for each pair. A timestamp has the
   form `YYYY-MM-DDTHH:MM:SSZ`.
4. A member with `loc=header` is the header `IN`. A list joins its items
   with `,`. A string item with a `,` or a `"` is a quoted string of
   RFC 9110. An empty list makes no header. A timestamp has the form
   `Thu, 03 Dec 2026 12:00:00 GMT`.
5. A member with `loc=headers` is a map. Each pair is the header `IN`
   followed by the key.
6. A value with a control character other than a tab is
   `bad header value`. A name with a
   byte that a header name cannot have is `bad header name`.
7. The members of an answer come from the status (`loc=statusCode`), from
   the first header with the `out` name in any case (`loc=header`), and from
   each header whose name starts with the `out` name (`loc=headers`). The
   key is the rest of the name in lower case.

## The protocols json and rest-json

`src/cloud/proto_json.zig` writes the JSON text and reads the answer with
the scanner of `std.json`.

A `json` request is `POST /` with the headers
`content-type: application/x-amz-json-J` and `x-amz-target: TARGET.OP`.
`J` is the `json` field of the service, or `1.0`. The body is the object of
the members, with their `in` names, in the order of the table. An empty input
gives `{}`.

- A string escapes `"`, `\`, and each byte below 0x20 (`\u00XX`). The other
  bytes stay as they are.
- A timestamp is a number of Unix seconds with its fraction. With `ts` of
  `iso8601` or `rfc822` it is a string.
- A `double` or a `float` whose text is not a JSON number, such as `.5`,
  is written again as one.

A `rest-json` request has the method and the path of the operation. When
the input structure has `payload=M`, a blob or a string is the raw body, and
a structure is its JSON object. Else the body is the object of the members
with no `loc`. With no such member in the input, the body is empty. A JSON
body adds `content-type: application/json` when no header member gives the
type.

An answer has these rules:

1. A member is the key with its `out` name. A `null` gives no member and no
   item, and an unknown key is skipped. A number keeps the text of the
   answer.
2. A value of another JSON type than its shape gives `error.Response`. A
   timestamp with a `ts` can be a string, and a `double` or a `float` can be
   `NaN`, `Infinity`, or `-Infinity`.
3. The limits are 16 MiB of text, 64 levels, and 1,000,000 keys and values.
4. An empty body gives no body members in `rest-json`. In `json` it is an
   error when the operation has an output.

The code of an error is the header `x-amzn-ErrorType`, else the field
`__type`, else `code`. The part from the first `:` goes away, and then the
part up to the last `#`. The message is the field `message`, else `Message`.
The request id is the header `x-amzn-RequestId`.

## The protocol rest-xml and the S3 address

`src/cloud/proto_restxml.zig` uses the REST rules above for the path, the
query, and the headers.

1. When the input structure has `payload=M`, a blob or a string is the raw
   body, and a structure is an XML element with the `in` name of the member.
   Else, when the operation has a `root`, the body is an element of that name
   with the members with no `loc`. Else there is no body.
2. Each member is an element with its `in` name, in the order of the table.
   The root element has `xmlns` when the service has one. A member with
   `attr` is an attribute.
3. A list is one element with one element for each item, with the `m=` name
   or `member`. A flat list is one element with the `in` name for each item.
   A map has `entry` elements with `key` and `value`, or the `k=` and `v=`
   names. For a flat map, the entries have the `in` name.
4. A text escapes `&`, `<`, `>`, `"`, the CR (`&#13;`), and the LF (`&#10;`).
   An XML parser changes a CR to an LF, so S3 asks for the reference.
   A text with another control character is `not an XML text`.
5. An XML body adds `content-type: application/xml`. For a service with the
   `signname` `s3` it adds `content-md5` too. A header member with one of
   these names has priority.

An answer has its members in the headers, in the raw payload, or in the
children of the root element. The items of a flat list have the `out` name
of the member. An XML body whose root is `Error` gives `error.Response`,
because S3 can send an error with the status 200. A root element with text
and no children is the member with its name, as in the answer of
`GetBucketLocation`. An error with no body has
the code `NotFound` (404), `Forbidden` (403), `PermanentRedirect` (301), or
`Http` with the status.

`s3Address` gives the host. A bucket of 3 to 63 bytes of `a`-`z`, `0`-`9`, and
`-`, with a letter or a digit at each end, goes in the host:
`BUCKET.s3.REGION.amazonaws.com`. A region has only `a`-`z`, `0`-`9`, and `-`.
`sigv4.serviceHost` checks it and makes the host name of each service, because
other characters can name another host. A region of China has the domain
`amazonaws.com.cn`. A region with `-iso` is `error.BadRegion`. The path loses its first segment. Another
bucket stays in the path, and the host is `s3.REGION.amazonaws.com`.

## The tables of the build

`src/cloud/models/aws/` has the tables of `ec2`, `s3`, and `sts`, and
`src/cloud/models.zig` lists them. `tools/gen/cloud-models/SOURCES` names each
model file with its address at one release of botocore and its SHA-256. To
make the tables again:

```
zig-out/bin/ztcl --allow file,channels,exec --tclsh tools/fetch/fetch-cloud-models.tcl DIR
zig-out/bin/ztcl --allow file,channels --tclsh tools/gen/cloud-models.tcl DIR/ec2 ec2 > src/cloud/models/aws/ec2.tbl
```

The first command is the only step that uses the network. No build and no
test runs it. `tests/cloud-models.tcl DIR` checks that the tool makes the
same tables from the files of DIR. Do not edit a table by hand.

| Table | Operations | Bytes | Bytes with deflate |
|---|---|---|---|
| `ec2` | 869 | 884,345 | 117,213 |
| `s3` | 118 | 154,045 | 16,207 |
| `sts` | 15 | 12,051 | 2,055 |

A program that embeds the three tables grows by their size, about 1.06 MB.
The tables are not compressed, because that is below 1.5 MB. No program
embeds them until a command uses `models.zig`.

## The waiters and the pages

`src/cloud/waiter.zig` uses the `wait` and the `page` records. It makes each
call and each pause through a `Caller`, so it has no network and no clock.

- `wait` calls the operation and checks the acceptors in order. The first
  acceptor that matches gives the state. `path` and `pathAny` need one equal
  value at the path, and `pathAll` needs at least one value and only equal
  values. `status` compares the status, and `error` compares the code. Two
  booleans of the same truth are equal, such as `true` and `1`.
- `success` gives the answer, and `failure` ends the waiter. `retry`, or no
  match on a success, waits `delay` seconds. An error of the service that no
  acceptor has ends the waiter.
- The waiter gives up after `max` tries, or before a pause that ends after
  the time limit of the caller. The default limit is `delay` times `max`.
- `pages` calls the operation again with the token of each answer, for at
  most 100 pages. The result is the last answer with each joined list and no
  token.
- `operations` lists the operations of a table, and `help` lists the members
  of one operation with their kinds.
