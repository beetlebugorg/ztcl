<!-- area: Compatibility -->
- **`regexp` with a repeat that finds no text**: in `(c?)*` with no text left,
  the group is unset, `-1 -1` with `-indices`, as in tclsh. Before, it was an
  empty match at that place.
