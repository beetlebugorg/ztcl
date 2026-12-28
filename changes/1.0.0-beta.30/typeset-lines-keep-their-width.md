<!-- area: Fixes -->
- `ztcl::typeset break` keeps each line that can fit inside `-width`: the lines of `-align left`, `right`, and `center`, and the last line of a paragraph, could be wider. With `-indent`, the first word starts after the indent, and no longer at 0 with the gap behind it. An empty text with an indent gives no word, in place of an empty one.
