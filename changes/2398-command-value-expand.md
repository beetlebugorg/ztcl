- **A command value stays through `{*}` and through `eval` with more words** (#2398): `{*}$cv moveto 0.5` and `eval $cv x` run the command of the value with the other words as its arguments, with no new parse of its text.
<!-- area: Embedding -->
