- **A command value stays through `uplevel` with more words** (#2398): `uplevel ?level? $cv a b` runs the command of the value with the other words as its arguments, as `eval $cv a b` does.
<!-- area: Embedding -->
