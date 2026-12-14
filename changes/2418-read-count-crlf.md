<!-- area: Core -->
- **read:** `read $f N` on a channel with an encoding of a table, such
  as iso2022-jp, gives N characters when the input has CR LF line ends
  (#2418). It gave one character less for each CR LF before the count.
