<!-- area: Fixes -->
- **Fix the memory of a script that keeps short parts of long strings** (#2667): the result of `string range`, `string index`, `regexp`, or `ztcl::json parse` held the whole string that it came from. A part of an eighth or less of a string of 4 KB or more is a copy now.
