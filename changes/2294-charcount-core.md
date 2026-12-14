<!-- area: Embedding -->
The count of the characters of a C string, as Tcl_NumUtfChars and
Tcl_GetCharLength give it, is a function of the core
(`stringcmd.charCountTcl`), and valid UTF-8 takes its vector count
(#2294).
